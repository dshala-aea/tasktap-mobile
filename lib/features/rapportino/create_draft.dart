import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/utils/error_message.dart' show isTransportOrServerFault;
import '../../data/local/app_database.dart';
import '../../data/reports/cantiere_report_api_client.dart';
import '../../data/reports/draft_report_repository.dart' show DraftReportRepository;
import '../../data/sync/sync_service.dart' show appDatabaseProvider;
import '../../presentation/providers/auth_providers.dart';
import '../../presentation/providers/report_editor_providers.dart'
    show draftReportRepositoryProvider;

const _uuid = Uuid();

/// Creates a local rapportino draft with the identifiers this device actually knows.
///
/// ## What was wrong, stated accurately
///
/// Two screens created drafts with `tenantId: 'local'` and `insertedUserId: 'local-user'`,
/// duplicated between them. It is worth being precise about the damage, because the obvious
/// reading overstates it: **neither value is ever transmitted.** `SubmitReportRequest` carries no
/// tenant and no author, the attachment upload posts only the file, and the server derives both
/// from the bearer token. So these literals never reached payroll or an invoice.
///
/// What they did do:
///
/// 1. **Named nobody on screen.** `rapportino_view_screen` falls back to `insertedUserId` for the
///    technician line when a draft has no staff rows, so a real report displayed the string
///    `local-user` as the person who wrote it.
/// 2. **Left a trap in the table.** Sync writes real tenant ids into `draft_reports`, so the table
///    holds a mix of genuine ids and the literal `local`. Nothing filters on it *today* — the day
///    someone adds the tenant scoping a multi-tenant app eventually wants, every locally-created
///    draft silently disappears from the list. A fake value that currently matches nothing is
///    harder to find later than an absent one.
///
/// ## Where the real values come from
///
/// The author is the signed-in user's INTERNAL database id — never `currentUserProvider.id`
/// (that is the Zitadel OIDC `sub` claim, a numeric string that matches no row in the local
/// `colleagues`/`users` mirror or any server-side foreign key expecting a real user Guid; see
/// `internalUserIdProvider`'s doc comment). Unauthenticated, or before the internal id has ever
/// been resolved (no successful `/api/Auth/me` yet — a brand-new install with no network), this
/// **refuses** rather than inventing a placeholder: a rapportino is authored by somebody, and a
/// draft attributed to nobody is exactly the shape of the `user-<timestamp>` bug this codebase
/// already fixed once.
///
/// The tenant is read from the local mirror, which sync fills and which is single-tenant by
/// construction — every row on the device belongs to the signed-in user's tenant, so any synced
/// row answers the question. Before the first sync there is genuinely no answer, and the field is
/// left empty rather than filled with a plausible-looking constant. Empty reads as unknown; `local`
/// reads as a tenant that does not exist.
///
/// Does NOT seed a staff row for the creating technician — that used to happen here, before the
/// editor screen (and its "Ore" tile) was ever opened, which pre-populated the staff list with a
/// misleading entry the technician never chose to add. The Ore tile now seeds it itself, on first
/// open, only if the staff list is still empty — see `rapportino_form_screen.dart`.
Future<String?> createLocalDraft(
  WidgetRef ref, {
  required String title,
  String locationId = '',
  String? ticketId,
  String? cantiereId,
  String? customerId,
  String? scheduleId,
  String? tenantId,
  String? workAddress,
}) async {
  final internalUserId = await ref.read(internalUserIdProvider.future);
  if (internalUserId == null) return null;

  // A caller creating the draft against a known entity already holds that entity's tenant, which
  // is better evidence than any row the mirror happens to return.
  final db = ref.read(appDatabaseProvider);
  final resolvedTenantId = tenantId ?? await resolveDeviceTenantId(db);

  // A real GUID, not a `draft-<timestamp>` string. The backend treats this as the client-supplied
  // report id from the first attachment upload onward — `POST /api/reports/{id:guid}/attachments`
  // route-constrains it, and `SubmitReportRequest.Id` is a `Guid` field. A timestamp-prefixed
  // string never matched that route at all, so every attachment upload 404'd before the request
  // reached any business logic — the report row not existing yet was never the problem.
  final id = _uuid.v4();
  final repo = ref.read(draftReportRepositoryProvider);
  await repo.createDraft(
    DraftReportsCompanion.insert(
      id: id,
      tenantId: resolvedTenantId,
      createdAt: DateTime.now().toUtc(),
      title: title,
      insertedUserId: internalUserId,
      locationId: locationId,
      ticketId: Value(ticketId),
      cantiereId: Value(cantiereId),
      customerId: Value(customerId),
      scheduleId: Value(scheduleId),
      // Same shape ReportEditorNotifier._buildMetadataJson/._parseMetadataJson round-trip —
      // workAddress has no column of its own (see DraftReports.metadataJson's doc comment).
      metadataJson: Value(
        (workAddress?.isNotEmpty ?? false)
            ? jsonEncode({'workAddress': workAddress})
            : null,
      ),
      isLocalOnly: const Value(true),
      stato: const Value('Bozza'),
    ),
  );

  return id;
}

/// Deletes a just-created draft the technician closed without putting anything in it.
///
/// [asCreated] is the row as first inserted. Every column must still match it, apart from what the
/// app writes on its own: the autosave time, the silent GPS fix and the instrument prefill. When in
/// doubt the draft stays.
Future<void> discardDraftIfUntouched(DraftReportRepository repo, DraftReport asCreated) async {
  final id = asCreated.id;
  if (repo.touchedReportIds.contains(id)) return;
  final now = await repo.getDraft(id);
  if (now == null || !_onlyAutomaticMetadata(now.metadataJson)) return;
  final comparable = now.copyWith(
    updatedAt: Value(asCreated.updatedAt),
    metadataJson: Value(asCreated.metadataJson),
    strumentiPrefilled: asCreated.strumentiPrefilled,
  );
  if (comparable != asCreated) return;

  if ((await repo.getStaff(id)).isNotEmpty ||
      (await repo.getSegments(id)).isNotEmpty ||
      (await repo.getMateriali(id)).isNotEmpty ||
      (await repo.getControlli(id)).isNotEmpty ||
      (await repo.getAllegati(id)).isNotEmpty ||
      (await repo.getServerStrumenti(id)).isNotEmpty) {
    return;
  }

  // The Strumenti tile fills in the technician's own kit as soon as the editor opens.
  final instruments = await repo.getLocalStrumenti(id);
  if (instruments.isNotEmpty || now.strumentiPrefilled) {
    final kit = {
      for (final s in await repo.getStrumentiCatalogue())
        if (s.isMine) s.id,
    };
    final untouchedKit =
        instruments.length == kit.length &&
        instruments.every(
          (i) =>
              kit.contains(i.strumentoId) &&
              !i.expiredAcknowledged &&
              i.usageDescription == null &&
              i.outcome == null,
        );
    if (!untouchedKit) return;
  }

  await repo.deleteDraft(id);
}

bool _onlyAutomaticMetadata(String? json) {
  if (json == null || json.isEmpty) return true;
  try {
    final decoded = jsonDecode(json);
    return decoded is Map &&
        decoded.keys.every((k) => k == 'gpsLatitude' || k == 'gpsLongitude');
  } on FormatException {
    return false;
  }
}

/// The tenant every synced row on this device belongs to, or `''` before the first sync.
///
/// Tickets first because they are the most likely table to be populated for a technician, then two
/// fallbacks. Returning `''` is a real answer — "this device does not know yet" — and the server
/// assigns the true tenant on submit regardless.
Future<String> resolveDeviceTenantId(AppDatabase db) async {
  final ticket = await (db.select(db.tickets)..limit(1)).getSingleOrNull();
  if (ticket != null) return ticket.tenantId;

  final location = await (db.select(db.locations)..limit(1)).getSingleOrNull();
  if (location != null) return location.tenantId;

  final customer = await (db.select(db.customers)..limit(1)).getSingleOrNull();
  return customer?.tenantId ?? '';
}

// ══════════════════════════════════════════════════════════════════════════════
// Rework — turning a rejected rapportino back into an editable draft.
// ══════════════════════════════════════════════════════════════════════════════

/// Creates a new local draft seeded from a rejected report's own data, so the technician can fix
/// it and resubmit. Returns the new draft's id, or `null` when creation is refused (same reason
/// as [createLocalDraft]: no signed-in author to attribute it to).
///
/// ## Why a new report id, not editing [source] in place
///
/// `ReportStateMachine.CanInvia` (backend) only allows `Bozza → Inviato` — a `Respinto` report
/// cannot be resubmitted under its own id; `POST /api/reports/submit` would reject it with
/// "Il rapportino è già in stato Respinto" before ever reaching the network in a useful way.
/// There is also no rejection-reason field on the backend to carry forward — `POST
/// /api/reports/{id}/respingi` takes no request body and the `Report` entity has no such column
/// (checked: `ReportsController.cs`, `ReportService.RespingiAsync`, `Report.cs`). So "rework"
/// here means starting a genuinely new report — a fresh client-generated id, submitted through
/// the ordinary `Bozza → Inviato` path — seeded with the rejected report's data, rather than
/// reopening the old one. The rejected report itself is left exactly as it was: the record of
/// what happened and when.
///
/// Copies the header fields the mobile editor tracks (title/details/technicianNotes/
/// ticket-cantiere-schedule-customer-location links, materialiNotRequired) plus every
/// staff/materiali/controlli row, and every job photo (not the signatures — see below). Photos
/// are re-marked `isPendingUpload: true` under the new report id so `SubmissionQueue` uploads
/// them fresh (the same local file, still on disk — nothing here deletes it after a successful
/// upload) rather than trying to re-attach an id the server already tied to the rejected report.
/// Deliberately does NOT copy the signatures or the customer sign-off text — those
/// attest to a specific version of the report the office already rejected, and must be recaptured
/// for the reworked one.
Future<String?> createReworkDraft(WidgetRef ref, DraftReport source) async {
  final internalUserId = await ref.read(internalUserIdProvider.future);
  if (internalUserId == null) return null;

  final repo = ref.read(draftReportRepositoryProvider);
  final id = _uuid.v4();
  final now = DateTime.now().toUtc();

  await repo.createDraft(
    DraftReportsCompanion.insert(
      id: id,
      tenantId: source.tenantId,
      createdAt: now,
      title: source.title,
      scheduleId: Value(source.scheduleId),
      ticketId: Value(source.ticketId),
      cantiereId: Value(source.cantiereId),
      customerId: Value(source.customerId),
      details: Value(source.details),
      metadataJson: Value(source.metadataJson),
      insertedUserId: internalUserId,
      locationId: source.locationId,
      technicianNotes: Value(source.technicianNotes),
      materialiNotRequired: Value(source.materialiNotRequired),
      isLocalOnly: const Value(true),
      stato: const Value('Bozza'),
    ),
  );

  for (final s in await repo.getStaff(source.id)) {
    await repo.upsertStaff(
      ReportStaffTableCompanion.insert(
        id: _uuid.v4(),
        tenantId: source.tenantId,
        createdAt: now,
        reportId: id,
        userId: s.userId,
        hoursWorked: Value(s.hoursWorked),
        kmTraveled: Value(s.kmTraveled),
        vehicle: Value(s.vehicle),
        costPerKm: Value(s.costPerKm),
        notes: Value(s.notes),
        startTime: Value(s.startTime),
        endTime: Value(s.endTime),
        pauseMinutes: Value(s.pauseMinutes),
      ),
    );
  }

  for (final m in await repo.getMateriali(source.id)) {
    await repo.upsertMateriale(
      ReportMaterialiCompanion.insert(
        id: _uuid.v4(),
        tenantId: source.tenantId,
        createdAt: now,
        reportId: id,
        materialeId: Value(m.materialeId),
        freeTextName: Value(m.freeTextName),
        quantity: m.quantity,
        unitOfMeasure: Value(m.unitOfMeasure),
        notes: Value(m.notes),
        magazzinoId: Value(m.magazzinoId),
        // Converts like its source. No shown factor: nobody confirmed one on this report.
        convertiUnita: Value(m.convertiUnita),
      ),
    );
  }

  for (final c in await repo.getControlli(source.id)) {
    await repo.upsertControllo(
      ReportControlliCompanion.insert(
        id: _uuid.v4(),
        tenantId: source.tenantId,
        createdAt: now,
        reportId: id,
        controlId: c.controlId,
        stringValue: Value(c.stringValue),
        boolValue: Value(c.boolValue),
        dateValue: Value(c.dateValue),
        // A copy is a copy: every answer column travels, including the number a numeric control
        // holds and the label/asset snapshot (schema 52) that lets the new report name its own
        // rows. Dropping them used to leave the duplicate with blank numeric answers and raw
        // control ids the moment its checklist left the device.
        numberValue: Value(c.numberValue),
        note: Value(c.note),
        controlLabel: Value(c.controlLabel),
        assetId: Value(c.assetId),
      ),
    );
  }

  final signatureIds = {
    source.customerSignatureAllegatoId,
    source.technicianSignatureAllegatoId,
  }.whereType<String>().toSet();
  for (final a in await repo.getAllegati(source.id)) {
    if (signatureIds.contains(a.id)) continue;
    await repo.insertAllegato(
      ReportAllegatiCompanion.insert(
        id: _uuid.v4(),
        tenantId: source.tenantId,
        createdAt: now,
        fileName: a.fileName,
        contentType: a.contentType,
        sizeBytes: a.sizeBytes,
        storagePath: a.storagePath,
        url: a.storagePath,
        entityType: 1, // Report
        entityId: id,
        uploadedByUserId: internalUserId,
        isPendingUpload: const Value(true),
      ),
    );
  }

  return id;
}

// ══════════════════════════════════════════════════════════════════════════════
// Cantiere-only creation — a real backend Report, hydrated into a local editable draft.
// ══════════════════════════════════════════════════════════════════════════════

/// Creates a rapportino from a cantiere's own logged hours (`POST
/// /api/reports/from-cantiere-worklogs`) and hydrates it into a local draft the ordinary editor
/// (`AppRoutes.rapportiniEditor`) can open, returning the new draft's id. Returns `null` when
/// creation is refused (same reason as [createLocalDraft]: no signed-in author to attribute it to)
/// — the backend call is never even attempted in that case.
///
/// ## Why this reuses the backend-issued report id for the local draft, unlike every other
/// creation path in this file
///
/// [createLocalDraft] and [createReworkDraft] both generate a fresh client-side GUID and the
/// report is genuinely new on the server the first time it hears about it (at submit time). Here
/// the server already created the `Report` row — with real `ReportStaff` rows already populated
/// from the technician's (and, if they batch-started as squadra lead, their whole team's)
/// `CantiereWorkLog` entries — before this function ever runs. Reusing that same id, rather than
/// minting a second one, is what lets `POST /api/reports/submit` find it again later:
/// `ReportSubmitService.SubmitAsync` already treats a `request.Id` that matches an existing Report
/// as an update-in-place (`existingReport ?? new Report {...}`) rather than a duplicate create —
/// the exact same shape it uses for a schedule-started rapportino
/// (`ReportLifecycleService.StartFromScheduleAsync`, `POST /api/schedules/{id}/start`, not yet
/// consumed by mobile). So the local `draft_reports` row created here is keyed by the backend's
/// own id, not a new one — the two are the same report from the very first write.
///
/// ## Hydration (hours + location), and the zero-worklogs fallback
///
/// The create call's response is just `{ id }` — no staff rows and no resolved location in it
/// (see `CantiereReportApiClient.createFromCantiereWorklogs`). A follow-up `GET /api/reports/{id}`
/// reads back what the server actually seeded: the `staff` rows, and the real (non-blank)
/// `locationId` the backend already resolved
/// (`ResolveLocationIdForCantiereAutoFillAsync`) — carrying that over matters because
/// `ReportSubmitService.SubmitAsync` later does `report.LocationId = request.LocationId`
/// unconditionally, so a blank local `locationId` left un-hydrated would otherwise overwrite the
/// backend's real value the moment this draft is submitted. If the follow-up read fails (e.g. the
/// connection drops between the two calls), the backend Report still exists — degrading to the
/// zero-worklogs fallback below rather than rethrowing avoids stranding it with no local draft
/// pointing at it at all.
///
/// When the fetched staff list comes back empty — the caller had zero unconsumed worklogs for
/// this cantiere, which the backend always allows (see
/// `IReportService.CreateFromCantiereWorkLogsAsync`'s own doc comment) — no staff row is seeded
/// here either, for the same reason [createLocalDraft] no longer does: the Ore tile seeds the
/// creating technician itself, on first open, only if the staff list is still empty.
///
/// ## Offline (P2-6)
///
/// Everything above needs the server. When the create call cannot reach it — no network, a
/// timeout, or the server faulting — this degrades to an ordinary local draft via
/// [createLocalDraft] with the cantiere attached: a client-generated GUID, no seeded hours (the
/// Ore step's cantiere suggestions come from the local punch log while offline), submitted later
/// through the normal queue. `ReportSubmitService.SubmitAsync` creates the report on that path and
/// stamps `CantiereId` from `SubmitReportRequest.CantiereId`, so the cantiere link that used to be
/// settable only by the server-side create call survives the offline detour.
///
/// A 4xx does NOT degrade: a 403 (the caller is not assigned to this cantiere) or a 400 is the
/// server's answer, and hiding it behind a draft that would fail identically at submit time only
/// delays the truth.
Future<String?> createCantiereReportDraft(
  WidgetRef ref, {
  required String cantiereId,
  required String cantiereName,
  String? customerId,
  String? tenantId,
  String? workAddress,
}) async {
  final internalUserId = await ref.read(internalUserIdProvider.future);
  if (internalUserId == null) return null;

  final api = ref.read(cantiereReportApiClientProvider);
  final String reportId;
  try {
    reportId = await api.createFromCantiereWorklogs(cantiereId);
  } on DioException catch (e) {
    // P2-6 — the offline half of this flow. On site, with no usable network or the server
    // faulting, creating a rapportino must still work: it is the whole point of an offline-first
    // field app, and it used to fail here with a toast and nothing else. Degrading to an ordinary
    // local draft (client GUID, cantiere attached) matches the backend's own ruling for the
    // zero-worklogs case — "fall back to manual entry rather than blocking creation" — and the
    // hours are then entered by hand and submitted through the normal queue.
    //
    // Only a transport failure or a server fault degrades here. A 4xx is the server answering: a
    // 403 "non sei assegnato a questo cantiere" or a 400 must reach the technician as it does
    // today, not be papered over with a draft that will fail the same way later.
    if (!isTransportOrServerFault(e)) rethrow;
    debugPrint(
      'createCantiereReportDraft: POST /api/reports/from-cantiere-worklogs failed ($e) — '
      'creating an offline draft instead, hours to be entered manually.',
    );
    return createLocalDraft(
      ref,
      title: 'Rapporto di intervento — $cantiereName',
      cantiereId: cantiereId,
      customerId: customerId,
      tenantId: tenantId,
      workAddress: workAddress,
    );
  }

  ReportSeedDto seed = const ReportSeedDto(locationId: null, staff: []);
  try {
    seed = await api.fetchReportSeed(reportId);
  } catch (e) {
    // Best-effort: see this function's doc comment on why a failure here degrades to the
    // zero-worklogs fallback instead of losing the backend report that already exists. Logged
    // (not surfaced to the technician — the fallback already keeps the flow usable) so a tenant
    // whose permission matrix denies RapportiniReportRead to technicians is traceable in device
    // logs instead of silently looking like "auto-fill just doesn't work". A 401/403 here means
    // the create call above succeeded under a different permission than this read needs; anything
    // else is an ordinary transport/network failure.
    final statusCode = e is DioException ? e.response?.statusCode : null;
    final isAuthFailure = statusCode == 401 || statusCode == 403;
    debugPrint(
      isAuthFailure
          ? 'createCantiereReportDraft: GET /api/reports/$reportId denied ($statusCode) — check '
                'RapportiniReportRead for this tenant/role. Falling back to blank hours.'
          : 'createCantiereReportDraft: fetchReportSeed($reportId) failed ($e) — falling back to '
                'blank hours.',
    );
  }
  final staffSeeds = seed.staff;

  final db = ref.read(appDatabaseProvider);
  final resolvedTenantId = tenantId ?? await resolveDeviceTenantId(db);
  final repo = ref.read(draftReportRepositoryProvider);
  final now = DateTime.now().toUtc();

  await repo.createDraft(
    DraftReportsCompanion.insert(
      id: reportId,
      tenantId: resolvedTenantId,
      createdAt: now,
      title: 'Rapporto di intervento — $cantiereName',
      insertedUserId: internalUserId,
      locationId: seed.locationId ?? '',
      cantiereId: Value(cantiereId),
      customerId: Value(customerId),
      // The stale-submit guard. The backend already created this Report, so the follow-up
      // fetchReportSeed above is the phone's only sighting of the server's row: its `version` is
      // captured here and sent back on submit. If that fetch failed the seed is blank and the
      // version stays null — the submit then carries no version and the server skips the check,
      // which is the honest degradation (the phone genuinely never saw a version) rather than an
      // invented one that would 409 against every submit.
      expectedVersion: Value(seed.version),
      metadataJson: Value(
        (workAddress?.isNotEmpty ?? false)
            ? jsonEncode({'workAddress': workAddress})
            : null,
      ),
      isLocalOnly: const Value(true),
      stato: const Value('Bozza'),
    ),
  );

  if (staffSeeds.isNotEmpty) {
    for (final s in staffSeeds) {
      await repo.upsertStaff(
        ReportStaffTableCompanion.insert(
          id: _uuid.v4(),
          tenantId: resolvedTenantId,
          createdAt: now,
          reportId: reportId,
          userId: s.userId,
          hoursWorked: Value(s.hoursWorked),
          kmTraveled: Value(s.kmTraveled),
          startTime: Value(s.startTime),
          endTime: Value(s.endTime),
        ),
      );
    }
  }

  return reportId;
}
