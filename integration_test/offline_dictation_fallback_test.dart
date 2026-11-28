// dart format width=100

// ══════════════════════════════════════════════════════════════════════════════
// Integration test: no signal → on-device dictation, manual rapportino, one submit
//
// IMPORTANT: this test needs a device or emulator. It proves the app's own logic with a mocked
// connectivity/AI client, NOT the microphone, the permissions or the platform speech service —
// those are the physical-device checklist that accompanies this file.
//
//   flutter test integration_test/offline_dictation_fallback_test.dart -d <device>
//
// ADR-0017: with the AI unreachable the technician can still dictate into the report's own text
// fields (on-device only), create a local draft and submit it once; a retry reuses the original
// Idempotency-Key so the server deduplicates.
// ══════════════════════════════════════════════════════════════════════════════

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:tasktap_mobile/core/dictation/dictate_button.dart';
import 'package:tasktap_mobile/core/dictation/dictation_capability.dart';
import 'package:tasktap_mobile/core/dictation/dictation_outcome.dart';
import 'package:tasktap_mobile/core/dictation/dictation_service.dart';
import 'package:tasktap_mobile/core/location/location_service.dart' show gpsPreferenceProvider;
import 'package:tasktap_mobile/core/widgets/app_button.dart';
import 'package:tasktap_mobile/data/ai/ai_api_client.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/reports/draft_report_repository.dart';
import 'package:tasktap_mobile/data/reports/report_submit_api_client.dart';
import 'package:tasktap_mobile/data/reports/submit_report_request.dart';
import 'package:tasktap_mobile/data/sync/submission_queue.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart'
    show SyncNotifier, SyncService, appDatabaseProvider, syncProvider;
import 'package:tasktap_mobile/features/rapportino/ai_copilot_screen.dart';
import 'package:tasktap_mobile/features/rapportino/steps/step_dettagli.dart';
import 'package:tasktap_mobile/presentation/providers/auth_providers.dart';
import 'package:tasktap_mobile/presentation/providers/report_editor_providers.dart'
    show reportEditorProvider;

// ── Fakes ─────────────────────────────────────────────────────────────────────

class MockReportSubmitApiClient extends Mock implements ReportSubmitApiClient {}

class FakeSubmitReportRequest extends Fake implements SubmitReportRequest {}

/// The AI is unreachable: every conversation call fails the way Dio's offline path does, and the
/// copilot must degrade to the manual route instead of leaving a dead screen.
class _OfflineAiApiClient extends AiApiClient {
  _OfflineAiApiClient() : super(Dio());

  static const _offline = AiConversationException(
    null,
    'Nessuna connessione.',
    offline: true,
  );

  @override
  Future<AiQuotaDto> getQuota() async =>
      const AiQuotaDto(monthlyLimit: 20, used: 0, remaining: 20);

  @override
  Future<String?> resumeConversation(String ticketId) async => throw _offline;

  @override
  Future<AiConversationSessionDto> startConversation({
    String? ticketId,
    String? cantiereId,
  }) async => throw _offline;
}

/// Keeps the post-import lookup sync off the network in widget tests.
class _NoopSync extends SyncNotifier {
  _NoopSync(AppDatabase db) : super(SyncService(db: db, dio: Dio()), db);
  @override
  Future<void> performSync() async {}
}

/// A handset that can dictate Italian on-device without a network — the capability the AI outage
/// must never take away.
class _FakeDictationService implements IDictationService {
  bool started = false;

  @override
  bool get isListening => started;

  @override
  Future<DictationCapability> capability() async => const DictationCapability(
    recognizerAvailable: true,
    italianLocaleId: 'it_IT',
    onDeviceRecognitionAvailable: true,
    microphoneGranted: true,
  );

  @override
  Future<void> start({
    required ValueChanged<String> onTranscript,
    required ValueChanged<DictationOutcome> onDone,
  }) async {
    started = true;
    onTranscript('Sostituita la valvola');
    onDone(DictationOutcome.transcribed);
  }

  @override
  Future<void> stop() async => started = false;
}

// ── Helpers ───────────────────────────────────────────────────────────────────

const _reportId = 'offline-report-1';
const _tenantId = 'tenant-offline';
const _userId = 'user-offline';
const _locationId = 'loc-offline';
const _internalUserId = 'internal-guid-offline';

Future<void> _seedSubmittableDraft(AppDatabase db) async {
  await db
      .into(db.draftReports)
      .insert(
        DraftReportsCompanion.insert(
          id: _reportId,
          tenantId: _tenantId,
          createdAt: DateTime.utc(2026, 11, 28, 8),
          title: 'Intervento impianto elettrico',
          insertedUserId: _userId,
          locationId: _locationId,
          materialiNotRequired: const Value(true),
          isLocalOnly: const Value(true),
          stato: const Value('Bozza'),
        ),
      );
  await db
      .into(db.reportStaffTable)
      .insert(
        ReportStaffTableCompanion.insert(
          id: 'staff-offline-1',
          tenantId: _tenantId,
          createdAt: DateTime.utc(2026, 11, 28, 8),
          reportId: _reportId,
          userId: _userId,
          hoursWorked: const Value(2),
        ),
      );
}

DioException _serverUnavailable() => DioException(
  requestOptions: RequestOptions(path: '/api/reports/submit'),
  type: DioExceptionType.badResponse,
  response: Response<dynamic>(
    requestOptions: RequestOptions(path: '/api/reports/submit'),
    statusCode: 503,
  ),
);

// ══════════════════════════════════════════════════════════════════════════════
// Tests
// ══════════════════════════════════════════════════════════════════════════════

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => registerFallbackValue(FakeSubmitReportRequest()));

  testWidgets('AI unreachable: the copilot says so and keeps the manual editor reachable', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final router = GoRouter(
      initialLocation: '/copilot',
      routes: [
        GoRoute(
          path: '/copilot',
          builder: (context, state) => const AiCopilotScreen(ticketId: 'tk-offline'),
        ),
        // The manual editor, stubbed so the test proves the hand-off and the draft it wrote.
        GoRoute(
          path: '/altro/rapportini/editor/:reportId',
          builder: (context, state) =>
              Scaffold(body: Text('editor:${state.pathParameters['reportId']}')),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          aiApiClientProvider.overrideWithValue(_OfflineAiApiClient()),
          appDatabaseProvider.overrideWithValue(db),
          syncProvider.overrideWith((ref) => _NoopSync(db)),
          gpsPreferenceProvider.overrideWithValue(false),
          internalUserIdProvider.overrideWith((ref) async => _internalUserId),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    // The technician is told why the AI draft cannot start, in the app's own words.
    expect(
      find.textContaining('La bozza AI richiede la connessione e ora non c\'è segnale.'),
      findsOneWidget,
    );
    // Nothing that would send or confirm an AI turn is offered.
    expect(find.byKey(const ValueKey('ai-chat-send')), findsNothing);
    expect(find.widgetWithText(AppButton, 'Conferma'), findsNothing);

    // The manual route is one tap away and creates a real local draft.
    await tester.tap(find.widgetWithText(AppButton, 'Continua senza AI'));
    await tester.pumpAndSettle();

    expect(find.textContaining('editor:'), findsOneWidget);
    final rows = await db.select(db.draftReports).get();
    expect(rows, hasLength(1));
    expect(rows.single.insertedUserId, _internalUserId);
    expect(rows.single.submissionState, 'draft');
  });

  testWidgets('the real Dettagli step dictates offline: no AI client involved', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    const reportId = 'draft-dictation-1';
    await db
        .into(db.draftReports)
        .insert(
          DraftReportsCompanion.insert(
            id: reportId,
            tenantId: _tenantId,
            createdAt: DateTime.utc(2026, 11, 28, 8),
            title: 'Rapporto di intervento',
            insertedUserId: _userId,
            locationId: _locationId,
          ),
        );

    final service = _FakeDictationService();
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        gpsPreferenceProvider.overrideWithValue(false),
        dictationServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(reportEditorProvider(reportId), (_, _) {});
    addTearDown(sub.close);
    await container.read(reportEditorProvider(reportId).notifier).ready;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(body: StepDettagli(reportId: reportId)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The mic the technician actually sees is the one inside the Dettagli step's fields.
    final mic = find.descendant(
      of: find.byType(DictateButton).first,
      matching: find.byType(IconButton),
    );
    expect(mic, findsOneWidget);
    expect(
      tester.widget<IconButton>(mic).onPressed,
      isNotNull,
      reason: 'dictation is local: an AI outage must not disable the editor mic',
    );

    await tester.tap(mic);
    await tester.pumpAndSettle();

    expect(service.started, isTrue);
    final title = container.read(reportEditorProvider(reportId)).title;
    expect(title, contains('Sostituita la valvola'));
  });

  testWidgets('the queued rapportino submits once and a retry reuses the Idempotency-Key', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = DraftReportRepository(db);
    final api = MockReportSubmitApiClient();
    final queue = SubmissionQueue(repo: repo, apiClient: api);

    await _seedSubmittableDraft(db);

    final keys = <String>[];
    when(
      () => api.submitReport(
        request: any(named: 'request'),
        idempotencyKey: any(named: 'idempotencyKey'),
      ),
    ).thenAnswer((invocation) async {
      keys.add(invocation.namedArguments[#idempotencyKey] as String);
      // First attempt: the server answered a transient fault. Second: accepted.
      if (keys.length == 1) throw _serverUnavailable();
      return const SubmitReportResponse(
        id: _reportId,
        title: 'Intervento impianto elettrico',
        stato: '1',
        inviatoAt: null,
        replayed: true,
      );
    });

    await queue.enqueue(_reportId);
    final originalKey = (await repo.getDraft(_reportId))!.idempotencyKey;
    expect(originalKey, isNotNull);

    await queue.processAll();
    expect(
      (await repo.getDraft(_reportId))!.submissionState,
      DraftSubmissionState.failed.name,
    );

    await queue.retry(_reportId);

    final submitted = await repo.getDraft(_reportId);
    expect(submitted!.submissionState, DraftSubmissionState.submitted.name);
    expect(keys, hasLength(2));
    expect(keys.toSet(), {originalKey}, reason: 'a retry is the same submission to the server');
    verify(
      () => api.submitReport(
        request: any(named: 'request'),
        idempotencyKey: any(named: 'idempotencyKey'),
      ),
    ).called(2);
  });

  testWidgets('offline journey: copilot -> manual editor -> dictate -> one submit', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final service = _FakeDictationService();

    final router = GoRouter(
      initialLocation: '/copilot',
      routes: [
        GoRoute(
          path: '/copilot',
          builder: (context, state) => const AiCopilotScreen(ticketId: 'tk-offline'),
        ),
        // The real Dettagli step, so the mic the technician taps in the journey is the editor's.
        GoRoute(
          path: '/altro/rapportini/editor/:reportId',
          builder: (context, state) =>
              Scaffold(body: StepDettagli(reportId: state.pathParameters['reportId']!)),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          aiApiClientProvider.overrideWithValue(_OfflineAiApiClient()),
          appDatabaseProvider.overrideWithValue(db),
          syncProvider.overrideWith((ref) => _NoopSync(db)),
          gpsPreferenceProvider.overrideWithValue(false),
          internalUserIdProvider.overrideWith((ref) async => _internalUserId),
          dictationServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    // 1. The AI is unreachable; the technician leaves for the manual editor.
    expect(find.textContaining('richiede la connessione'), findsOneWidget);
    await tester.tap(find.widgetWithText(AppButton, 'Continua senza AI'));
    await tester.pumpAndSettle();

    // 2. The real Dettagli step is on screen and its mic dictates on-device.
    final mic = find.descendant(
      of: find.byType(DictateButton).first,
      matching: find.byType(IconButton),
    );
    expect(mic, findsOneWidget);
    await tester.tap(mic);
    await tester.pumpAndSettle();
    expect(service.started, isTrue);

    final draft = await db.select(db.draftReports).getSingle();

    // 3. The rapportino queues and is submitted exactly once, under the persisted key.
    final repo = DraftReportRepository(db);
    final api = MockReportSubmitApiClient();
    final queue = SubmissionQueue(repo: repo, apiClient: api);
    String? submittedKey;
    when(
      () => api.submitReport(
        request: any(named: 'request'),
        idempotencyKey: any(named: 'idempotencyKey'),
      ),
    ).thenAnswer((invocation) async {
      submittedKey = invocation.namedArguments[#idempotencyKey] as String;
      return SubmitReportResponse(
        id: draft.id,
        title: draft.title,
        stato: '1',
        inviatoAt: null,
        replayed: false,
      );
    });

    await queue.enqueue(draft.id);
    final originalKey = (await repo.getDraft(draft.id))!.idempotencyKey;
    await queue.processAll();

    final submitted = await repo.getDraft(draft.id);
    expect(submitted!.submissionState, DraftSubmissionState.submitted.name);
    expect(submittedKey, originalKey);
    verify(
      () => api.submitReport(
        request: any(named: 'request'),
        idempotencyKey: any(named: 'idempotencyKey'),
      ),
    ).called(1);
    expect(await db.select(db.draftReports).get(), hasLength(1));

    // Let the editor's debounced write and any staged timers fire before teardown.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
  });
}
