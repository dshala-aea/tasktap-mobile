// dart format width=100
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/reports/draft_report_repository.dart';
import 'package:tasktap_mobile/data/reports/report_submit_api_client.dart';
import 'package:tasktap_mobile/data/reports/submit_report_request.dart';
import 'package:tasktap_mobile/data/sync/submission_queue.dart';
import 'package:tasktap_mobile/presentation/providers/report_editor_providers.dart';

// ══════════════════════════════════════════════════════════════════════════════
// Mocks & fallbacks
// ══════════════════════════════════════════════════════════════════════════════

class MockReportSubmitApiClient extends Mock implements ReportSubmitApiClient {}

class FakeSubmitReportRequest extends Fake implements SubmitReportRequest {}

class FakeReportAttachmentUploadResponse extends Fake implements ReportAttachmentUploadResponse {}

// ══════════════════════════════════════════════════════════════════════════════
// Helpers
// ══════════════════════════════════════════════════════════════════════════════

AppDatabase _makeInMemoryDb() => AppDatabase(NativeDatabase.memory());

Future<void> _insertDraft(
  AppDatabase db, {
  String id = 'report-1',
  String submissionState = 'draft',
  String? idempotencyKey,
  bool isPendingAllegato = false,
  String? customerSigId,
  String? technicianSigId,
  String? ticketId,
  bool richiedeSecondoIntervento = false,
  String? expectedVersion,
  String? cantiereId,
  String? confirmReceipt,
  // unique suffix for child rows when inserting multiple drafts in same test
  String? suffix,
}) async {
  final s = suffix ?? id;
  await db
      .into(db.draftReports)
      .insert(
        DraftReportsCompanion.insert(
          id: id,
          tenantId: 'tenant-1',
          createdAt: DateTime.utc(2026, 1, 1),
          title: 'Test rapportino',
          insertedUserId: 'user-1',
          locationId: 'loc-1',
          ticketId: Value(ticketId),
          isLocalOnly: const Value(true),
          submissionState: Value(submissionState),
          idempotencyKey: Value(idempotencyKey),
          customerSignatureAllegatoId: Value(customerSigId),
          technicianSignatureAllegatoId: Value(technicianSigId),
          richiedeSecondoIntervento: Value(richiedeSecondoIntervento),
          expectedVersion: Value(expectedVersion),
          cantiereId: Value(cantiereId),
          confirmReceipt: Value(confirmReceipt),
        ),
      );

  // Insert a staff row
  await db
      .into(db.reportStaffTable)
      .insert(
        ReportStaffTableCompanion.insert(
          id: 'staff-$s',
          tenantId: 'tenant-1',
          createdAt: DateTime.utc(2026, 1, 1),
          reportId: id,
          userId: 'user-1',
        ),
      );

  // Insert a materiale row
  await db
      .into(db.reportMateriali)
      .insert(
        ReportMaterialiCompanion.insert(
          id: 'mat-$s',
          tenantId: 'tenant-1',
          createdAt: DateTime.utc(2026, 1, 1),
          reportId: id,
          quantity: 1.0,
          freeTextName: const Value('Vite'),
        ),
      );

  if (isPendingAllegato) {
    await db
        .into(db.reportAllegati)
        .insert(
          ReportAllegatiCompanion.insert(
            id: 'allegato-local-$s',
            tenantId: 'tenant-1',
            createdAt: DateTime.utc(2026, 1, 1),
            fileName: 'photo.jpg',
            contentType: 'image/jpeg',
            sizeBytes: 1024,
            storagePath: '/local/photo.jpg',
            url: '/local/photo.jpg',
            entityType: 1,
            entityId: id,
            uploadedByUserId: 'user-1',
            isPendingUpload: const Value(true),
          ),
        );
  }
}

/// One technician's row, for the cases the draft helper's lone `user-1` row cannot express: a
/// colleague on the same rapportino, or a server-hydrated row that still carries a pause.
Future<void> _insertStaffRow(
  AppDatabase db, {
  required String id,
  required String userId,
  String reportId = 'report-1',
  int pauseMinutes = 0,
}) async {
  await db
      .into(db.reportStaffTable)
      .insert(
        ReportStaffTableCompanion.insert(
          id: id,
          tenantId: 'tenant-1',
          createdAt: DateTime.utc(2026, 1, 1),
          reportId: reportId,
          userId: userId,
          pauseMinutes: Value(pauseMinutes),
        ),
      );
}

/// One recorded timer interval, as the timer appends it locally: its own row id, the phone's id
/// for the tap, and the two UTC instants.
Future<void> _insertSegment(
  AppDatabase db, {
  required String id,
  String reportId = 'report-1',
  String userId = 'user-1',
  required DateTime startUtc,
  required DateTime endUtc,
  String? clientId,
}) async {
  await db
      .into(db.reportStaffSegments)
      .insert(
        ReportStaffSegmentsCompanion.insert(
          id: id,
          tenantId: 'tenant-1',
          createdAt: DateTime.utc(2026, 1, 1),
          reportId: reportId,
          userId: userId,
          startUtc: startUtc,
          endUtc: endUtc,
          clientId: Value(clientId),
        ),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// Tests
// ══════════════════════════════════════════════════════════════════════════════

void main() {
  setUpAll(() {
    registerFallbackValue(FakeSubmitReportRequest());
  });

  late AppDatabase db;
  late DraftReportRepository repo;
  late MockReportSubmitApiClient mockApiClient;
  late SubmissionQueue queue;

  setUp(() {
    db = _makeInMemoryDb();
    repo = DraftReportRepository(db);
    mockApiClient = MockReportSubmitApiClient();
    queue = SubmissionQueue(repo: repo, apiClient: mockApiClient);
  });

  tearDown(() => db.close());

  group('DraftSubmissionState', () {
    test('fromString maps all known values', () {
      expect(DraftSubmissionState.fromString('draft'), DraftSubmissionState.draft);
      expect(DraftSubmissionState.fromString('readyToSubmit'), DraftSubmissionState.readyToSubmit);
      expect(
        DraftSubmissionState.fromString('uploadingMedia'),
        DraftSubmissionState.uploadingMedia,
      );
      expect(DraftSubmissionState.fromString('submitting'), DraftSubmissionState.submitting);
      expect(DraftSubmissionState.fromString('submitted'), DraftSubmissionState.submitted);
      expect(DraftSubmissionState.fromString('failed'), DraftSubmissionState.failed);
    });

    test('fromString returns draft for null or unknown', () {
      expect(DraftSubmissionState.fromString(null), DraftSubmissionState.draft);
      expect(DraftSubmissionState.fromString('garbage'), DraftSubmissionState.draft);
    });

    test('toPersistedString is stable', () {
      expect(DraftSubmissionState.draft.toPersistedString(), 'draft');
      expect(DraftSubmissionState.readyToSubmit.toPersistedString(), 'readyToSubmit');
      expect(DraftSubmissionState.submitted.toPersistedString(), 'submitted');
      expect(DraftSubmissionState.failed.toPersistedString(), 'failed');
    });
  });

  group('SubmissionQueue.enqueue', () {
    test('transitions draft → readyToSubmit and generates idempotency key', () async {
      await _insertDraft(db);
      await queue.enqueue('report-1');

      final draft = await repo.getDraft('report-1');
      expect(draft, isNotNull);
      expect(draft!.submissionState, 'readyToSubmit');
      expect(draft.idempotencyKey, isNotNull);
      expect(draft.idempotencyKey!.isNotEmpty, isTrue);
    });

    test('enqueue is idempotent — second call does not change key', () async {
      await _insertDraft(db);
      await queue.enqueue('report-1');
      final first = await repo.getDraft('report-1');
      final firstKey = first!.idempotencyKey;

      // Calling enqueue again should not change the key
      await queue.enqueue('report-1');
      final second = await repo.getDraft('report-1');
      // Already readyToSubmit so enqueue is a no-op
      expect(second!.submissionState, 'readyToSubmit');
      // The key is stable (not regenerated on second enqueue call)
      // Note: the second enqueue is a no-op so the key persists from the first
      expect(second.idempotencyKey, firstKey);
    });

    test('enqueue does not change submitted drafts', () async {
      await _insertDraft(db, submissionState: 'submitted');
      await queue.enqueue('report-1');

      final draft = await repo.getDraft('report-1');
      expect(draft!.submissionState, 'submitted');
    });
  });

  group('idempotency key stability across retries', () {
    test('retry reuses the same idempotency key', () async {
      await _insertDraft(db, submissionState: 'failed', idempotencyKey: 'stable-key-abc');

      // Mock API to succeed on retry
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer(
        (_) async => const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
          replayed: false,
        ),
      );

      // Capture the idempotency key used in the submit call
      String? capturedKey;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        capturedKey = inv.namedArguments[#idempotencyKey] as String?;
        return const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
          replayed: false,
        );
      });

      await queue.retry('report-1');

      expect(capturedKey, 'stable-key-abc');
    });
  });

  group('SubmissionQueue._buildRequest — cantiere claims (P2-6)', () {
    test('carries the draft\'s cantiereId and the phone punches it claims as consumed', () async {
      await _insertDraft(
        db,
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-1',
        cantiereId: 'cant-1',
      );

      final asked = <String>[];
      final q = SubmissionQueue(
        repo: repo,
        apiClient: mockApiClient,
        claimedCantiereWorkLogClientIds: (cantiereId) async {
          asked.add(cantiereId);
          return ['punch-a', 'punch-b'];
        },
      );

      SubmitReportRequest? capturedRequest;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        capturedRequest = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
        );
      });

      await q.processAll();

      expect(asked, ['cant-1'], reason: 'the claim source is asked about this draft\'s cantiere');
      expect(capturedRequest!.cantiereId, 'cant-1');
      expect(capturedRequest!.consumedCantiereWorkLogClientIds, ['punch-a', 'punch-b']);
      // The wire name matters as much as the field: `cantiereId` is what the server binds.
      final json = capturedRequest!.toJson();
      expect(json['cantiereId'], 'cant-1');
      expect(json['consumedCantiereWorkLogClientIds'], ['punch-a', 'punch-b']);
    });

    test('a draft with no cantiere never asks the claim source', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-1');

      var asked = 0;
      final q = SubmissionQueue(
        repo: repo,
        apiClient: mockApiClient,
        claimedCantiereWorkLogClientIds: (_) async {
          asked++;
          return ['punch-a'];
        },
      );

      SubmitReportRequest? capturedRequest;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        capturedRequest = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
        );
      });

      await q.processAll();

      expect(asked, 0);
      expect(capturedRequest!.cantiereId, isNull);
      expect(capturedRequest!.consumedCantiereWorkLogClientIds, isEmpty);
      expect(
        capturedRequest!.toJson().containsKey('cantiereId'),
        isFalse,
        reason: 'null cantiere means "this client does not own the field", so it is not sent',
      );
    });

    test('a failing claim source never blocks the submit', () async {
      await _insertDraft(
        db,
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-1',
        cantiereId: 'cant-1',
      );

      final q = SubmissionQueue(
        repo: repo,
        apiClient: mockApiClient,
        claimedCantiereWorkLogClientIds: (_) async => throw StateError('local db closed'),
      );

      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer(
        (_) async => const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
        ),
      );

      await q.processAll();

      final draft = await repo.getDraft('report-1');
      expect(
        draft!.submissionState,
        'submitted',
        reason:
            'consumption bookkeeping is corrective, not a precondition: a local read failure '
            'must not strand a finished rapportino',
      );
    });
  });

  group('SubmissionQueue._buildRequest — confirmation receipt (ADR-0025)', () {
    Future<SubmitReportRequest> sentFor({String? receipt}) async {
      await _insertDraft(
        db,
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-1',
        confirmReceipt: receipt,
      );

      SubmitReportRequest? captured;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        captured = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
        );
      });

      await queue.processAll();
      return captured!;
    }

    test('a receipt stored on the draft rides the submit under its wire name', () async {
      final request = await sentFor(receipt: 'signed-receipt-token');

      expect(request.confirmReceipt, 'signed-receipt-token');
      expect(request.toJson()['confirmReceipt'], 'signed-receipt-token');
    });

    test('a draft with no receipt omits the field entirely', () async {
      final request = await sentFor();

      expect(request.confirmReceipt, isNull);
      expect(
        request.toJson().containsKey('confirmReceipt'),
        isFalse,
        reason: 'absent means the ordinary non-AI submit path, byte-identical to older builds',
      );
    });
  });

  group('SubmissionQueue.processAll — no pending allegati', () {
    test('draft with no pending allegati skips to submitting', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-1');

      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer(
        (_) async =>
            const SubmitReportResponse(id: 'report-1', title: 'Test', stato: '1', inviatoAt: null),
      );

      await queue.processAll();

      final draft = await repo.getDraft('report-1');
      expect(draft!.submissionState, 'submitted');
      expect(draft.isLocalOnly, isFalse);
      expect(draft.stato, 'Inviato');
    });

    test('submit maps draft → SubmitReportRequest with correct field names', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-1');

      SubmitReportRequest? capturedRequest;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        capturedRequest = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
        );
      });

      await queue.processAll();

      expect(capturedRequest, isNotNull);
      expect(capturedRequest!.id, 'report-1');
      expect(capturedRequest!.title, 'Test rapportino');
      expect(capturedRequest!.locationId, 'loc-1');
      expect(capturedRequest!.staff.length, 1);
      expect(capturedRequest!.staff.first.userId, 'user-1');
      expect(capturedRequest!.materiali.length, 1);
      expect(capturedRequest!.materiali.first.freeTextName, 'Vite');
      // Defaults to false — flagging a follow-up is an explicit technician decision.
      expect(capturedRequest!.richiedeSecondoIntervento, isFalse);
      // No stored interval means no `segments` key at all: an empty list would be read as
      // "nothing to send" too, but omitting it keeps the wire byte-identical to a pre-segments
      // client, which is what a report that was never timer-recorded is.
      expect(capturedRequest!.staff.first.segments, isEmpty);
      expect(
        ((capturedRequest!.toJson()['staff'] as List).first
            as Map<String, dynamic>)
            .containsKey('segments'),
        isFalse,
      );
    });

    test('submit carries every stored interval, oldest first, keyed by the phone id of its tap', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-1');
      // A second technician with their own interval: grouping the intervals by `userId` is the one
      // piece of logic this payload adds, and with a single row a bucket keyed by anything at all
      // would pass while billing one person's hours to another.
      await _insertStaffRow(db, id: 'staff-2', userId: 'user-2');
      // Inserted out of order on purpose: the payload's order is the repository's, not the
      // insertion order, so a list built straight from the table would fail here.
      await _insertSegment(
        db,
        id: 'seg-2',
        startUtc: DateTime.utc(2026, 1, 1, 14),
        endUtc: DateTime.utc(2026, 1, 1, 16),
        clientId: 'client-b',
      );
      await _insertSegment(
        db,
        id: 'seg-1',
        startUtc: DateTime.utc(2026, 1, 1, 8),
        endUtc: DateTime.utc(2026, 1, 1, 11, 30),
        clientId: 'client-a',
      );
      await _insertSegment(
        db,
        id: 'seg-3',
        userId: 'user-2',
        startUtc: DateTime.utc(2026, 1, 1, 9),
        endUtc: DateTime.utc(2026, 1, 1, 10),
        clientId: 'client-c',
      );

      SubmitReportRequest? capturedRequest;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        capturedRequest = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
        );
      });

      await queue.processAll();

      final byUser = {
        for (final s in capturedRequest!.staff) s.userId: s,
      };
      expect(byUser.keys, unorderedEquals(['user-1', 'user-2']));

      final segments = byUser['user-1']!.segments;
      expect(segments.length, 2);
      // Drift hands a `dateTime()` column back local-kinded, so compare instants, not kinds.
      expect(segments.map((s) => s.startTime.toUtc()).toList(), [
        DateTime.utc(2026, 1, 1, 8),
        DateTime.utc(2026, 1, 1, 14),
      ]);
      expect(segments.first.endTime.toUtc(), DateTime.utc(2026, 1, 1, 11, 30));
      // The id the phone claimed for each tap, verbatim: re-keying it here would make a retried
      // submit write the same hours a second time.
      expect(segments.map((s) => s.clientId).toList(), ['client-a', 'client-b']);
      // Exact lists, not `isNotEmpty`: a bucket that handed every interval to every row would
      // still be non-empty on both, and would bill one technician's hours to the other.
      expect(byUser['user-2']!.segments.map((s) => s.clientId).toList(), [
        'client-c',
      ]);

      final wireStaff = (capturedRequest!.toJson()['staff'] as List)
          .cast<Map<String, dynamic>>();
      final wire =
          wireStaff.firstWhere((r) => r['userId'] == 'user-1')['segments'] as List;
      expect(wire.length, 2);
      expect((wire.first as Map<String, dynamic>)['clientId'], 'client-a');
      expect(
        (wire.first as Map<String, dynamic>)['startTime'],
        '2026-01-01T08:00:00.000Z',
      );
      expect(
        (wireStaff.firstWhere((r) => r['userId'] == 'user-2')['segments'] as List)
            .single,
        {'startTime': '2026-01-01T09:00:00.000Z', 'endTime': '2026-01-01T10:00:00.000Z', 'clientId': 'client-c'},
      );
    });

    test('a timer-recorded row sends no pause for the intervals to contradict', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-1');
      // A server-hydrated row that already carried a pause and then got a timer run: the server
      // ignores the pause beside intervals and logs a warning, and the phone has no pause editor,
      // so sending one is this client's defect to avoid.
      await _insertStaffRow(
        db,
        id: 'staff-2',
        userId: 'user-2',
        pauseMinutes: 30,
      );
      await _insertSegment(
        db,
        id: 'seg-1',
        userId: 'user-2',
        startUtc: DateTime.utc(2026, 1, 1, 8),
        endUtc: DateTime.utc(2026, 1, 1, 10),
        clientId: 'client-a',
      );
      await _insertSegment(
        db,
        id: 'seg-2',
        userId: 'user-2',
        startUtc: DateTime.utc(2026, 1, 1, 14),
        endUtc: DateTime.utc(2026, 1, 1, 16),
        clientId: 'client-b',
      );

      SubmitReportRequest? capturedRequest;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        capturedRequest = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
        );
      });

      await queue.processAll();

      final recorded = capturedRequest!.staff.firstWhere(
        (s) => s.userId == 'user-2',
      );
      expect(recorded.segments.length, 2);
      expect(
        recorded.pauseMinutes,
        0,
        reason:
            'the intervals are authoritative; a pause beside them is a contradiction the server '
            'drops with a warning',
      );
    });

    test('a row with no intervals keeps the pause the server stored', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-1');
      await _insertStaffRow(
        db,
        id: 'staff-2',
        userId: 'user-2',
        pauseMinutes: 30,
      );

      SubmitReportRequest? capturedRequest;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        capturedRequest = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
        );
      });

      await queue.processAll();

      final row = capturedRequest!.staff.firstWhere((s) => s.userId == 'user-2');
      expect(row.segments, isEmpty);
      expect(
        row.pauseMinutes,
        30,
        reason:
            'nothing contradicts the pause, and zeroing it would silently discard a stored value',
      );
    });

    test('submit carries richiedeSecondoIntervento=true from draft onto the request', () async {
      await _insertDraft(
        db,
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-1',
        ticketId: 'ticket-1',
        richiedeSecondoIntervento: true,
      );

      SubmitReportRequest? capturedRequest;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        capturedRequest = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
        );
      });

      await queue.processAll();

      expect(capturedRequest, isNotNull);
      expect(capturedRequest!.ticketId, 'ticket-1');
      expect(capturedRequest!.richiedeSecondoIntervento, isTrue);
    });
  });

  group('SubmissionQueue.processAll — diagnosi/soluzione', () {
    Future<SubmitReportRequest?> submitWith({String? diagnosi, String? soluzione}) async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-1');
      await (db.update(db.draftReports)..where((r) => r.id.equals('report-1'))).write(
        DraftReportsCompanion(diagnosi: Value(diagnosi), soluzione: Value(soluzione)),
      );
      SubmitReportRequest? captured;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        captured = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(id: 'report-1', title: 'T', stato: '1', inviatoAt: null);
      });
      await queue.processAll();
      return captured;
    }

    test('sends the draft diagnosi/soluzione on the request body', () async {
      final req = await submitWith(diagnosi: 'Pompa bloccata', soluzione: 'Sostituita');
      expect(req!.toJson()['diagnosi'], 'Pompa bloccata');
      expect(req.toJson()['soluzione'], 'Sostituita');
    });

    test('omits them when null so the server keeps its value', () async {
      final req = await submitWith();
      expect(req!.toJson().containsKey('diagnosi'), isFalse);
      expect(req.toJson().containsKey('soluzione'), isFalse);
    });

    test('an empty string is sent (explicit clear)', () async {
      final req = await submitWith(diagnosi: '', soluzione: '');
      expect(req!.toJson()['diagnosi'], '');
      expect(req.toJson()['soluzione'], '');
    });

    test('carries material unitPrice so an imported price is not wiped on replace', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-1');
      await (db.update(db.reportMateriali)..where((m) => m.reportId.equals('report-1'))).write(
        const ReportMaterialiCompanion(unitPrice: Value(12.5)),
      );
      SubmitReportRequest? captured;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        captured = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(id: 'report-1', title: 'T', stato: '1', inviatoAt: null);
      });
      await queue.processAll();
      expect(captured!.materiali.single.unitPrice, 12.5);
    });
  });

  // ══════════════════════════════════════════════════════════════════════════
  // The stale-submit guard's wire half: the version captured when the phone last SAW the server's
  // copy must be carried back out on submit, unchanged. These drive the REAL _buildRequest (via
  // processAll), so a future refactor that dropped the field from the mapping — or that fetched a
  // fresh version at submit time, which would make the guard inert — fails here.
  // ══════════════════════════════════════════════════════════════════════════
  group('SubmissionQueue.processAll — expectedVersion round-trip', () {
    Future<SubmitReportRequest?> submit() async {
      SubmitReportRequest? captured;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        captured = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(id: 'report-1', title: 'T', stato: '1', inviatoAt: null);
      });
      await queue.processAll();
      return captured;
    }

    test('a draft carrying a server version sends it back on the submit body', () async {
      // The state importServerReport leaves the row in: local-only, with the version it saw.
      await _insertDraft(
        db,
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-ver',
        expectedVersion: '4321',
      );

      final req = await submit();

      expect(req!.expectedVersion, '4321');
      expect(req.toJson()['expectedVersion'], '4321');
    });

    test('a locally-created draft (never on the server) omits expectedVersion', () async {
      // createLocalDraft / createReworkDraft / applyConfirmedDraft mint a fresh client GUID and
      // never see a server version, so the column is null.
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-null');

      final req = await submit();

      expect(req!.expectedVersion, isNull);
      expect(
        req.toJson().containsKey('expectedVersion'),
        isFalse,
        reason: 'absent, not null — the server reads absent as "do not check", the pre-guard wire '
            'shape every old client build still sends',
      );
    });
  });

  group('SubmissionQueue.processAll — with pending allegati', () {
    test('uploads pending allegati before submitting', () async {
      await _insertDraft(
        db,
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-1',
        isPendingAllegato: true,
      );

      when(
        () => mockApiClient.uploadAttachment(
          reportId: any(named: 'reportId'),
          localPath: any(named: 'localPath'),
          fileName: any(named: 'fileName'),
          contentType: any(named: 'contentType'),
          kind: any(named: 'kind'),
          capturedLatitude: any(named: 'capturedLatitude'),
          capturedLongitude: any(named: 'capturedLongitude'),
          capturedAt: any(named: 'capturedAt'),
        ),
      ).thenAnswer(
        (_) async => const ReportAttachmentUploadResponse(allegatoId: 'server-allegato-1'),
      );

      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer(
        (_) async =>
            const SubmitReportResponse(id: 'report-1', title: 'Test', stato: '1', inviatoAt: null),
      );

      await queue.processAll();

      // Upload was called once — a plain photo allegato carries no GPS/timestamp, so those
      // fields reach uploadAttachment as null.
      verify(
        () => mockApiClient.uploadAttachment(
          reportId: 'report-1',
          localPath: '/local/photo.jpg',
          fileName: 'photo.jpg',
          contentType: 'image/jpeg',
          capturedLatitude: null,
          capturedLongitude: null,
          capturedAt: null,
        ),
      ).called(1);

      // Allegato is no longer pending
      final allegati = await repo.getAllegati('report-1');
      final uploaded = allegati.where((a) => !a.isPendingUpload).toList();
      expect(uploaded.length, 1);

      // Draft is submitted
      final draft = await repo.getDraft('report-1');
      expect(draft!.submissionState, 'submitted');
    });

    test(
      'passes capturedLatitude/capturedLongitude/capturedAt through to uploadAttachment '
      'for a plain (non-FK-linked) allegato that happens to carry GPS/timestamp',
      () async {
        // Note: this allegato is NOT linked via draft.customerSignatureAllegatoId, so despite
        // its signature-styled file name it is routed as a plain upload — same as any photo
        // carrying GPS/timestamp. A REAL signature is identified by that FK (see the
        // 'signature allegati route to firma-cliente/firma-tecnico' group below), never by
        // matching its file name.
        await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-gps');

        final capturedAt = DateTime.utc(2026, 9, 5, 12, 30);
        await db
            .into(db.reportAllegati)
            .insert(
              ReportAllegatiCompanion.insert(
                id: 'sig-gps-1',
                tenantId: 'tenant-1',
                createdAt: DateTime.utc(2026, 1, 1),
                fileName: 'firma_cliente.png',
                contentType: 'image/png',
                sizeBytes: 10,
                storagePath: '/local/sig-gps-1.png',
                url: '/local/sig-gps-1.png',
                entityType: 1,
                entityId: 'report-1',
                uploadedByUserId: 'user-1',
                isPendingUpload: const Value(true),
                capturedLatitude: const Value(45.4642),
                capturedLongitude: const Value(9.19),
                capturedAt: Value(capturedAt),
              ),
            );

        when(
          () => mockApiClient.uploadAttachment(
            reportId: any(named: 'reportId'),
            localPath: any(named: 'localPath'),
            fileName: any(named: 'fileName'),
            contentType: any(named: 'contentType'),
            kind: any(named: 'kind'),
            capturedLatitude: any(named: 'capturedLatitude'),
            capturedLongitude: any(named: 'capturedLongitude'),
            capturedAt: any(named: 'capturedAt'),
          ),
        ).thenAnswer(
          (_) async => const ReportAttachmentUploadResponse(allegatoId: 'server-sig-gps-1'),
        );

        when(
          () => mockApiClient.submitReport(
            request: any(named: 'request'),
            idempotencyKey: any(named: 'idempotencyKey'),
          ),
        ).thenAnswer(
          (_) async =>
              const SubmitReportResponse(id: 'report-1', title: 'Test', stato: '1', inviatoAt: null),
        );

        await queue.processAll();

        verify(
          () => mockApiClient.uploadAttachment(
            reportId: 'report-1',
            localPath: '/local/sig-gps-1.png',
            fileName: 'firma_cliente.png',
            contentType: 'image/png',
            capturedLatitude: 45.4642,
            capturedLongitude: 9.19,
            capturedAt: capturedAt,
          ),
        ).called(1);
      },
    );

    test('maps local allegato id → server allegato id in photoAllegatoIds', () async {
      await _insertDraft(
        db,
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-1',
        isPendingAllegato: true,
      );

      when(
        () => mockApiClient.uploadAttachment(
          reportId: any(named: 'reportId'),
          localPath: any(named: 'localPath'),
          fileName: any(named: 'fileName'),
          contentType: any(named: 'contentType'),
          kind: any(named: 'kind'),
          capturedLatitude: any(named: 'capturedLatitude'),
          capturedLongitude: any(named: 'capturedLongitude'),
          capturedAt: any(named: 'capturedAt'),
        ),
      ).thenAnswer(
        (_) async => const ReportAttachmentUploadResponse(allegatoId: 'server-allegato-99'),
      );

      SubmitReportRequest? capturedRequest;
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        capturedRequest = inv.namedArguments[#request] as SubmitReportRequest?;
        return const SubmitReportResponse(
          id: 'report-1',
          title: 'Test',
          stato: '1',
          inviatoAt: null,
        );
      });

      await queue.processAll();

      // photoAllegatoIds now contains the SERVER id, not the local one
      expect(capturedRequest!.photoAllegatoIds, contains('server-allegato-99'));
      expect(capturedRequest!.photoAllegatoIds, isNot(contains('allegato-local-report-1')));
    });
  });

  group('SubmissionQueue — signature allegati upload via attachments with a kind', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('submission_queue_test');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    String writeLocalFile(String name, List<int> bytes) {
      final file = File('${tempDir.path}/$name');
      file.writeAsBytesSync(bytes);
      return file.path;
    }

    Future<void> insertPendingAllegato(String id, String fileName, String path) => db
        .into(db.reportAllegati)
        .insert(
          ReportAllegatiCompanion.insert(
            id: id,
            tenantId: 'tenant-1',
            createdAt: DateTime.utc(2026, 1, 1),
            fileName: fileName,
            contentType: 'image/png',
            sizeBytes: 4,
            storagePath: path,
            url: path,
            entityType: 1,
            entityId: 'report-1',
            uploadedByUserId: 'user-1',
            isPendingUpload: const Value(true),
            capturedLatitude: const Value(45.4642),
            capturedLongitude: const Value(9.19),
            capturedAt: Value(DateTime.utc(2026, 9, 18, 10, 30)),
          ),
        );

    void stubUpload(String serverId) {
      when(
        () => mockApiClient.uploadAttachment(
          reportId: any(named: 'reportId'),
          localPath: any(named: 'localPath'),
          fileName: any(named: 'fileName'),
          contentType: any(named: 'contentType'),
          kind: any(named: 'kind'),
          capturedLatitude: any(named: 'capturedLatitude'),
          capturedLongitude: any(named: 'capturedLongitude'),
          capturedAt: any(named: 'capturedAt'),
        ),
      ).thenAnswer((inv) async => ReportAttachmentUploadResponse(allegatoId: serverId));
    }

    void stubSubmit(void Function(SubmitReportRequest) onRequest) {
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        onRequest(inv.namedArguments[#request] as SubmitReportRequest);
        return const SubmitReportResponse(id: 'report-1', title: 'Test', stato: '1', inviatoAt: null);
      });
    }

    test('the customer signature (identified via the draft FK) uploads with kind '
        'signature-customer and its server id is referenced in submit', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-sig-cust');
      final path = writeLocalFile('firma_cliente.png', [0x89, 0x50, 0x4E, 0x47]);
      await insertPendingAllegato('sig-cust-local', 'firma_cliente.png', path);
      await repo.updateSignatureAllegatoId(
        reportId: 'report-1',
        isCustomer: true,
        serverAllegatoId: 'sig-cust-local',
      );
      stubUpload('server-sig-c');
      SubmitReportRequest? sent;
      stubSubmit((r) => sent = r);

      await queue.processAll();

      verify(
        () => mockApiClient.uploadAttachment(
          reportId: 'report-1',
          localPath: path,
          fileName: 'firma_cliente.png',
          contentType: 'image/png',
          kind: 'signature-customer',
          capturedLatitude: 45.4642,
          capturedLongitude: 9.19,
          capturedAt: DateTime.utc(2026, 9, 18, 10, 30),
        ),
      ).called(1);
      expect(sent!.customerSignatureAllegatoId, 'server-sig-c');
      expect(sent!.photoAllegatoIds, isEmpty);
      final draft = await repo.getDraft('report-1');
      expect(draft!.customerSignatureAllegatoId, 'server-sig-c');
      expect(draft.submissionState, 'submitted');
    });

    test('the technician signature uploads with kind signature-technician', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-sig-tech');
      final path = writeLocalFile('firma_tecnico.png', [0x89, 0x50, 0x4E, 0x47, 0x01]);
      await insertPendingAllegato('sig-tech-local', 'firma_tecnico.png', path);
      await repo.updateSignatureAllegatoId(
        reportId: 'report-1',
        isCustomer: false,
        serverAllegatoId: 'sig-tech-local',
      );
      stubUpload('server-sig-t');
      SubmitReportRequest? sent;
      stubSubmit((r) => sent = r);

      await queue.processAll();

      verify(
        () => mockApiClient.uploadAttachment(
          reportId: 'report-1',
          localPath: path,
          fileName: 'firma_tecnico.png',
          contentType: 'image/png',
          kind: 'signature-technician',
          capturedLatitude: 45.4642,
          capturedLongitude: 9.19,
          capturedAt: DateTime.utc(2026, 9, 18, 10, 30),
        ),
      ).called(1);
      expect(sent!.technicianSignatureAllegatoId, 'server-sig-t');
      final draft = await repo.getDraft('report-1');
      expect(draft!.technicianSignatureAllegatoId, 'server-sig-t');
    });

    test('a plain photo allegato uploads without a kind', () async {
      await _insertDraft(
        db,
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-photo',
        isPendingAllegato: true,
      );
      stubUpload('server-photo');
      SubmitReportRequest? sent;
      stubSubmit((r) => sent = r);

      await queue.processAll();

      verify(
        () => mockApiClient.uploadAttachment(
          reportId: 'report-1',
          localPath: '/local/photo.jpg',
          fileName: 'photo.jpg',
          contentType: 'image/jpeg',
          kind: null,
          capturedLatitude: null,
          capturedLongitude: null,
          capturedAt: null,
        ),
      ).called(1);
      expect(sent!.photoAllegatoIds, ['server-photo']);
    });
  });

  group('SubmissionQueue — failure path', () {
    test('failure sets state to failed and preserves draft', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'key-fail');

      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenThrow(Exception('Network error'));

      await queue.processAll();

      final draft = await repo.getDraft('report-1');
      expect(draft, isNotNull); // draft is NOT deleted
      expect(draft!.submissionState, 'failed');
      // This column is rendered verbatim under "Invio fallito" in the Riepilogo step, so it must
      // hold a sentence rather than the exception. It used to store `e.toString()`.
      expect(draft.submissionError, isNot(contains('Network error')));
      expect(draft.submissionError, isNot(contains('Exception')));
      expect(draft.submissionError, contains('Niente è andato perso'));
    });

    test('failed draft can be retried', () async {
      await _insertDraft(db, submissionState: 'failed', idempotencyKey: 'stable-retry-key');

      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer(
        (_) async =>
            const SubmitReportResponse(id: 'report-1', title: 'Test', stato: '1', inviatoAt: null),
      );

      await queue.retry('report-1');

      final draft = await repo.getDraft('report-1');
      expect(draft!.submissionState, 'submitted');
    });

    test('attachment upload failure sets failed state', () async {
      await _insertDraft(
        db,
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-attach-fail',
        isPendingAllegato: true,
      );

      when(
        () => mockApiClient.uploadAttachment(
          reportId: any(named: 'reportId'),
          localPath: any(named: 'localPath'),
          fileName: any(named: 'fileName'),
          contentType: any(named: 'contentType'),
          kind: any(named: 'kind'),
          capturedLatitude: any(named: 'capturedLatitude'),
          capturedLongitude: any(named: 'capturedLongitude'),
          capturedAt: any(named: 'capturedAt'),
        ),
      ).thenThrow(Exception('Storage error'));

      await queue.processAll();

      final draft = await repo.getDraft('report-1');
      expect(draft!.submissionState, 'failed');
      expect(draft.submissionError, isNot(contains('Storage error')));
      expect(draft.submissionError, isNot(contains('Exception')));
      // submit was NOT called
      verifyNever(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      );
    });
  });

  group('SubmissionQueue — multiple drafts', () {
    test('processAll processes each ready draft independently', () async {
      // Insert two separate ready drafts
      await _insertDraft(
        db,
        id: 'report-A',
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-A',
      );
      await _insertDraft(
        db,
        id: 'report-B',
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-B',
      );

      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        final req = inv.namedArguments[#request] as SubmitReportRequest;
        return SubmitReportResponse(id: req.id, title: req.title, stato: '1', inviatoAt: null);
      });

      await queue.processAll();

      final a = await repo.getDraft('report-A');
      final b = await repo.getDraft('report-B');
      expect(a!.submissionState, 'submitted');
      expect(b!.submissionState, 'submitted');
    });

    test('failure on one draft does not prevent other from submitting', () async {
      await _insertDraft(
        db,
        id: 'report-good',
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-good',
      );
      await _insertDraft(
        db,
        id: 'report-bad',
        submissionState: 'readyToSubmit',
        idempotencyKey: 'key-bad',
      );

      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        final req = inv.namedArguments[#request] as SubmitReportRequest;
        if (req.id == 'report-bad') {
          throw Exception('Bad draft fails');
        }
        return SubmitReportResponse(id: req.id, title: req.title, stato: '1', inviatoAt: null);
      });

      await queue.processAll();

      final good = await repo.getDraft('report-good');
      final bad = await repo.getDraft('report-bad');
      // good submitted, bad failed but NOT deleted
      expect(good!.submissionState, 'submitted');
      expect(bad, isNotNull);
      expect(bad!.submissionState, 'failed');
    });
  });

  group('SubmitReportRequest JSON serialization', () {
    test('toJson includes all required fields', () {
      const req = SubmitReportRequest(
        id: 'guid-1',
        locationId: 'loc-1',
        title: 'Test',
        materialiNotRequired: false,
        staff: [SubmitReportStaffDto(userId: 'user-1', kmTraveled: 10.5)],
        materiali: [SubmitReportMaterialeDto(quantity: 2.0, freeTextName: 'Bullone')],
        controlli: [SubmitReportControlloDto(ticketControlId: 'ctrl-1', boolValue: true)],
      );

      final json = req.toJson();
      expect(json['id'], 'guid-1');
      expect(json['locationId'], 'loc-1');
      expect(json['title'], 'Test');
      expect(json['materialiNotRequired'], false);
      expect((json['staff'] as List).length, 1);
      expect((json['materiali'] as List).length, 1);
      expect((json['controlli'] as List).length, 1);
      expect((json['photoAllegatoIds'] as List).isEmpty, isTrue);
    });

    test('richiedeSecondoIntervento defaults to false and serializes under the wire name', () {
      const req = SubmitReportRequest(id: 'guid-1', locationId: 'loc-1', title: 'T');
      expect(req.richiedeSecondoIntervento, isFalse);
      expect(req.toJson()['richiedeSecondoIntervento'], false);
    });

    test('richiedeSecondoIntervento=true serializes as true', () {
      const req = SubmitReportRequest(
        id: 'guid-1',
        locationId: 'loc-1',
        title: 'T',
        richiedeSecondoIntervento: true,
      );
      expect(req.toJson()['richiedeSecondoIntervento'], true);
    });

    test('toJson omits null optional fields', () {
      const req = SubmitReportRequest(id: 'guid-1', locationId: 'loc-1', title: 'T');
      final json = req.toJson();
      expect(json.containsKey('scheduleId'), isFalse);
      expect(json.containsKey('ticketId'), isFalse);
      expect(json.containsKey('startedAt'), isFalse);
      expect(json.containsKey('customerSignatureAllegatoId'), isFalse);
    });

    test('staff toJson includes all fields', () {
      const staff = SubmitReportStaffDto(
        userId: 'u-1',
        hoursWorked: 8.0,
        kmTraveled: 120.0,
        vehicle: 'Furgone',
        pauseMinutes: 30,
      );
      final json = staff.toJson();
      expect(json['userId'], 'u-1');
      expect(json['hoursWorked'], 8.0);
      expect(json['kmTraveled'], 120.0);
      expect(json['vehicle'], 'Furgone');
      expect(json['pauseMinutes'], 30);
    });

    test('segment toJson sends the instants as UTC ISO and omits an absent clientId', () {
      final local = SubmitReportSegmentDto(
        startTime: DateTime.utc(2026, 1, 1, 8).toLocal(),
        endTime: DateTime.utc(2026, 1, 1, 10).toLocal(),
      );
      final json = local.toJson();
      expect(json['startTime'], '2026-01-01T08:00:00.000Z');
      expect(json['endTime'], '2026-01-01T10:00:00.000Z');
      // A server-only interval has no phone id; sending `clientId: null` is legal on the wire but
      // the key is meaningless, so it stays off.
      expect(json.containsKey('clientId'), isFalse);
      expect(
        SubmitReportSegmentDto(
          startTime: DateTime.utc(2026, 1, 1, 8),
          endTime: DateTime.utc(2026, 1, 1, 10),
          clientId: 'client-a',
        ).toJson()['clientId'],
        'client-a',
      );
    });

    test('materiale toJson mirrors backend SubmitReportMaterialeDto fields', () {
      const m = SubmitReportMaterialeDto(
        materialeId: 'mat-guid-1',
        quantity: 3.5,
        unitOfMeasure: 'pz',
        unitPrice: 2.50,
        magazzinoId: 'mag-1',
      );
      final json = m.toJson();
      expect(json['materialeId'], 'mat-guid-1');
      expect(json['quantity'], 3.5);
      expect(json['unitOfMeasure'], 'pz');
      expect(json['unitPrice'], 2.50);
      expect(json['magazzinoId'], 'mag-1');
    });

    test('controllo toJson mirrors backend SubmitReportControlloDto fields', () {
      const c = SubmitReportControlloDto(
        ticketControlId: 'ctrl-1',
        stringValue: 'OK',
        boolValue: true,
      );
      final json = c.toJson();
      // 'ticketControlId' — the id of the *ticket's* control, not the template's. This test
      // asserted 'controlId' and passed for months while every real submission was rejected: it
      // mirrored the Dart class back to itself rather than the backend DTO its name claims.
      expect(json['ticketControlId'], 'ctrl-1');
      expect(json['stringValue'], 'OK');
      expect(json['boolValue'], true);
    });
  });

  group('DraftReportRepository — submission state methods', () {
    test('updateSubmissionState persists state and key', () async {
      await _insertDraft(db);
      await repo.updateSubmissionState(
        reportId: 'report-1',
        state: DraftSubmissionState.readyToSubmit,
        idempotencyKey: 'my-key',
      );

      final draft = await repo.getDraft('report-1');
      expect(draft!.submissionState, 'readyToSubmit');
      expect(draft.idempotencyKey, 'my-key');
    });

    test('updateSubmissionState with error persists error message', () async {
      await _insertDraft(db);
      await repo.updateSubmissionState(
        reportId: 'report-1',
        state: DraftSubmissionState.failed,
        error: 'Connection refused',
      );

      final draft = await repo.getDraft('report-1');
      expect(draft!.submissionState, 'failed');
      expect(draft.submissionError, 'Connection refused');
    });

    test('getDraftsReadyToSubmit returns only readyToSubmit drafts', () async {
      await _insertDraft(db, id: 'r1', submissionState: 'readyToSubmit');
      await _insertDraft(db, id: 'r2', submissionState: 'draft');
      await _insertDraft(db, id: 'r3', submissionState: 'submitted');

      final ready = await repo.getDraftsReadyToSubmit();
      expect(ready.length, 1);
      expect(ready.first.id, 'r1');
    });

    test('getPendingAllegati returns only isPendingUpload=true allegati', () async {
      await _insertDraft(db, isPendingAllegato: true);
      // Also insert a non-pending allegato
      await db
          .into(db.reportAllegati)
          .insert(
            ReportAllegatiCompanion.insert(
              id: 'allegato-uploaded',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              fileName: 'old.jpg',
              contentType: 'image/jpeg',
              sizeBytes: 512,
              storagePath: '/server/old.jpg',
              url: 'https://server/old.jpg',
              entityType: 1,
              entityId: 'report-1',
              uploadedByUserId: 'user-1',
              isPendingUpload: const Value(false),
            ),
          );

      final pending = await repo.getPendingAllegati('report-1');
      expect(pending.length, 1);
      expect(pending.first.id, 'allegato-local-report-1');
    });

    test('markAllegatoUploaded clears isPendingUpload when same id', () async {
      await _insertDraft(db, isPendingAllegato: true);
      await repo.markAllegatoUploaded(
        localId: 'allegato-local-report-1',
        serverAllegatoId: 'allegato-local-1', // same id
      );

      final allegati = await repo.getAllegati('report-1');
      expect(allegati.first.isPendingUpload, isFalse);
    });

    test('markAllegatoUploaded replaces local id with server id when different', () async {
      await _insertDraft(db, isPendingAllegato: true);
      await repo.markAllegatoUploaded(
        localId: 'allegato-local-report-1',
        serverAllegatoId: 'server-999',
      );

      final allegati = await repo.getAllegati('report-1');
      expect(allegati.length, 1);
      expect(allegati.first.id, 'server-999');
      expect(allegati.first.isPendingUpload, isFalse);
    });

    test('markSubmitted sets stato=Inviato and isLocalOnly=false', () async {
      await _insertDraft(db);
      await repo.markSubmitted('report-1');

      final draft = await repo.getDraft('report-1');
      expect(draft!.stato, 'Inviato');
      expect(draft.isLocalOnly, isFalse);
    });
  });

  // ══════════════════════════════════════════════════════════════════════════
  // Regression: rapportino autosave data-loss bug.
  //
  // ReportEditorNotifier's autosave used to write the GPS/free-text metadata blob into the same
  // `details` column the technician's typed description lives in, so every autosave silently
  // discarded whatever the technician had typed — and that blob is exactly what SubmissionQueue
  // sends to the backend/customer PDF as the report's description. This drives a real
  // ReportEditorNotifier through a realistic typing + autosave sequence, then submits through the
  // real SubmissionQueue, and asserts the *typed text* — not the metadata blob — reaches the
  // backend payload.
  // ══════════════════════════════════════════════════════════════════════════════
  group('rapportino autosave data-loss regression', () {
    test(
      'typed description reaches the submit payload verbatim, GPS/free-text metadata does not '
      'clobber it',
      () async {
        final editorRepo = DraftReportRepository(db);
        final notifier = ReportEditorNotifier(
          initialState: const ReportEditorState(
            reportId: 'report-1',
            tenantId: 'tenant-1',
            insertedUserId: 'user-1',
          ),
          repo: editorRepo,
        );

        // A realistic sequence: title, then the description typed keystroke-by-keystroke (each
        // keystroke triggers autosave in the real UI — see step_dettagli.dart's onChanged), then
        // free-text customer + GPS captured afterwards (also autosaving), exactly the ordering
        // that used to let the metadata blob win the last write to `details`.
        await notifier.setTitle('Manutenzione caldaia');
        const typed = 'Sostituita guarnizione, verificata pressione impianto';
        for (var i = 1; i <= typed.length; i++) {
          await notifier.setDetails(typed.substring(0, i));
        }
        await notifier.setCustomerFreeText('ACME Srl (non in lista)');
        await notifier.setWorkAddress('Via Roma 10, Milano');
        notifier.setGps(45.4642, 9.19);
        // setGps's autosave is fire-and-forget; give it a tick to land before reading back.
        await Future<void>.delayed(Duration.zero);

        // Locally persisted: both survive, in separate columns.
        final draft = await editorRepo.getDraft('report-1');
        expect(draft, isNotNull);
        expect(draft!.details, typed);
        expect(draft.metadataJson, contains('ACME Srl'));
        expect(draft.metadataJson, contains('Via Roma 10'));
        expect(draft.metadataJson, contains('45.4642'));
        // The metadata blob must never appear in `details` again.
        expect(draft.details, isNot(contains('customerFreeText')));
        expect(draft.details, isNot(contains('gpsLatitude')));

        // Fill in what enqueue()/processAll() require to actually submit.
        await db
            .into(db.reportStaffTable)
            .insert(
              ReportStaffTableCompanion.insert(
                id: 'staff-1',
                tenantId: 'tenant-1',
                createdAt: DateTime.utc(2026, 1, 1),
                reportId: 'report-1',
                userId: 'user-1',
              ),
            );
        await db
            .into(db.reportMateriali)
            .insert(
              ReportMaterialiCompanion.insert(
                id: 'mat-1',
                tenantId: 'tenant-1',
                createdAt: DateTime.utc(2026, 1, 1),
                reportId: 'report-1',
                quantity: 1.0,
                freeTextName: const Value('Guarnizione'),
              ),
            );
        await repo.updateSignatureAllegatoId(
          reportId: 'report-1',
          isCustomer: true,
          serverAllegatoId: 'sig-cust',
        );
        await repo.updateSignatureAllegatoId(
          reportId: 'report-1',
          isCustomer: false,
          serverAllegatoId: 'sig-tech',
        );

        SubmitReportRequest? capturedRequest;
        when(
          () => mockApiClient.submitReport(
            request: any(named: 'request'),
            idempotencyKey: any(named: 'idempotencyKey'),
          ),
        ).thenAnswer((inv) async {
          capturedRequest = inv.namedArguments[#request] as SubmitReportRequest?;
          return const SubmitReportResponse(
            id: 'report-1',
            title: 'Manutenzione caldaia',
            stato: '1',
            inviatoAt: null,
          );
        });

        await queue.enqueue('report-1');
        await queue.processAll();

        expect(capturedRequest, isNotNull);
        expect(capturedRequest!.details, typed);
        expect(capturedRequest!.details, isNot(contains('customerFreeText')));
        expect(capturedRequest!.details, isNot(contains('gpsLatitude')));
      },
    );
  });

  // ── Resilience: offline gating, startup recovery, transient auto-retry ────────────────────
  group('SubmissionQueue — resilience', () {
    var online = true;
    var recheck = false; // what a real connectivity re-check would answer
    late SubmissionQueue gated;
    final reqOpts = RequestOptions(path: '/api/reports/submit');

    DioException http(int status, {Object? body}) => DioException(
      requestOptions: reqOpts,
      type: DioExceptionType.badResponse,
      response: Response(requestOptions: reqOpts, statusCode: status, data: body),
    );

    void stubSubmitThrows(Object error) {
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenThrow(error);
    }

    void stubSubmitOk() {
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer(
        (_) async =>
            const SubmitReportResponse(id: 'report-1', title: 'T', stato: '1', inviatoAt: null),
      );
    }

    int submitCalls() => verify(
      () => mockApiClient.submitReport(
        request: any(named: 'request'),
        idempotencyKey: any(named: 'idempotencyKey'),
      ),
    ).callCount;

    setUp(() {
      online = true;
      recheck = false;
      gated = SubmissionQueue(
        repo: repo,
        apiClient: mockApiClient,
        isOnline: () => online,
        recheckOnline: () async => recheck,
        maxAutoRetries: 5,
      );
    });

    test('offline: enqueue + processAll leaves the row readyToSubmit and sends nothing', () async {
      online = false;
      await _insertDraft(db);
      await gated.enqueue('report-1');
      await gated.processAll();

      final draft = await repo.getDraft('report-1');
      expect(draft!.submissionState, 'readyToSubmit');
      expect(draft.submissionError, isNull);
      verifyNever(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      );

      // Reconnect: the same row goes out.
      stubSubmitOk();
      online = true;
      await gated.processAll();
      expect((await repo.getDraft('report-1'))!.submissionState, 'submitted');
    });

    test('a forced (manual) send attempts the network even when the provider says offline',
        () async {
      online = false;
      await _insertDraft(db);
      stubSubmitOk();
      await gated.enqueue('report-1');
      await gated.processAll(force: true);
      expect((await repo.getDraft('report-1'))!.submissionState, 'submitted');
    });

    // Reversed deliberately by the offline-submit slice: a forced attempt the network never
    // carried is not a failed send, so the row goes back to the queue with its whole retry budget
    // and the calm "In attesa di connessione" state. The full matrix (captive portal, six manual
    // taps, the attachment-upload path) lives in `submission_queue_offline_test.dart`.
    test('a forced send that really has no network leaves the row waiting, not failed', () async {
      online = false;
      await _insertDraft(db);
      stubSubmitThrows(
        DioException(requestOptions: reqOpts, type: DioExceptionType.connectionError),
      );
      await gated.enqueue('report-1');
      await gated.processAll(force: true);
      final d = (await repo.getDraft('report-1'))!;
      expect(d.submissionState, 'readyToSubmit');
      expect(d.submissionError, isNull);
      expect(d.submissionAttempts, 0);
      expect(submitCalls(), 1, reason: 'force means it really tried the network');
    });

    test('manual retry() is forced too', () async {
      online = false;
      await _insertDraft(db, submissionState: 'failed', idempotencyKey: 'k');
      stubSubmitOk();
      await gated.retry('report-1');
      expect((await repo.getDraft('report-1'))!.submissionState, 'submitted');
    });

    test('an automatic flush with a stale offline provider re-checks connectivity and sends',
        () async {
      online = false;
      recheck = true;
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'k');
      stubSubmitOk();
      await gated.processAll();
      expect((await repo.getDraft('report-1'))!.submissionState, 'submitted');
    });

    test('an automatic flush stays put when the re-check confirms offline', () async {
      online = false;
      recheck = false;
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'k');
      await gated.processAll();
      expect((await repo.getDraft('report-1'))!.submissionState, 'readyToSubmit');
    });

    test('a re-check that throws is treated as offline', () async {
      online = false;
      final q = SubmissionQueue(
        repo: repo,
        apiClient: mockApiClient,
        isOnline: () => false,
        recheckOnline: () async => throw StateError('no plugin'),
      );
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'k');
      await q.processAll();
      expect((await repo.getDraft('report-1'))!.submissionState, 'readyToSubmit');
    });

    test('HTTP 401 is transient (a failed silent refresh must not strand the row)', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'k');
      stubSubmitThrows(http(401));
      await gated.processAll();
      final d = (await repo.getDraft('report-1'))!;
      expect(d.submissionState, 'failed');
      expect(d.submissionErrorTransient, isTrue);
      expect(d.submissionAttempts, 1);
    });

    for (final status in [403, 409, 422]) {
      test('HTTP $status is permanent', () async {
        await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'k');
        stubSubmitThrows(http(status));
        await gated.processAll();
        await gated.processAll();
        final d = (await repo.getDraft('report-1'))!;
        expect(d.submissionState, 'failed');
        expect(d.submissionErrorTransient, isFalse);
        expect(submitCalls(), 1);
      });
    }

    // The regression test for the defect this branch exists to fix: the office edits a rapportino
    // after the phone took its copy, so the phone's expectedVersion is stale. The submit must be a
    // terminal 409 that keeps the draft and its local edits, spends no retry budget, is never
    // auto-retried, and says what actually happened — the rapportino was changed in the office —
    // rather than the generic send failure (or the backend's own English "Please retry" detail).
    test('stale submit (409) is terminal, keeps the draft, and names the office conflict', () async {
      await _insertDraft(
        db,
        submissionState: 'readyToSubmit',
        idempotencyKey: 'k',
        expectedVersion: '99',
      );
      stubSubmitThrows(
        http(
          409,
          body: {
            'status': 409,
            'code': 'concurrency_conflict',
            'detail': 'The resource was modified by another process. Please retry.',
          },
        ),
      );

      await gated.processAll();
      await gated.processAll(); // an automatic reconnect/resume flush must not resend

      final d = (await repo.getDraft('report-1'))!;
      expect(d.submissionState, 'failed');
      expect(d.submissionErrorTransient, isFalse);
      expect(d.submissionAttempts, 0, reason: 'a permanent failure spends no retry budget');
      expect(submitCalls(), 1, reason: '409 is permanent — never auto-retried unattended');
      // The draft and its work survive: this is a dead end the technician is told about, not a
      // deletion. See the group comment above kStaleSubmitConflictMessage on why there is no
      // re-import/merge here.
      expect(d.expectedVersion, '99', reason: 'the row keeps the version it was built with');
      expect(await repo.getStaff('report-1'), isNotEmpty, reason: 'children are not deleted');
      expect(
        d.submissionError,
        contains('modificato in ufficio'),
        reason: 'the message names the office edit, not a generic send failure',
      );
      expect(
        d.submissionError,
        isNot(contains('Please retry')),
        reason: "the backend's English detail must not reach the technician's screen",
      );
      expect(
        d.submissionError,
        isNot(contains('Il server ha rifiutato la richiesta')),
        reason: 'not the generic 4xx sentence either',
      );
    });

    test('a poison draft does not stop a good one in the same processAll', () async {
      await _insertDraft(db, id: 'a-poison', submissionState: 'readyToSubmit', idempotencyKey: 'k1');
      await _insertDraft(db, id: 'b-good', submissionState: 'readyToSubmit', idempotencyKey: 'k2');
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((inv) async {
        final r = inv.namedArguments[#request] as SubmitReportRequest;
        if (r.id == 'a-poison') throw http(422);
        return SubmitReportResponse(id: r.id, title: 'T', stato: '1', inviatoAt: null);
      });
      await gated.processAll();
      expect((await repo.getDraft('a-poison'))!.submissionState, 'failed');
      expect((await repo.getDraft('b-good'))!.submissionState, 'submitted');
    });

    test('recoverInterrupted is a no-op while a send is in flight', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'k');
      final gate = Completer<SubmitReportResponse>();
      when(
        () => mockApiClient.submitReport(
          request: any(named: 'request'),
          idempotencyKey: any(named: 'idempotencyKey'),
        ),
      ).thenAnswer((_) => gate.future);

      final running = gated.processAll();
      // Let processAll reach the awaiting submit call.
      while ((await repo.getDraft('report-1'))!.submissionState != 'submitting') {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await gated.recoverInterrupted();
      expect((await repo.getDraft('report-1'))!.submissionState, 'submitting');

      gate.complete(
        const SubmitReportResponse(id: 'report-1', title: 'T', stato: '1', inviatoAt: null),
      );
      await running;
      expect((await repo.getDraft('report-1'))!.submissionState, 'submitted');
    });

    test('recoverInterrupted resets uploadingMedia/submitting rows to readyToSubmit', () async {
      await _insertDraft(db, id: 'r-up', submissionState: 'uploadingMedia', idempotencyKey: 'k1');
      await _insertDraft(db, id: 'r-sub', submissionState: 'submitting', idempotencyKey: 'k2');
      await _insertDraft(db, id: 'r-done', submissionState: 'submitted', idempotencyKey: 'k3');
      await _insertDraft(db, id: 'r-fail', submissionState: 'failed', idempotencyKey: 'k4');

      await gated.recoverInterrupted();

      expect((await repo.getDraft('r-up'))!.submissionState, 'readyToSubmit');
      expect((await repo.getDraft('r-sub'))!.submissionState, 'readyToSubmit');
      expect((await repo.getDraft('r-sub'))!.idempotencyKey, 'k2'); // key preserved
      expect((await repo.getDraft('r-done'))!.submissionState, 'submitted');
      expect((await repo.getDraft('r-fail'))!.submissionState, 'failed');
    });

    test('recovered rows are then submitted by the startup flush', () async {
      await _insertDraft(db, submissionState: 'submitting', idempotencyKey: 'k2');
      stubSubmitOk();
      await gated.recoverInterrupted();
      await gated.processAll();
      expect((await repo.getDraft('report-1'))!.submissionState, 'submitted');
    });

    for (final status in [500, 503, 408, 429]) {
      test('HTTP $status is transient: failed, then retried automatically', () async {
        await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'k');
        stubSubmitThrows(http(status));
        await gated.processAll();

        var draft = (await repo.getDraft('report-1'))!;
        expect(draft.submissionState, 'failed');
        expect(draft.submissionErrorTransient, isTrue);
        expect(draft.submissionAttempts, 1);

        stubSubmitOk();
        await gated.processAll(); // reconnect / resume / startup flush
        draft = (await repo.getDraft('report-1'))!;
        expect(draft.submissionState, 'submitted');
      });
    }

    // A connection error is only "transient" when the device could reach the network and the
    // server still did not answer — otherwise it is the technician being offline, which the queue
    // must not charge against the retry budget. `recheck` is the probe's answer; the default in
    // this group is `false` (nothing reachable), so pin the reachable side explicitly here.
    test('a connection error with a reachable network is transient', () async {
      recheck = true;
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'k');
      stubSubmitThrows(
        DioException(requestOptions: reqOpts, type: DioExceptionType.connectionTimeout),
      );
      await gated.processAll();
      final draft = (await repo.getDraft('report-1'))!;
      expect(draft.submissionState, 'failed');
      expect(draft.submissionErrorTransient, isTrue);
      expect(
        draft.submissionAttempts,
        0,
        reason: 'the server never answered, so this must not spend a retry',
      );
    });

    test('transient retries stop at the cap and the row stays failed', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'k');
      stubSubmitThrows(http(503));

      for (var i = 0; i < 9; i++) {
        await gated.processAll();
      }

      final draft = (await repo.getDraft('report-1'))!;
      expect(draft.submissionState, 'failed');
      expect(draft.submissionAttempts, 5);
      expect(submitCalls(), 5);
    });

    test('manual retry() resets the attempt budget and sends again', () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'k');
      stubSubmitThrows(http(503));
      for (var i = 0; i < 6; i++) {
        await gated.processAll();
      }
      expect((await repo.getDraft('report-1'))!.submissionAttempts, 5);

      stubSubmitOk();
      await gated.retry('report-1');
      final draft = (await repo.getDraft('report-1'))!;
      expect(draft.submissionState, 'submitted');
      expect(draft.submissionAttempts, 0);
    });

    test('a permanent 4xx fails immediately, is never auto-retried, and shows the server detail',
        () async {
      await _insertDraft(db, submissionState: 'readyToSubmit', idempotencyKey: 'k');
      stubSubmitThrows(
        http(400, body: {'title': 'Bad Request', 'detail': 'Il rapportino è già in stato Inviato.'}),
      );
      await gated.processAll();
      await gated.processAll();
      await gated.processAll();

      final draft = (await repo.getDraft('report-1'))!;
      expect(draft.submissionState, 'failed');
      expect(draft.submissionErrorTransient, isFalse);
      expect(draft.submissionError, contains('Il rapportino è già in stato Inviato.'));
      expect(submitCalls(), 1);
    });

    test('a missing local file is a permanent failure with a specific message', () async {
      await _insertDraft(
        db,
        submissionState: 'readyToSubmit',
        idempotencyKey: 'k',
        isPendingAllegato: true,
      );
      when(
        () => mockApiClient.uploadAttachment(
          reportId: any(named: 'reportId'),
          localPath: any(named: 'localPath'),
          fileName: any(named: 'fileName'),
          contentType: any(named: 'contentType'),
          kind: any(named: 'kind'),
          capturedLatitude: any(named: 'capturedLatitude'),
          capturedLongitude: any(named: 'capturedLongitude'),
          capturedAt: any(named: 'capturedAt'),
        ),
      ).thenThrow(const PathNotFoundException('/local/photo.jpg', OSError('No such file', 2)));

      await gated.processAll();
      await gated.processAll();

      final draft = (await repo.getDraft('report-1'))!;
      expect(draft.submissionState, 'failed');
      expect(draft.submissionErrorTransient, isFalse);
      expect(draft.submissionError, contains('File non trovato sul dispositivo'));
      expect(draft.submissionError, isNot(contains('Errore imprevisto')));
    });
  });
}
