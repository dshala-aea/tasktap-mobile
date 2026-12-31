// dart format width=100
import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/reports/extension_values.dart';
import '../extension_fields/extension_fields_api_client.dart'
    show decodeExtensionValues, mirroredExtensionDefinitions;
import '../local/app_database.dart';
import '../sync/draft_submission_state.dart';

// ══════════════════════════════════════════════════════════════════════════════
// DraftReportRepository
//
// All CRUD for draft_reports + child tables (staff, materiali, controlli,
// allegati).  Everything runs against the local Drift DB — zero network.
// ══════════════════════════════════════════════════════════════════════════════

class DraftReportRepository {
  DraftReportRepository(this._db);

  final AppDatabase _db;

  /// Reports the technician picked a file for or removed something from, while the app has been
  /// running. An untouched-draft discard never deletes these: the row can still look as created.
  final Set<String> touchedReportIds = {};

  // ── Draft header ───────────────────────────────────────────────────────────

  /// Create a new local-only draft, returning its id.
  Future<String> createDraft(DraftReportsCompanion companion) async {
    await _db.into(_db.draftReports).insert(companion);
    return companion.id.value;
  }

  /// Upsert the draft header (used for autosave on every field change).
  Future<void> saveDraft(DraftReportsCompanion companion) async {
    await _db.into(_db.draftReports).insertOnConflictUpdate(companion);
  }

  /// Load a single draft by id.
  Future<DraftReport?> getDraft(String id) async {
    return (_db.select(_db.draftReports)..where((r) => r.id.equals(id))).getSingleOrNull();
  }

  /// Stream a single draft (reactive — re-emits on every save).
  Stream<DraftReport?> watchDraft(String id) {
    return (_db.select(_db.draftReports)..where((r) => r.id.equals(id))).watchSingleOrNull();
  }

  /// Stream all local-only drafts, newest first.
  Stream<List<DraftReport>> watchLocalDrafts() {
    return (_db.select(_db.draftReports)
          ..where((r) => r.isLocalOnly.equals(true))
          ..orderBy([(r) => OrderingTerm.desc(r.updatedAt)]))
        .watch();
  }

  /// Stream every report this device knows about — local-only drafts plus reports synced down
  /// after leaving the draft state (Inviato/Controllato/Fatturato/Respinto/Annullato — see
  /// SyncService's `submittedReports` upsert) — newest first.
  ///
  /// Every row in `draft_reports` already belongs to the signed-in technician (both the
  /// local-draft and the synced-down queries are scoped server/client-side to this account), so
  /// unlike [watchLocalDrafts] there is no `isLocalOnly` filter to apply: a report that left this
  /// device's local-only state by being submitted is still this technician's own report, and the
  /// Rapportini list needs to keep showing it (with its up-to-date status) rather than have it
  /// disappear the moment `markSubmitted`/a sync clears the flag.
  Stream<List<DraftReport>> watchAllReports() {
    return (_db.select(_db.draftReports)..orderBy([(r) => OrderingTerm.desc(r.updatedAt)])).watch();
  }

  // ── Extension fields ("Altri campi") ──────────────────────────────────────

  /// The custom-field values stored on this draft (key → text); empty when none were ever saved.
  Future<Map<String, String>> getExtensionValues(String reportId) async {
    final draft = await getDraft(reportId);
    return decodeExtensionValues(draft?.extensionValues);
  }

  /// Stores [values] as the draft's custom-field values. Touches only that column, so it cannot
  /// race the editor's own header autosave.
  Future<void> setExtensionValues(String reportId, Map<String, String> values) async {
    await (_db.update(_db.draftReports)..where((r) => r.id.equals(reportId))).write(
      DraftReportsCompanion(extensionValues: Value(jsonEncode(values))),
    );
  }

  /// What `SubmitReportRequest.extensionValues` must carry for this draft: the effective value of
  /// every active `report` definition the device knows (stored → default → empty), or null when the
  /// mirror holds none.
  ///
  /// Null is deliberate, not "no values": it tells the server this build does not own the field,
  /// so stored values stay untouched and nothing is enforced. That is the right answer when the
  /// device has no definitions — a tenant with no custom fields, or a seat the server withheld
  /// them from — and the only safe one: sending an empty map would assert "these are all of the
  /// report's values".
  Future<Map<String, String>?> buildSubmitExtensionValues(String reportId) async {
    final definitions = await mirroredExtensionDefinitions(_db, 'report');
    if (definitions.isEmpty) return null;
    return effectiveExtensionValues(definitions, await getExtensionValues(reportId));
  }

  /// Delete a draft and all its children.
  Future<void> deleteDraft(String reportId) async {
    await _db.transaction(() async {
      await (_db.delete(_db.reportStaffTable)..where((s) => s.reportId.equals(reportId))).go();
      // The segments hang off the same report as the staff rows above — a deleted rapportino must
      // not leave the intervals that justified its hours behind.
      await (_db.delete(_db.reportStaffSegments)..where((g) => g.reportId.equals(reportId))).go();
      await (_db.delete(_db.reportMateriali)..where((m) => m.reportId.equals(reportId))).go();
      await (_db.delete(_db.reportControlli)..where((c) => c.reportId.equals(reportId))).go();
      await (_db.delete(_db.reportStrumenti)..where((s) => s.reportId.equals(reportId))).go();
      await (_db.delete(_db.reportAllegati)..where((a) => a.entityId.equals(reportId))).go();
      await (_db.delete(_db.draftReports)..where((r) => r.id.equals(reportId))).go();
    });
  }

  // ── Strumenti ──────────────────────────────────────────────────────────────
  //
  // `report_strumenti` holds two origins (see the table's doc comment): server rows (isLocal
  // false, replaced by sync) and the selection authored on this device (isLocal true). The editor
  // and the submit builder only ever read/write the local ones, plus the server ones once as a
  // seed.

  /// The selection authored on this device for [reportId].
  Future<List<ReportStrumentoRow>> getLocalStrumenti(String reportId) {
    return (_db.select(_db.reportStrumenti)
          ..where((s) => s.reportId.equals(reportId) & s.isLocal.equals(true))
          ..orderBy([(s) => OrderingTerm.asc(s.name), (s) => OrderingTerm.asc(s.id)]))
        .get();
  }

  /// The instruments the server holds for [reportId] (synced down, isLocal false).
  Future<List<ReportStrumentoRow>> getServerStrumenti(String reportId) {
    return (_db.select(
      _db.reportStrumenti,
    )..where((s) => s.reportId.equals(reportId) & s.isLocal.equals(false))).get();
  }

  /// The local instrument catalogue (every active tenant instrument the last sync delivered).
  Future<List<StrumentoRow>> getStrumentiCatalogue() => _db.select(_db.strumenti).get();

  /// Writes the first selection for a draft and flips `strumentiPrefilled` in ONE transaction, so
  /// a crash cannot leave a selection without the flag (it would be re-seeded over the technician's
  /// edits) or the flag without a selection.
  Future<void> seedLocalStrumenti(
    String reportId,
    List<ReportStrumentiCompanion> rows, {
    required bool markPrefilled,
  }) {
    return _db.transaction(() async {
      for (final r in rows) {
        await _db.into(_db.reportStrumenti).insertOnConflictUpdate(r);
      }
      if (markPrefilled) {
        await (_db.update(_db.draftReports)..where((d) => d.id.equals(reportId))).write(
          const DraftReportsCompanion(strumentiPrefilled: Value(true)),
        );
      }
    });
  }

  Future<void> upsertLocalStrumento(ReportStrumentiCompanion row) async {
    await _db.into(_db.reportStrumenti).insertOnConflictUpdate(row);
  }

  /// Writes only the columns [change] carries (the notes) on the local row of one instrument.
  Future<void> updateLocalStrumentoNotes(
    String reportId,
    String strumentoId,
    ReportStrumentiCompanion change,
  ) async {
    await (_db.update(_db.reportStrumenti)..where(
          (s) =>
              s.reportId.equals(reportId) &
              s.strumentoId.equals(strumentoId) &
              s.isLocal.equals(true),
        ))
        .write(change);
  }

  Future<void> deleteLocalStrumento(String reportId, String strumentoId) async {
    await (_db.delete(_db.reportStrumenti)..where(
          (s) =>
              s.reportId.equals(reportId) &
              s.strumentoId.equals(strumentoId) &
              s.isLocal.equals(true),
        ))
        .go();
  }

  // ── Staff ──────────────────────────────────────────────────────────────────

  Future<void> upsertStaff(ReportStaffTableCompanion companion) async {
    await _db.into(_db.reportStaffTable).insertOnConflictUpdate(companion);
  }

  Future<void> deleteStaff(String staffId) async {
    await (_db.delete(_db.reportStaffTable)..where((s) => s.id.equals(staffId))).go();
  }

  Future<List<ReportStaffTableData>> getStaff(String reportId) async {
    return (_db.select(_db.reportStaffTable)..where((s) => s.reportId.equals(reportId))).get();
  }

  Stream<List<ReportStaffTableData>> watchStaff(String reportId) {
    return (_db.select(_db.reportStaffTable)
          ..where((s) => s.reportId.equals(reportId))
          ..orderBy([(s) => OrderingTerm.asc(s.createdAt)]))
        .watch();
  }

  // ── Staff segments ─────────────────────────────────────────────────────────
  //
  // The intervals a staff row's hours were measured from. They are keyed by `(reportId, userId)`,
  // matching the server's own row, and are shared with SyncService: a sync replaces them for
  // every report in its payload's version set (see `_applyReportAggregate`). No merge path here on
  // purpose — the payload is the authority once the report is server-known.

  /// A report's intervals, oldest first. Ordered here rather than relying on rowid: a hydrated
  /// list only looks chronological by luck otherwise, and the order it arrives in is the order the
  /// editor holds and a submit body would serialise.
  Future<List<ReportStaffSegment>> getSegments(String reportId) =>
      (_db.select(_db.reportStaffSegments)
            ..where((s) => s.reportId.equals(reportId))
            ..orderBy([(s) => OrderingTerm.asc(s.startUtc), (s) => OrderingTerm.asc(s.id)]))
          .get();

  Future<void> upsertSegments(List<ReportStaffSegmentsCompanion> rows) async {
    await _db.batch((b) => b.insertAllOnConflictUpdate(_db.reportStaffSegments, rows));
  }

  /// Intervals belong to `(reportId, userId)`, so removing the technician removes their taps —
  /// a re-added colleague must not inherit the previous person's intervals.
  Future<void> deleteSegmentsForStaff(String reportId, String userId) async {
    await (_db.delete(
      _db.reportStaffSegments,
    )..where((s) => s.reportId.equals(reportId) & s.userId.equals(userId))).go();
  }

  // ── Materiali ──────────────────────────────────────────────────────────────

  Future<void> upsertMateriale(ReportMaterialiCompanion companion) async {
    await _db.into(_db.reportMateriali).insertOnConflictUpdate(companion);
  }

  Future<void> deleteMateriale(String materialeId) async {
    await (_db.delete(_db.reportMateriali)..where((m) => m.id.equals(materialeId))).go();
  }

  Future<List<ReportMaterialiData>> getMateriali(String reportId) async {
    return (_db.select(_db.reportMateriali)..where((m) => m.reportId.equals(reportId))).get();
  }

  Stream<List<ReportMaterialiData>> watchMateriali(String reportId) {
    return (_db.select(_db.reportMateriali)
          ..where((m) => m.reportId.equals(reportId))
          ..orderBy([(m) => OrderingTerm.asc(m.createdAt)]))
        .watch();
  }

  // ── Controlli ──────────────────────────────────────────────────────────────

  Future<void> upsertControllo(ReportControlliCompanion companion) async {
    await _db.into(_db.reportControlli).insertOnConflictUpdate(companion);
  }

  Future<void> upsertControlli(List<ReportControlliCompanion> companions) async {
    await _db.batch((b) => b.insertAllOnConflictUpdate(_db.reportControlli, companions));
  }

  Future<void> deleteControlli(List<String> rowIds) async {
    await (_db.delete(_db.reportControlli)..where((c) => c.id.isIn(rowIds))).go();
  }

  Future<List<ReportControlliData>> getControlli(String reportId) async {
    return (_db.select(_db.reportControlli)..where((c) => c.reportId.equals(reportId))).get();
  }

  Stream<List<ReportControlliData>> watchControlli(String reportId) {
    return (_db.select(_db.reportControlli)..where((c) => c.reportId.equals(reportId))).watch();
  }

  Future<void> deleteControllo(String rowId) async {
    await (_db.delete(_db.reportControlli)..where((c) => c.id.equals(rowId))).go();
  }

  // ── Allegati ───────────────────────────────────────────────────────────────

  Future<void> insertAllegato(ReportAllegatiCompanion companion) async {
    await _db.into(_db.reportAllegati).insert(companion);
  }

  Future<void> deleteAllegato(String allegatoId) async {
    await (_db.delete(_db.reportAllegati)..where((a) => a.id.equals(allegatoId))).go();
  }

  Future<List<ReportAllegatiData>> getAllegati(String reportId) async {
    return (_db.select(_db.reportAllegati)..where((a) => a.entityId.equals(reportId))).get();
  }

  Stream<List<ReportAllegatiData>> watchAllegati(String reportId) {
    return (_db.select(_db.reportAllegati)
          ..where((a) => a.entityId.equals(reportId))
          ..orderBy([(a) => OrderingTerm.asc(a.createdAt)]))
        .watch();
  }

  // ── Signature helpers ──────────────────────────────────────────────────────
  // Signatures are stored as allegati with special content types.
  // Returns the allegato id so the draft header can reference it.

  // ── Submission state ───────────────────────────────────────────────────────

  /// Update the submission state machine field on a draft.
  /// Only the provided fields are changed; others remain untouched.
  Future<void> updateSubmissionState({
    required String reportId,
    required DraftSubmissionState state,
    String? idempotencyKey,
    String? error,
    bool clearError = false,
    int? attempts,
    bool? errorTransient,
  }) async {
    final companion = DraftReportsCompanion(
      id: Value(reportId),
      submissionState: Value(state.toPersistedString()),
      updatedAt: Value(DateTime.now().toUtc()),
      idempotencyKey: idempotencyKey != null ? Value(idempotencyKey) : const Value.absent(),
      submissionError: clearError || error == null ? const Value(null) : Value(error),
      submissionAttempts: attempts != null ? Value(attempts) : const Value.absent(),
      submissionErrorTransient: errorTransient != null
          ? Value(errorTransient)
          : const Value.absent(),
    );
    await (_db.update(_db.draftReports)..where((r) => r.id.equals(reportId))).write(companion);
  }

  /// Fetch all drafts currently in [readyToSubmit] state.
  Future<List<DraftReport>> getDraftsReadyToSubmit() async {
    return (_db.select(_db.draftReports)..where(
          (r) => r.submissionState.equals(DraftSubmissionState.readyToSubmit.toPersistedString()),
        ))
        .get();
  }

  /// `failed` drafts whose last failure was transient and that still have retry budget
  /// (`submissionAttempts < maxAttempts`). These are re-sent unattended on reconnect, app resume
  /// and the startup flush; anything else stays `failed` until the technician taps "Riprova".
  Future<List<DraftReport>> getRetryableFailedDrafts({required int maxAttempts}) async {
    return (_db.select(_db.draftReports)..where(
          (r) =>
              r.submissionState.equals(DraftSubmissionState.failed.toPersistedString()) &
              r.submissionErrorTransient.equals(true) &
              r.submissionAttempts.isSmallerThanValue(maxAttempts),
        ))
        .get();
  }

  /// Puts drafts left in `uploadingMedia`/`submitting` (the app was killed mid-send) back to
  /// `readyToSubmit`. Returns how many rows were reset.
  Future<int> resetInterruptedSubmissions() async {
    return (_db.update(_db.draftReports)..where(
          (r) => r.submissionState.isIn([
            DraftSubmissionState.uploadingMedia.toPersistedString(),
            DraftSubmissionState.submitting.toPersistedString(),
          ]),
        ))
        .write(
          DraftReportsCompanion(
            submissionState: Value(DraftSubmissionState.readyToSubmit.toPersistedString()),
            updatedAt: Value(DateTime.now().toUtc()),
          ),
        );
  }

  /// Return all [ReportAllegatiData] for [reportId] that are still pending upload.
  Future<List<ReportAllegatiData>> getPendingAllegati(String reportId) async {
    return (_db.select(
      _db.reportAllegati,
    )..where((a) => a.entityId.equals(reportId) & a.isPendingUpload.equals(true))).get();
  }

  /// Mark an allegato as uploaded; replace its local id with the server id.
  Future<void> markAllegatoUploaded({
    required String localId,
    required String serverAllegatoId,
  }) async {
    // If the server echoed the same id, just clear the flag.
    if (localId == serverAllegatoId) {
      await (_db.update(_db.reportAllegati)..where((a) => a.id.equals(localId))).write(
        const ReportAllegatiCompanion(isPendingUpload: Value(false)),
      );
      return;
    }
    // Otherwise replace the row with a new id (server assigned a different UUID).
    final existing = await (_db.select(
      _db.reportAllegati,
    )..where((a) => a.id.equals(localId))).getSingleOrNull();
    if (existing == null) return;

    await _db.transaction(() async {
      await (_db.delete(_db.reportAllegati)..where((a) => a.id.equals(localId))).go();
      await _db
          .into(_db.reportAllegati)
          .insert(
            existing
                .toCompanion(true)
                .copyWith(id: Value(serverAllegatoId), isPendingUpload: const Value(false)),
          );
    });
  }

  /// Update the draft header's signature allegato id after a successful upload.
  Future<void> updateSignatureAllegatoId({
    required String reportId,
    required bool isCustomer,
    required String serverAllegatoId,
  }) async {
    final companion = isCustomer
        ? DraftReportsCompanion(
            customerSignatureAllegatoId: Value(serverAllegatoId),
            updatedAt: Value(DateTime.now().toUtc()),
          )
        : DraftReportsCompanion(
            technicianSignatureAllegatoId: Value(serverAllegatoId),
            updatedAt: Value(DateTime.now().toUtc()),
          );
    await (_db.update(_db.draftReports)..where((r) => r.id.equals(reportId))).write(companion);
  }

  /// Mark a draft as submitted (clear isLocalOnly flag).
  Future<void> markSubmitted(String reportId) async {
    await (_db.update(_db.draftReports)..where((r) => r.id.equals(reportId))).write(
      DraftReportsCompanion(
        isLocalOnly: const Value(false),
        stato: const Value('Inviato'),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
    // The server has seen the factor the person confirmed. Sent again, it would ask for a row the
    // server holds unconverted to be computed again, and move stock on a submit that changes nothing.
    await (_db.update(_db.reportMateriali)..where((m) => m.reportId.equals(reportId))).write(
      const ReportMaterialiCompanion(fattoreMostrato: Value(null)),
    );
  }

  // ── Signature helpers ──────────────────────────────────────────────────────
  // Signatures are stored as allegati with special content types.
  // Returns the allegato id so the draft header can reference it.

  Future<String> saveSignature({
    required String reportId,
    required String allegatoId,
    required String tenantId,
    required String uploadedByUserId,
    required Uint8List bytes,
    required String localPath,
    required bool isCustomer,
    double? capturedLatitude,
    double? capturedLongitude,
    DateTime? capturedAt,
  }) async {
    final companion = ReportAllegatiCompanion.insert(
      id: allegatoId,
      tenantId: tenantId,
      createdAt: DateTime.now().toUtc(),
      fileName: isCustomer ? 'firma_cliente.png' : 'firma_tecnico.png',
      contentType: 'image/png',
      sizeBytes: bytes.length,
      storagePath: localPath,
      url: localPath,
      entityType: 1, // Report
      entityId: reportId,
      uploadedByUserId: uploadedByUserId,
      isPendingUpload: const Value(true),
      capturedLatitude: Value(capturedLatitude),
      capturedLongitude: Value(capturedLongitude),
      capturedAt: Value(capturedAt),
    );
    await _db.into(_db.reportAllegati).insertOnConflictUpdate(companion);
    return allegatoId;
  }
}
