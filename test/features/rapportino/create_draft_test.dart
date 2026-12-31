// dart format width=100
// test/features/rapportino/create_draft_test.dart
//
// Tests for createReworkDraft — the "Rielabora" affordance a rejected (Respinto) rapportino
// gets on RapportinoViewScreen (mobile audit item #1).
//
// The backend's ReportStateMachine only allows Bozza → Inviato (CanInvia requires
// Stato == Bozza), so a Respinto report cannot be resubmitted under its own id. Rework instead
// clones the rejected report's data into a brand-new local draft — this file verifies that clone:
// header fields, staff/materiali/controlli rows, and that signatures are deliberately NOT carried
// over (they attest to a version of the report the office already rejected).

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/reports/cantiere_report_api_client.dart';
import 'package:tasktap_mobile/data/reports/draft_report_repository.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart' show appDatabaseProvider;
import 'package:tasktap_mobile/domain/auth/auth_user.dart';
import 'package:tasktap_mobile/features/rapportino/create_draft.dart';
import 'package:tasktap_mobile/presentation/providers/auth_providers.dart';

// ── Fakes ─────────────────────────────────────────────────────────────────────

/// Returns [reportIdToReturn] from [createFromCantiereWorklogs] and a [ReportSeedDto] built from
/// [locationIdToReturn]/[staffToReturn] from [fetchReportSeed] — never touches the network.
class _FakeCantiereReportApiClient extends CantiereReportApiClient {
  _FakeCantiereReportApiClient({
    this.reportIdToReturn = 'report-1',
    this.locationIdToReturn,
    this.staffToReturn = const [],
    this.versionToReturn,
  }) : super(Dio());

  final String reportIdToReturn;
  final String? locationIdToReturn;
  final List<ReportStaffSeedDto> staffToReturn;
  final String? versionToReturn;

  String? calledWithCantiereId;

  /// When set, [fetchReportSeed] throws instead of returning the fake seed — used to prove the
  /// zero-worklogs fallback also covers a network drop between the two calls.
  Object? throwsOnFetchStaff;

  /// When set, [createFromCantiereWorklogs] throws it instead of returning an id — used to prove
  /// the P2-6 offline fallback (transport/5xx) and that a 4xx still surfaces to the technician.
  Object? throwsOnCreate;

  @override
  Future<String> createFromCantiereWorklogs(String cantiereId) async {
    calledWithCantiereId = cantiereId;
    final failure = throwsOnCreate;
    if (failure != null) throw failure;
    return reportIdToReturn;
  }

  @override
  Future<ReportSeedDto> fetchReportSeed(String reportId) async {
    if (throwsOnFetchStaff != null) throw throwsOnFetchStaff!;
    return ReportSeedDto(
      locationId: locationIdToReturn,
      staff: staffToReturn,
      version: versionToReturn,
    );
  }
}

AppDatabase _makeDb() => AppDatabase(NativeDatabase.memory());

final _testUser = AuthUser(
  id: 'user-2',
  email: 'tecnico@example.com',
  accessToken: 'tok',
  refreshToken: 'ref',
  expiresAt: DateTime.utc(2030, 1, 1),
);

/// The signed-in user's INTERNAL database id, as `internalUserIdProvider` would resolve it —
/// deliberately a different string from `_testUser.id` (which stands in for the Zitadel OIDC
/// sub), so a test that accidentally read the wrong provider would fail loudly instead of
/// happening to match.
const _testInternalUserId = 'internal-guid-2';

/// Pumps a tiny widget tree, exposing a real WidgetRef via a Consumer (createReworkDraft, like
/// createLocalDraft, takes a WidgetRef — it is meant to be called from a widget callback).
Future<String?> _callCreateReworkDraft(
  WidgetTester tester,
  ProviderContainer container,
  DraftReport source,
) async {
  String? result;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) {
            return ElevatedButton(
              onPressed: () async {
                result = await createReworkDraft(ref, source);
              },
              child: const Text('go'),
            );
          },
        ),
      ),
    ),
  );
  await tester.tap(find.text('go'));
  await tester.pumpAndSettle();
  return result;
}

/// A real GUID (v4), matching what `POST /api/reports/{id:guid}/attachments` and
/// `SubmitReportRequest.Id` (a `Guid` field, backend-side) actually accept — the format bug this
/// file guards against had every attachment upload 404 at the route level, since a
/// `draft-<timestamp>` string never matches `{id:guid}`.
final _guidPattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

Future<String?> _callCreateLocalDraft(
  WidgetTester tester,
  ProviderContainer container, {
  required String title,
  String? ticketId,
  String? cantiereId,
  String? customerId,
  String? tenantId,
  String? workAddress,
}) async {
  String? result;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) {
            return ElevatedButton(
              onPressed: () async {
                result = await createLocalDraft(
                  ref,
                  title: title,
                  ticketId: ticketId,
                  cantiereId: cantiereId,
                  customerId: customerId,
                  tenantId: tenantId,
                  workAddress: workAddress,
                );
              },
              child: const Text('go'),
            );
          },
        ),
      ),
    ),
  );
  await tester.tap(find.text('go'));
  await tester.pumpAndSettle();
  return result;
}

Future<String?> _callCreateCantiereReportDraft(
  WidgetTester tester,
  ProviderContainer container, {
  required String cantiereId,
  required String cantiereName,
  String? customerId,
  String? tenantId,
  String? workAddress,
}) async {
  String? result;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) {
            return ElevatedButton(
              onPressed: () async {
                result = await createCantiereReportDraft(
                  ref,
                  cantiereId: cantiereId,
                  cantiereName: cantiereName,
                  customerId: customerId,
                  tenantId: tenantId,
                  workAddress: workAddress,
                );
              },
              child: const Text('go'),
            );
          },
        ),
      ),
    ),
  );
  await tester.tap(find.text('go'));
  await tester.pumpAndSettle();
  return result;
}

/// Same as [_callCreateCantiereReportDraft], but catches whatever the call throws instead of
/// letting it escape the button callback (an uncaught async error would fail the test rather than
/// let it assert on the failure, which is the point for the 4xx case).
Future<(String?, Object?)> _callCantiereDraftCapturingError(
  WidgetTester tester,
  ProviderContainer container, {
  required String cantiereId,
  required String cantiereName,
}) async {
  String? result;
  Object? error;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) {
            return ElevatedButton(
              onPressed: () async {
                try {
                  result = await createCantiereReportDraft(
                    ref,
                    cantiereId: cantiereId,
                    cantiereName: cantiereName,
                  );
                } catch (e) {
                  error = e;
                }
              },
              child: const Text('go'),
            );
          },
        ),
      ),
    ),
  );
  await tester.tap(find.text('go'));
  await tester.pumpAndSettle();
  return (result, error);
}

DraftReportsCompanion _rejectedReportCompanion({String id = 'report-1'}) =>
    DraftReportsCompanion.insert(
      id: id,
      tenantId: 'tenant-1',
      createdAt: DateTime.utc(2026, 6, 1),
      title: 'Manutenzione impianto',
      scheduleId: const Value('sched-1'),
      ticketId: const Value('ticket-1'),
      customerId: const Value('cust-1'),
      details: const Value('Sostituita guarnizione'),
      technicianNotes: const Value('Da ricontrollare tra 6 mesi'),
      insertedUserId: 'tecnico-1',
      locationId: 'loc-1',
      materialiNotRequired: const Value(false),
      isLocalOnly: const Value(false),
      stato: const Value('Respinto'),
      submissionState: const Value('submitted'),
      customerSignatureAllegatoId: const Value('sig-c-1'),
      technicianSignatureAllegatoId: const Value('sig-t-1'),
      customerSignoffText: const Value('Confermo accettazione'),
    );

void main() {
  late AppDatabase db;
  late DraftReportRepository repo;

  setUp(() {
    db = _makeDb();
    repo = DraftReportRepository(db);
  });

  tearDown(() async => db.close());

  ProviderContainer buildContainer({
    AuthUser? user,
    CantiereReportApiClient? cantiereReportApi,
  }) => ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      currentUserProvider.overrideWithValue(user),
      // Mirrors currentUserProvider's null-ness: no signed-in user means no resolved internal
      // id either, matching the real app's "never fetched /api/Auth/me" state.
      internalUserIdProvider.overrideWith((ref) async => user != null ? _testInternalUserId : null),
      if (cantiereReportApi != null)
        cantiereReportApiClientProvider.overrideWithValue(cantiereReportApi),
    ],
  );

  group('createLocalDraft', () {
    testWidgets('generates a real GUID id, not a draft-<timestamp> string', (tester) async {
      final container = buildContainer(user: _testUser);
      addTearDown(container.dispose);

      final id = await _callCreateLocalDraft(tester, container, title: 'Nuovo rapportino');

      expect(id, isNotNull);
      expect(
        _guidPattern.hasMatch(id!),
        isTrue,
        reason:
            'must satisfy POST /api/reports/{id:guid}/attachments — a draft-<timestamp> '
            'string never matches that route',
      );
    });

    testWidgets('persists cantiereId — a cantiere-created rapportino keeps its link', (
      tester,
    ) async {
      final container = buildContainer(user: _testUser);
      addTearDown(container.dispose);

      final id = await _callCreateLocalDraft(
        tester,
        container,
        title: 'Rapporto di intervento — Cantiere Via Roma',
        cantiereId: 'cant-1',
        customerId: 'cust-1',
        tenantId: 'tenant-1',
      );

      final draft = await repo.getDraft(id!);
      expect(draft!.cantiereId, 'cant-1');
      expect(draft.ticketId, isNull, reason: 'a cantiere-originated draft has no ticket link');
    });

    testWidgets('persists workAddress into metadataJson, readable back through the editor state', (
      tester,
    ) async {
      final container = buildContainer(user: _testUser);
      addTearDown(container.dispose);

      final id = await _callCreateLocalDraft(
        tester,
        container,
        title: 'Rapporto di intervento — Cantiere Via Roma',
        workAddress: 'Via Roma 10, Milano, 20100',
      );

      final draft = await repo.getDraft(id!);
      expect(draft!.metadataJson, contains('Via Roma 10, Milano, 20100'));
    });

    testWidgets('leaves metadataJson null when no workAddress is given', (tester) async {
      final container = buildContainer(user: _testUser);
      addTearDown(container.dispose);

      final id = await _callCreateLocalDraft(tester, container, title: 'Nuovo rapportino');

      final draft = await repo.getDraft(id!);
      expect(draft!.metadataJson, isNull);
    });

    testWidgets('does not seed a staff row — the Ore tile does that itself, on first open', (
      tester,
    ) async {
      final container = buildContainer(user: _testUser);
      addTearDown(container.dispose);

      final id = await _callCreateLocalDraft(tester, container, title: 'Nuovo rapportino');

      final staff = await repo.getStaff(id!);
      expect(
        staff,
        isEmpty,
        reason:
            'a staff row existing before the technician ever opened Ore used to prefill the '
            'list with a misleading entry; seeding now happens on Ore\'s first open instead '
            '(rapportino_form_screen_test.dart), not at draft-creation time',
      );
    });
  });

  group('createReworkDraft', () {
    testWidgets('generates a real GUID id, not a draft-<timestamp> string', (tester) async {
      await repo.createDraft(_rejectedReportCompanion());
      final source = (await repo.getDraft('report-1'))!;

      final container = buildContainer(user: _testUser);
      addTearDown(container.dispose);

      final newId = await _callCreateReworkDraft(tester, container, source);

      expect(newId, isNotNull);
      expect(_guidPattern.hasMatch(newId!), isTrue);
    });

    testWidgets('carries cantiereId over — a cantiere-linked rework keeps its link', (
      tester,
    ) async {
      await repo.createDraft(
        _rejectedReportCompanion(id: 'report-cant')
            .copyWith(ticketId: const Value(null), cantiereId: const Value('cant-1')),
      );
      final source = (await repo.getDraft('report-cant'))!;

      final container = buildContainer(user: _testUser);
      addTearDown(container.dispose);

      final newId = await _callCreateReworkDraft(tester, container, source);
      final newDraft = await repo.getDraft(newId!);

      expect(newDraft!.cantiereId, 'cant-1');
    });

    testWidgets('clones header fields into a new draft id, starting fresh as Bozza', (
      tester,
    ) async {
      await repo.createDraft(_rejectedReportCompanion());
      final source = (await repo.getDraft('report-1'))!;

      final container = buildContainer(user: _testUser);
      addTearDown(container.dispose);

      final newId = await _callCreateReworkDraft(tester, container, source);

      expect(newId, isNotNull);
      expect(newId, isNot('report-1'), reason: 'a new report id, not the rejected one');

      final newDraft = await repo.getDraft(newId!);
      expect(newDraft, isNotNull);
      expect(newDraft!.title, 'Manutenzione impianto');
      expect(newDraft.details, 'Sostituita guarnizione');
      expect(newDraft.technicianNotes, 'Da ricontrollare tra 6 mesi');
      expect(newDraft.ticketId, 'ticket-1');
      expect(newDraft.scheduleId, 'sched-1');
      expect(newDraft.customerId, 'cust-1');
      expect(newDraft.stato, 'Bozza');
      expect(newDraft.isLocalOnly, isTrue);
      expect(newDraft.submissionState, 'draft');

      // The rejected report itself is left exactly as it was.
      final original = await repo.getDraft('report-1');
      expect(original!.stato, 'Respinto');
    });

    testWidgets('does not carry over signatures or customer sign-off', (tester) async {
      await repo.createDraft(_rejectedReportCompanion());
      final source = (await repo.getDraft('report-1'))!;

      final container = buildContainer(user: _testUser);
      addTearDown(container.dispose);

      final newId = await _callCreateReworkDraft(tester, container, source);
      final newDraft = await repo.getDraft(newId!);

      expect(newDraft!.customerSignatureAllegatoId, isNull);
      expect(newDraft.technicianSignatureAllegatoId, isNull);
      expect(newDraft.customerSignoffText, isNull);
    });

    testWidgets('clones staff, materiali and controlli rows under the new report id', (
      tester,
    ) async {
      await repo.createDraft(_rejectedReportCompanion());
      await repo.upsertStaff(
        ReportStaffTableCompanion.insert(
          id: 's-1',
          tenantId: 'tenant-1',
          createdAt: DateTime.utc(2026, 6, 1),
          reportId: 'report-1',
          userId: 'user-1',
          hoursWorked: const Value(4.0),
          kmTraveled: const Value(20.0),
        ),
      );
      await repo.upsertMateriale(
        ReportMaterialiCompanion.insert(
          id: 'm-1',
          tenantId: 'tenant-1',
          createdAt: DateTime.utc(2026, 6, 1),
          reportId: 'report-1',
          freeTextName: const Value('Guarnizione'),
          quantity: 2.0,
        ),
      );
      await repo.upsertMateriale(
        ReportMaterialiCompanion.insert(
          id: 'm-2',
          tenantId: 'tenant-1',
          createdAt: DateTime.utc(2026, 6, 1),
          reportId: 'report-1',
          materialeId: const Value('art-1'),
          quantity: 2.0,
          unitOfMeasure: const Value('box'),
          convertiUnita: const Value(true),
          fattoreMostrato: const Value(100),
        ),
      );
      await repo.upsertControllo(
        ReportControlliCompanion.insert(
          id: 'c-1',
          tenantId: 'tenant-1',
          createdAt: DateTime.utc(2026, 6, 1),
          reportId: 'report-1',
          controlId: 'ctrl-1',
          stringValue: const Value('120 bar'),
          numberValue: const Value(120),
          note: const Value('misurato a freddo'),
          controlLabel: const Value('Pressione impianto'),
          assetId: const Value('asset-1'),
        ),
      );

      final source = (await repo.getDraft('report-1'))!;
      final container = buildContainer(user: _testUser);
      addTearDown(container.dispose);

      final newId = await _callCreateReworkDraft(tester, container, source);

      final newStaff = await repo.getStaff(newId!);
      expect(newStaff, hasLength(1));
      expect(newStaff.single.userId, 'user-1');
      expect(newStaff.single.hoursWorked, 4.0);
      expect(newStaff.single.id, isNot('s-1'), reason: 'a new row id, not reusing the source one');

      final newMateriali = await repo.getMateriali(newId);
      expect(newMateriali, hasLength(2));
      final free = newMateriali.firstWhere((m) => m.materialeId == null);
      expect(free.freeTextName, 'Guarnizione');
      expect(free.quantity, 2.0);
      expect(free.convertiUnita, isFalse);
      // The copy converts like its source, but nobody confirmed a factor on it.
      final art = newMateriali.firstWhere((m) => m.materialeId == 'art-1');
      expect(art.convertiUnita, isTrue);
      expect(art.fattoreMostrato, isNull);

      final newControlli = await repo.getControlli(newId);
      expect(newControlli, hasLength(1));
      expect(newControlli.single.controlId, 'ctrl-1');
      expect(newControlli.single.stringValue, '120 bar');
      // A copy carries every answer column, not just the text one: a numeric answer, the note, and
      // the label/asset snapshot that lets the duplicate name its own rows without the checklist.
      expect(newControlli.single.numberValue, 120);
      expect(newControlli.single.note, 'misurato a freddo');
      expect(newControlli.single.controlLabel, 'Pressione impianto');
      expect(newControlli.single.assetId, 'asset-1');

      // The rejected report's own child rows are untouched.
      expect((await repo.getStaff('report-1')).single.id, 's-1');
    });

    testWidgets(
      'clones job photos under the new report id as pending-upload, but never the signatures',
      (tester) async {
        await repo.createDraft(
          _rejectedReportCompanion().copyWith(
            customerSignatureAllegatoId: const Value('sig-c-1'),
            technicianSignatureAllegatoId: const Value('sig-t-1'),
          ),
        );
        await repo.insertAllegato(
          ReportAllegatiCompanion.insert(
            id: 'photo-1',
            tenantId: 'tenant-1',
            createdAt: DateTime.utc(2026, 6, 1),
            fileName: 'lavoro.jpg',
            contentType: 'image/jpeg',
            sizeBytes: 123,
            storagePath: '/tmp/lavoro.jpg',
            url: '/tmp/lavoro.jpg',
            entityType: 1,
            entityId: 'report-1',
            uploadedByUserId: 'user-1',
            isPendingUpload: const Value(false),
          ),
        );
        await repo.insertAllegato(
          ReportAllegatiCompanion.insert(
            id: 'sig-c-1',
            tenantId: 'tenant-1',
            createdAt: DateTime.utc(2026, 6, 1),
            fileName: 'firma-cliente.jpg',
            contentType: 'image/jpeg',
            sizeBytes: 45,
            storagePath: '/tmp/firma-cliente.jpg',
            url: '/tmp/firma-cliente.jpg',
            entityType: 1,
            entityId: 'report-1',
            uploadedByUserId: 'user-1',
            isPendingUpload: const Value(false),
          ),
        );

        final source = (await repo.getDraft('report-1'))!;
        final container = buildContainer(user: _testUser);
        addTearDown(container.dispose);

        final newId = await _callCreateReworkDraft(tester, container, source);

        final newAllegati = await repo.getAllegati(newId!);
        expect(newAllegati, hasLength(1), reason: 'the signature must not be copied as a photo');
        final photo = newAllegati.single;
        expect(photo.fileName, 'lavoro.jpg');
        expect(photo.storagePath, '/tmp/lavoro.jpg');
        expect(photo.id, isNot('photo-1'), reason: 'a new row id, not reusing the source one');
        expect(
          photo.isPendingUpload,
          isTrue,
          reason: 'must be re-uploaded fresh under the new report id',
        );

        // The rejected report's own allegati are untouched.
        expect(await repo.getAllegati('report-1'), hasLength(2));
      },
    );

    testWidgets('refuses (returns null) with no signed-in author, same as createLocalDraft', (
      tester,
    ) async {
      await repo.createDraft(_rejectedReportCompanion());
      final source = (await repo.getDraft('report-1'))!;

      final container = buildContainer(user: null);
      addTearDown(container.dispose);

      final newId = await _callCreateReworkDraft(tester, container, source);
      expect(newId, isNull);

      // Nothing was created. A one-shot query, not `.watchAllReports()`: a live `.watch()`
      // stream subscription left open inside a testWidgets body races this Flutter test binding's
      // teardown against Drift's NativeDatabase closing ("Bad state: Cannot close sink while
      // adding stream") — unrelated to correctness, but a `test`-vs-`testWidgets` interaction
      // worth avoiding here rather than working around per-run.
      final rows = await db.select(db.draftReports).get();
      expect(rows, hasLength(1));
    });
  });

  group('createCantiereReportDraft', () {
    testWidgets('degrades to a local draft when the create call cannot reach the server (P2-6)', (
      tester,
    ) async {
      final api = _FakeCantiereReportApiClient()
        ..throwsOnCreate = DioException.connectionError(
          requestOptions: RequestOptions(path: '/api/reports/from-cantiere-worklogs'),
          reason: 'offline',
        );
      final container = buildContainer(user: _testUser, cantiereReportApi: api);
      addTearDown(container.dispose);

      final id = await _callCreateCantiereReportDraft(
        tester,
        container,
        cantiereId: 'cant-1',
        cantiereName: 'Cantiere Via Roma',
      );

      // The create POST was attempted, then the fallback minted its own draft.
      expect(api.calledWithCantiereId, 'cant-1');
      expect(id, isNotNull);
      expect(
        _guidPattern.hasMatch(id!),
        isTrue,
        reason: 'a submit needs a real GUID — the offline draft is what it will be sent under',
      );

      final draft = await repo.getDraft(id);
      expect(draft, isNotNull);
      expect(
        draft!.cantiereId,
        'cant-1',
        reason:
            'the cantiere link is what makes the submit claim this site\'s punches; losing it '
            'offline would silently detach the rapportino from the worksite',
      );
      expect(draft.title, 'Rapporto di intervento — Cantiere Via Roma');
      expect(draft.isLocalOnly, isTrue);
      expect(draft.stato, 'Bozza');
    });

    testWidgets('a 5xx also degrades — the server faulting is not the technician\'s problem', (
      tester,
    ) async {
      final api = _FakeCantiereReportApiClient()
        ..throwsOnCreate = DioException(
          requestOptions: RequestOptions(path: '/api/reports/from-cantiere-worklogs'),
          response: Response(
            requestOptions: RequestOptions(path: '/api/reports/from-cantiere-worklogs'),
            statusCode: 503,
          ),
          type: DioExceptionType.badResponse,
        );
      final container = buildContainer(user: _testUser, cantiereReportApi: api);
      addTearDown(container.dispose);

      final id = await _callCreateCantiereReportDraft(
        tester,
        container,
        cantiereId: 'cant-1',
        cantiereName: 'Cantiere Via Roma',
      );

      final draft = await repo.getDraft(id!);
      expect(draft!.cantiereId, 'cant-1');
    });

    testWidgets('a 4xx still surfaces — the server answered, so a denial is not papered over', (
      tester,
    ) async {
      final api = _FakeCantiereReportApiClient()
        ..throwsOnCreate = DioException(
          requestOptions: RequestOptions(path: '/api/reports/from-cantiere-worklogs'),
          response: Response(
            requestOptions: RequestOptions(path: '/api/reports/from-cantiere-worklogs'),
            statusCode: 403,
          ),
          type: DioExceptionType.badResponse,
        );
      final container = buildContainer(user: _testUser, cantiereReportApi: api);
      addTearDown(container.dispose);

      final (id, error) = await _callCantiereDraftCapturingError(
        tester,
        container,
        cantiereId: 'cant-1',
        cantiereName: 'Cantiere Via Roma',
      );

      expect(
        error,
        isA<DioException>().having((e) => e.response?.statusCode, 'statusCode', 403),
        reason:
            '"non sei assegnato a questo cantiere" must reach the technician: a local draft '
            'would only fail the same way later, with no explanation',
      );
      expect(id, isNull);
    });

    testWidgets('reuses the backend-issued report id for the local draft', (tester) async {
      final api = _FakeCantiereReportApiClient(reportIdToReturn: 'server-report-1');
      final container = buildContainer(user: _testUser, cantiereReportApi: api);
      addTearDown(container.dispose);

      final id = await _callCreateCantiereReportDraft(
        tester,
        container,
        cantiereId: 'cant-1',
        cantiereName: 'Cantiere Via Roma',
      );

      expect(api.calledWithCantiereId, 'cant-1');
      expect(id, 'server-report-1');

      final draft = await repo.getDraft('server-report-1');
      expect(draft, isNotNull, reason: 'the local draft must be keyed by the backend report id');
      expect(draft!.cantiereId, 'cant-1');
      expect(draft.title, 'Rapporto di intervento — Cantiere Via Roma');
      expect(draft.isLocalOnly, isTrue);
      expect(draft.stato, 'Bozza');
      expect(draft.ticketId, isNull, reason: 'a cantiere-originated draft has no ticket link');
      expect(
        draft.locationId,
        '',
        reason:
            'no locationId came back from the fake seed — falls back to blank, same as '
            'createLocalDraft',
      );
    });

    testWidgets('hydrates the real locationId the backend already resolved', (tester) async {
      final api = _FakeCantiereReportApiClient(
        reportIdToReturn: 'server-report-loc',
        locationIdToReturn: 'loc-resolved-1',
      );
      final container = buildContainer(user: _testUser, cantiereReportApi: api);
      addTearDown(container.dispose);

      final id = await _callCreateCantiereReportDraft(
        tester,
        container,
        cantiereId: 'cant-1',
        cantiereName: 'Cantiere Via Roma',
      );

      final draft = await repo.getDraft(id!);
      expect(
        draft!.locationId,
        'loc-resolved-1',
        reason:
            'must not overwrite the backend\'s resolved location with a blank one on submit '
            '(ReportSubmitService.SubmitAsync sets report.LocationId = request.LocationId '
            'unconditionally)',
      );
    });

    testWidgets('hydrates staff rows with the hours the backend already seeded', (tester) async {
      final api = _FakeCantiereReportApiClient(
        reportIdToReturn: 'server-report-2',
        staffToReturn: [
          ReportStaffSeedDto(
            userId: 'user-1',
            hoursWorked: 4.5,
            kmTraveled: 12,
            startTime: DateTime.utc(2026, 8, 16, 7),
            endTime: DateTime.utc(2026, 8, 16, 11, 30),
          ),
          const ReportStaffSeedDto(userId: 'user-2', hoursWorked: 3),
        ],
      );
      final container = buildContainer(user: _testUser, cantiereReportApi: api);
      addTearDown(container.dispose);

      final id = await _callCreateCantiereReportDraft(
        tester,
        container,
        cantiereId: 'cant-1',
        cantiereName: 'Cantiere Via Roma',
      );

      final staff = await repo.getStaff(id!);
      expect(staff, hasLength(2));
      final byUser = {for (final s in staff) s.userId: s};
      expect(byUser['user-1']!.hoursWorked, 4.5);
      expect(byUser['user-1']!.kmTraveled, 12);
      // Drift's DateTime column round-trips through local wall-clock time, not UTC — compare in
      // UTC (same convention as SubmitReportStaffDto.toJson's own .toUtc() calls) rather than
      // asserting the value came back with its original timezone tag intact.
      expect(byUser['user-1']!.startTime!.toUtc(), DateTime.utc(2026, 8, 16, 7));
      expect(byUser['user-2']!.hoursWorked, 3);
    });

    testWidgets(
      'leaves the staff list empty when the backend returns zero — the Ore tile seeds it on '
      'first open, same as a plain manual rapportino',
      (tester) async {
        final api = _FakeCantiereReportApiClient(reportIdToReturn: 'server-report-3');
        final container = buildContainer(user: _testUser, cantiereReportApi: api);
        addTearDown(container.dispose);

        final id = await _callCreateCantiereReportDraft(
          tester,
          container,
          cantiereId: 'cant-1',
          cantiereName: 'Cantiere Via Roma',
        );

        final staff = await repo.getStaff(id!);
        expect(staff, isEmpty);
      },
    );

    testWidgets('captures the server report version on the local draft (stale-submit guard)', (
      tester,
    ) async {
      final api = _FakeCantiereReportApiClient(
        reportIdToReturn: 'server-report-ver',
        versionToReturn: '7788',
      );
      final container = buildContainer(user: _testUser, cantiereReportApi: api);
      addTearDown(container.dispose);

      final id = await _callCreateCantiereReportDraft(
        tester,
        container,
        cantiereId: 'cant-1',
        cantiereName: 'Cantiere Via Roma',
      );

      final draft = await repo.getDraft(id!);
      expect(
        draft!.expectedVersion,
        '7788',
        reason:
            'the backend already created this Report, so the follow-up fetch is the only moment '
            'the phone can learn the version it must send back on submit; if it were fetched at '
            'submit time instead, the guard would compare a version against itself',
      );
    });

    testWidgets(
      'still creates the local draft with the zero-worklogs fallback when the seed fetch fails',
      (tester) async {
        final api = _FakeCantiereReportApiClient(reportIdToReturn: 'server-report-4')
          ..throwsOnFetchStaff = DioException(
            requestOptions: RequestOptions(path: '/api/reports/server-report-4'),
          );
        final container = buildContainer(user: _testUser, cantiereReportApi: api);
        addTearDown(container.dispose);

        final id = await _callCreateCantiereReportDraft(
          tester,
          container,
          cantiereId: 'cant-1',
          cantiereName: 'Cantiere Via Roma',
        );

        expect(
          id,
          'server-report-4',
          reason:
              'the backend Report already exists at this point — a failed hydration read must '
              'not orphan it with no local draft at all',
        );
        final staff = await repo.getStaff(id!);
        expect(staff, isEmpty, reason: 'no seed to hydrate from and no auto-seed at creation time');

        final draft = await repo.getDraft(id);
        expect(draft!.locationId, '', reason: 'no seed to hydrate from — falls back to blank');
        expect(
          draft.expectedVersion,
          isNull,
          reason:
              'the seed fetch that would have carried the version failed, so the phone never saw '
              'one — the submit must then carry none and let the server skip the check, rather '
              'than invent a version that would 409 on every send',
        );
      },
    );

    testWidgets('persists workAddress into metadataJson, same shape as createLocalDraft', (
      tester,
    ) async {
      final api = _FakeCantiereReportApiClient(reportIdToReturn: 'server-report-5');
      final container = buildContainer(user: _testUser, cantiereReportApi: api);
      addTearDown(container.dispose);

      final id = await _callCreateCantiereReportDraft(
        tester,
        container,
        cantiereId: 'cant-1',
        cantiereName: 'Cantiere Via Roma',
        workAddress: 'Via Roma 10, Milano, 20100',
      );

      final draft = await repo.getDraft(id!);
      expect(draft!.metadataJson, contains('Via Roma 10, Milano, 20100'));
    });

    testWidgets('refuses (returns null) with no signed-in author, without calling the backend', (
      tester,
    ) async {
      final api = _FakeCantiereReportApiClient();
      final container = buildContainer(user: null, cantiereReportApi: api);
      addTearDown(container.dispose);

      final id = await _callCreateCantiereReportDraft(
        tester,
        container,
        cantiereId: 'cant-1',
        cantiereName: 'Cantiere Via Roma',
      );

      expect(id, isNull);
      expect(api.calledWithCantiereId, isNull);
      expect(await db.select(db.draftReports).get(), isEmpty);
    });
  });
}
