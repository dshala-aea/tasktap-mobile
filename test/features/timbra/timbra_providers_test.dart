// Tests for Timbra providers and domain logic.
//
// Uses an in-memory Drift DB — no network, no file system.
// Verifies:
//   - deriveShiftState: correctly tracks isOnShift / isOnPause
//   - computeTotalWorked: sums working segments excluding pauses
//   - PunchNotifier: toggles shift on/off and records sessions
//   - todaySessionsProvider: returns only today's sessions
//   - timbraStateProvider: reflects punch state
//   - pauseGuardProvider: forwards StartBreak/EndBreak to resolveGuard

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/utils/read_settled.dart';
import 'package:tasktap_mobile/core/location/location_service.dart';
import 'package:tasktap_mobile/core/time/business_time.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/timbra_sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/work_session_repository.dart';
import 'package:tasktap_mobile/data/timbratura/worklog_api_client.dart';
import 'package:tasktap_mobile/features/timbra/timbra_providers.dart';

// ── Helpers ───────────────────────────────────────────────────────────────────

AppDatabase _makeDb() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  return AppDatabase(NativeDatabase.memory());
}

// No-op stub repo and API client so timbraSyncServiceProvider never hits Dio.
class _StubRepo implements IWorkSessionRepository {
  @override
  Stream<List<WorkSession>> watchSyncFailedSessions({
    Duration within = const Duration(days: 7),
  }) => const Stream<List<WorkSession>>.empty();

  @override
  Future<void> markSyncFailed(String id) async {}

  @override
  Future<void> addEvent({
    required String id,
    required DateTime eventTime,
    required String eventType,
    double? latitude,
    double? longitude,
    double? gpsAccuracyMeters,
  }) async {}
  @override
  Stream<List<WorkSession>> watchTodaySessions() => const Stream.empty();
  @override
  Future<List<WorkSession>> getTodaySessions() async => [];
  @override
  Stream<List<WorkSession>> watchAllSessions() => const Stream.empty();
  @override
  Future<List<WorkSession>> getAllSessions() async => [];
  @override
  Future<List<WorkSession>> getPendingSessions() async => [];
  @override
  Future<int> getPendingCount() async => 0;
  @override
  Future<void> markSynced(List<String> ids) async {}
  @override
  Future<void> clearToday() async {}
  @override
  Future<void> markReconciledOrphan(String id) async {}
}

class _NoopApiClient extends WorklogApiClient {
  _NoopApiClient() : super(Dio());
  @override
  Future<List<UpsertSessionResponse>> upsertSessions(
    List<MobileSessionDto> sessions, {
    List<MobileSessionDto> breaks = const [],
  }) async => [];
  @override
  Future<List<TodayWorkLogDto>> getToday() async => [];
}

TimbraSyncService _noopSyncService() =>
    TimbraSyncService(repo: _StubRepo(), apiClient: _NoopApiClient());

/// Wraps a real repo with a genuine `Future.delayed` before each write — standing in for
/// `NativeDatabase.createInBackground`'s real isolate round trip, which (unlike the in-memory DB
/// this test suite otherwise uses) takes long enough for an autoDispose provider's
/// `Timer`-scheduled dispose task to fire mid-write.
class _DelayedRepo implements IWorkSessionRepository {
  @override
  Stream<List<WorkSession>> watchSyncFailedSessions({
    Duration within = const Duration(days: 7),
  }) => const Stream<List<WorkSession>>.empty();

  @override
  Future<void> markSyncFailed(String id) async {}

  _DelayedRepo(this._inner);
  final IWorkSessionRepository _inner;

  @override
  Future<void> addEvent({
    required String id,
    required DateTime eventTime,
    required String eventType,
    double? latitude,
    double? longitude,
    double? gpsAccuracyMeters,
  }) async {
    await Future.delayed(const Duration(milliseconds: 5));
    await _inner.addEvent(
      id: id,
      eventTime: eventTime,
      eventType: eventType,
      latitude: latitude,
      longitude: longitude,
      gpsAccuracyMeters: gpsAccuracyMeters,
    );
  }

  @override
  Stream<List<WorkSession>> watchTodaySessions() => _inner.watchTodaySessions();
  @override
  Future<List<WorkSession>> getTodaySessions() => _inner.getTodaySessions();
  @override
  Stream<List<WorkSession>> watchAllSessions() => _inner.watchAllSessions();
  @override
  Future<List<WorkSession>> getAllSessions() => _inner.getAllSessions();
  @override
  Future<List<WorkSession>> getPendingSessions() => _inner.getPendingSessions();
  @override
  Future<int> getPendingCount() => _inner.getPendingCount();
  @override
  Future<void> markSynced(List<String> ids) => _inner.markSynced(ids);
  @override
  Future<void> clearToday() => _inner.clearToday();
  @override
  Future<void> markReconciledOrphan(String id) =>
      _inner.markReconciledOrphan(id);
}

/// Fake location service returning a fixed coordinate, never prompting — same shape as
/// cantiere_timbra_screen_test.dart's `_FakeLocationService`.
class _FakeLocationService extends ILocationService {
  const _FakeLocationService(this._coords);
  final GpsCoords? _coords;

  @override
  Future<GpsCoords?> getCurrentPosition() async => _coords;
}

/// Fake location service that would prompt for permission — PunchNotifier must never call
/// getCurrentPosition() when this is true (see `_captureGpsSilently`'s own doc comment on why
/// simple timbra must never interrupt a punch with a permission dialog).
class _WouldPromptLocationService extends ILocationService {
  const _WouldPromptLocationService();

  @override
  Future<bool> willPromptForPermission() async => true;

  @override
  Future<GpsCoords?> getCurrentPosition() async {
    throw StateError(
      'must not be called when willPromptForPermission() is true',
    );
  }
}

// ── deriveShiftState unit tests ───────────────────────────────────────────────

void main() {
  group('deriveShiftState', () {
    test('empty sessions → not on shift', () {
      final state = deriveShiftState([]);
      expect(state.isOnShift, isFalse);
      expect(state.isOnPause, isFalse);
    });

    test('ingresso → on shift', () {
      final sessions = [
        WorkSession(
          id: '1',
          eventTime: DateTime(2026, 6, 22, 8),
          eventType: 'ingresso',
          isPendingSync: true,
        ),
      ];
      final state = deriveShiftState(sessions);
      expect(state.isOnShift, isTrue);
      expect(state.isOnPause, isFalse);
      expect(state.shiftStartTime, equals(DateTime(2026, 6, 22, 8)));
    });

    test('ingresso then fine → not on shift', () {
      final sessions = [
        WorkSession(
          id: '1',
          eventTime: DateTime(2026, 6, 22, 8),
          eventType: 'ingresso',
          isPendingSync: true,
        ),
        WorkSession(
          id: '2',
          eventTime: DateTime(2026, 6, 22, 17),
          eventType: 'fine',
          isPendingSync: true,
        ),
      ];
      final state = deriveShiftState(sessions);
      expect(state.isOnShift, isFalse);
    });

    test('ingresso then pausa → on pause', () {
      final sessions = [
        WorkSession(
          id: '1',
          eventTime: DateTime(2026, 6, 22, 8),
          eventType: 'ingresso',
          isPendingSync: true,
        ),
        WorkSession(
          id: '2',
          eventTime: DateTime(2026, 6, 22, 12),
          eventType: 'pausa',
          isPendingSync: true,
        ),
      ];
      final state = deriveShiftState(sessions);
      expect(state.isOnShift, isTrue);
      expect(state.isOnPause, isTrue);
    });

    test('ingresso, pausa, ripresa → on shift not paused', () {
      final sessions = [
        WorkSession(
          id: '1',
          eventTime: DateTime(2026, 6, 22, 8),
          eventType: 'ingresso',
          isPendingSync: true,
        ),
        WorkSession(
          id: '2',
          eventTime: DateTime(2026, 6, 22, 12),
          eventType: 'pausa',
          isPendingSync: true,
        ),
        WorkSession(
          id: '3',
          eventTime: DateTime(2026, 6, 22, 13),
          eventType: 'ripresa',
          isPendingSync: true,
        ),
      ];
      final state = deriveShiftState(sessions);
      expect(state.isOnShift, isTrue);
      expect(state.isOnPause, isFalse);
    });
  });

  // ── computeTotalWorked unit tests ──────────────────────────────────────────

  group('computeTotalWorked', () {
    test('no sessions → zero', () {
      final total = computeTotalWorked([], DateTime(2026, 6, 22, 10));
      expect(total, Duration.zero);
    });

    test('ingresso at 08:00, no fine, now=12:00 → 4h', () {
      final sessions = [
        WorkSession(
          id: '1',
          eventTime: DateTime.utc(2026, 6, 22, 8),
          eventType: 'ingresso',
          isPendingSync: true,
        ),
      ];
      final now = DateTime.utc(2026, 6, 22, 12);
      final total = computeTotalWorked(sessions, now);
      expect(total.inMinutes, equals(240));
    });

    test('ingresso 08:00, fine 17:00 → 9h', () {
      final sessions = [
        WorkSession(
          id: '1',
          eventTime: DateTime.utc(2026, 6, 22, 8),
          eventType: 'ingresso',
          isPendingSync: true,
        ),
        WorkSession(
          id: '2',
          eventTime: DateTime.utc(2026, 6, 22, 17),
          eventType: 'fine',
          isPendingSync: true,
        ),
      ];
      final total = computeTotalWorked(sessions, DateTime.utc(2026, 6, 22, 17));
      expect(total.inMinutes, equals(540));
    });

    test('pausa excluded: 08:00–12:00 work, 12:00–13:00 pausa, 13:00–17:00 work → 8h', () {
      final sessions = [
        WorkSession(
          id: '1',
          eventTime: DateTime.utc(2026, 6, 22, 8),
          eventType: 'ingresso',
          isPendingSync: true,
        ),
        WorkSession(
          id: '2',
          eventTime: DateTime.utc(2026, 6, 22, 12),
          eventType: 'pausa',
          isPendingSync: true,
        ),
        WorkSession(
          id: '3',
          eventTime: DateTime.utc(2026, 6, 22, 13),
          eventType: 'ripresa',
          isPendingSync: true,
        ),
        WorkSession(
          id: '4',
          eventTime: DateTime.utc(2026, 6, 22, 17),
          eventType: 'fine',
          isPendingSync: true,
        ),
      ];
      final total = computeTotalWorked(sessions, DateTime.utc(2026, 6, 22, 17));
      expect(total.inMinutes, equals(480));
    });
  });

  // ── Repository + Riverpod provider integration ────────────────────────────

  group('WorkSessionRepository + todaySessionsProvider', () {
    late AppDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = _makeDb();
      container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          timbraSyncServiceProvider.overrideWithValue(_noopSyncService()),
        ],
      );
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('todaySessionsProvider emits empty list when db empty', () async {
      container.listen(todaySessionsProvider, (_, _) {});
      final result = await container.read(todaySessionsProvider.future);
      expect(result, isEmpty);
    });

    test('addEvent then todaySessionsProvider returns the event', () async {
      final repo = container.read(workSessionRepositoryProvider);
      final now = DateTime.now().toUtc();
      await repo.addEvent(id: 'test-1', eventTime: now, eventType: 'ingresso');

      container.listen(todaySessionsProvider, (_, _) {});
      final result = await container.read(todaySessionsProvider.future);
      expect(result.length, equals(1));
      expect(result.first.eventType, equals('ingresso'));
    });

    test('hasPendingSyncProvider ignores reconciler mirrors', () async {
      final repo = container.read(workSessionRepositoryProvider);
      await repo.addEvent(
        id: 'mirror',
        eventTime: DateTime.now().toUtc(),
        eventType: 'ingresso',
      );
      await repo.markReconciledOrphan('mirror');

      container.listen(todaySessionsProvider, (_, _) {});
      await container.read(todaySessionsProvider.future);

      expect(container.read(hasPendingSyncProvider), isFalse);
    });

    test('hasPendingSyncProvider still reports a real unsent punch', () async {
      final repo = container.read(workSessionRepositoryProvider);
      await repo.addEvent(
        id: 'real',
        eventTime: DateTime.now().toUtc(),
        eventType: 'ingresso',
      );

      container.listen(todaySessionsProvider, (_, _) {});
      await container.read(todaySessionsProvider.future);

      expect(container.read(hasPendingSyncProvider), isTrue);
    });

    test('a held punch of an earlier day keeps Fine turno and pausa usable', () async {
      // Kept pending while the company's service was not active: the server has never seen the
      // shift, so its "not clocked in" must not disable the only controls that can finish it.
      const refused = GiornataDto(
        status: 'ClockedOut',
        workedMinutes: 0,
        breakMinutes: 0,
        isPayrollLocked: false,
        actions: [
          GiornataActionDto(action: 'ClockOut', enabled: false, reasonCode: 'not_clocked_in'),
          GiornataActionDto(action: 'StartBreak', enabled: false, reasonCode: 'not_clocked_in'),
        ],
      );
      final held = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          timbraSyncServiceProvider.overrideWithValue(_noopSyncService()),
          giornataProvider.overrideWith((ref) async => refused),
        ],
      );
      addTearDown(held.dispose);
      await held
          .read(workSessionRepositoryProvider)
          .addEvent(
            id: 'held-opener',
            eventTime: DateTime.now().toUtc().subtract(const Duration(days: 2)),
            eventType: 'ingresso',
          );

      held.listen(punchGuardProvider, (_, _) {});
      held.listen(pauseGuardProvider, (_, _) {});
      await held.read(allSessionsProvider.future);
      await held.read(giornataProvider.future);

      expect(held.read(hasPendingSyncProvider), isTrue);
      expect(held.read(punchGuardProvider).blocked, isFalse);
      expect(held.read(pauseGuardProvider).blocked, isFalse);
    });

    test('PunchNotifier: punch-in creates ingresso event', () async {
      final notifier = container.read(punchNotifierProvider.notifier);
      const initialState = TimbraState();

      await notifier.punch(initialState);

      container.listen(todaySessionsProvider, (_, _) {});
      final sessions = await container.read(todaySessionsProvider.future);
      expect(sessions.length, equals(1));
      expect(sessions.first.eventType, equals('ingresso'));
    });

    test('PunchNotifier: punch-in then punch-out creates fine event', () async {
      final notifier = container.read(punchNotifierProvider.notifier);

      // First punch → ingresso
      await notifier.punch(const TimbraState());

      // Second punch → fine (shift is now active)
      await notifier.punch(const TimbraState(isOnShift: true));

      container.listen(todaySessionsProvider, (_, _) {});
      final sessions = await container.read(todaySessionsProvider.future);
      expect(sessions.length, equals(2));
      expect(sessions[0].eventType, equals('ingresso'));
      expect(sessions[1].eventType, equals('fine'));
    });

    test('actionableShiftStateProvider sees a shift opened on an earlier business day', () async {
      // The cross-midnight case the flag must never break: the opener is real and still open, but
      // outside today's window. Two days back keeps this independent of the wall clock (the Rome
      // midnight flake class).
      final repo = container.read(workSessionRepositoryProvider);
      await repo.addEvent(
        id: 'night-opener',
        eventTime: DateTime.now().toUtc().subtract(const Duration(days: 2)),
        eventType: 'ingresso',
      );

      // Today's view — the sessions card and the "Ore lavorate oggi" total use it — cannot see it.
      final today = deriveShiftState(
        await container.readSettled(todaySessionsProvider.future),
      );
      expect(today.isOnShift, isFalse);

      // The state a punch control acts on can. `listen` keeps both autoDispose streams alive
      // between the read and the assertion.
      final sub = container.listen(actionableShiftStateProvider, (_, _) {});
      addTearDown(sub.close);
      container.listen(allSessionsProvider, (_, _) {});
      await container.read(allSessionsProvider.future);
      final actionable = container.read(actionableShiftStateProvider);

      expect(actionable.isOnShift, isTrue);
      expect(actionable.shiftStartTime, isNotNull);
    });

    test(
      'timbraStateProvider: sessions after punch derive correct state',
      () async {
        final notifier = container.read(punchNotifierProvider.notifier);
        await notifier.punch(const TimbraState());

        // Wait for DB to emit the new session.
        container.listen(todaySessionsProvider, (_, _) {});
        final sessions = await container.read(todaySessionsProvider.future);
        final state = deriveShiftState(sessions);
        expect(state.isOnShift, isTrue);
      },
    );

    test('clearToday removes all sessions', () async {
      final repo = container.read(workSessionRepositoryProvider);
      final now = DateTime.now().toUtc();
      await repo.addEvent(id: 'a', eventTime: now, eventType: 'ingresso');
      await repo.addEvent(
        id: 'b',
        eventTime: now.add(const Duration(hours: 4)),
        eventType: 'fine',
      );
      await repo.clearToday();

      container.listen(todaySessionsProvider, (_, _) {});
      final sessions = await container.read(todaySessionsProvider.future);
      expect(sessions, isEmpty);
    });
  });

  // ── punchNotifierProvider lifetime (dashboard autoDispose race) ────────────
  //
  // punchNotifierProvider is `.autoDispose`, but dashboard_screen.dart's own doc comments
  // describe it as "the one, app-wide punchNotifierProvider instance" — the whole guard/toast
  // contract (`_throwIfPunchFailed` in active_tracker_strip.dart) depends on that single
  // instance's `state` surviving from the write to the read-back. Only `_ClockInPrompt` (shown
  // while idle) ever `ref.watch`es it; once a shift starts, that widget unmounts and
  // ActiveTrackerStrip's Pausa/Ferma buttons only `ref.read` it — nothing keeps it alive. In
  // production the write goes through `NativeDatabase.createInBackground` (a real isolate round
  // trip); this test stands in for that with a genuine `Future.delayed` so the provider
  // scheduler's dispose task (a `Timer`-scheduled macrotask — see riverpod's
  // `ProviderScheduler._defaultVsync`) has a real chance to fire mid-write, exactly as it does on
  // a device.
  group(
    'punchNotifierProvider survives an unwatched read across a real async gap',
    () {
      late AppDatabase db;
      late ProviderContainer container;

      setUp(() {
        db = _makeDb();
        container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            timbraSyncServiceProvider.overrideWithValue(_noopSyncService()),
            workSessionRepositoryProvider.overrideWithValue(
              _DelayedRepo(WorkSessionRepository(db)),
            ),
          ],
        );
      });

      tearDown(() async {
        container.dispose();
        await db.close();
      });

      test(
        'punch() does not throw when nothing ref.watch()es the provider',
        () async {
          final notifier = container.read(punchNotifierProvider.notifier);

          await notifier.punch(const TimbraState());

          container.listen(todaySessionsProvider, (_, _) {});
          final sessions = await container.read(todaySessionsProvider.future);
          expect(sessions.length, equals(1));
          expect(sessions.first.eventType, equals('ingresso'));
        },
      );

      test(
        'togglePause() does not throw when nothing ref.watch()es the provider',
        () async {
          final notifier = container.read(punchNotifierProvider.notifier);
          await notifier.punch(const TimbraState());

          await notifier.togglePause(const TimbraState(isOnShift: true));

          container.listen(todaySessionsProvider, (_, _) {});
          final sessions = await container.read(todaySessionsProvider.future);
          expect(sessions.length, equals(2));
          expect(sessions.last.eventType, equals('pausa'));
        },
      );
    },
  );

  // ── pauseGuardProvider ──────────────────────────────────────────────────────
  //
  // Mirrors punchGuardProvider's contract, just with the break action pair.
  // resolveGuard's own decision logic is exhaustively covered in
  // timbra_guard_test.dart; this only checks the provider forwards the right
  // action name for each shift state.

  group('pauseGuardProvider', () {
    late AppDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = _makeDb();
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    GiornataDto giornataWith(List<GiornataActionDto> actions) => GiornataDto(
      status: 'Working',
      workedMinutes: 0,
      breakMinutes: 0,
      isPayrollLocked: false,
      actions: actions,
    );

    test('requests StartBreak when not currently on a break', () async {
      container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          timbraSyncServiceProvider.overrideWithValue(_noopSyncService()),
          giornataProvider.overrideWith(
            (ref) async => giornataWith([
              const GiornataActionDto(
                action: 'StartBreak',
                enabled: false,
                reasonCode: 'not_clocked_in',
                reason: 'Non risulti in servizio.',
              ),
            ]),
          ),
        ],
      );

      final guard = await container
          .read(giornataProvider.future)
          .then((_) => container.read(pauseGuardProvider));

      expect(guard.blocked, isTrue);
      expect(guard.reason, contains('servizio'));
    });

    test('requests EndBreak when currently on a break', () async {
      container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          timbraSyncServiceProvider.overrideWithValue(_noopSyncService()),
          giornataProvider.overrideWith(
            (ref) async => giornataWith([
              const GiornataActionDto(
                action: 'EndBreak',
                enabled: false,
                reasonCode: 'not_on_break',
                reason: 'Non risulti in pausa.',
              ),
            ]),
          ),
        ],
      );

      // Put the derived shift state into "on pause" by seeding events, then
      // mark them synced — resolveGuard deliberately ignores a stale server
      // refusal while events are still pending (see timbra_guard_test.dart),
      // so an unsynced seed here would pass for the wrong reason.
      //
      // Anchored to the start of today's business day rather than to `now`: the day-scoped
      // `todaySessionsProvider` window ends at Rome midnight, so `now` + 5 minutes pushed the
      // pausa into TOMORROW's window during the last five minutes of the Rome day — the derived
      // state stayed "on shift", the guard then agreed with the server's EndBreak refusal
      // instead of overriding it, and the assertion failed for a reason that had nothing to do
      // with the code under test.
      final bt = BusinessTime.fallback();
      final dayStart = bt.utcRangeForBusinessDate(bt.businessToday()).$1;
      final sessionRepo = container.read(workSessionRepositoryProvider);
      await sessionRepo.addEvent(
        id: 'a',
        eventTime: dayStart,
        eventType: 'ingresso',
      );
      await sessionRepo.addEvent(
        id: 'b',
        eventTime: dayStart.add(const Duration(minutes: 5)),
        eventType: 'pausa',
      );
      await sessionRepo.markSynced(['a', 'b']);
      container.listen(todaySessionsProvider, (_, _) {});
      await container.read(todaySessionsProvider.future);
      container.listen(giornataProvider, (_, _) {});
      await container.read(giornataProvider.future);

      final guard = container.read(pauseGuardProvider);

      expect(guard.blocked, isTrue);
      expect(guard.reason, contains('pausa'));
    });
  });

  // ── PunchNotifier GPS capture (item 10b) ─────────────────────────────────────
  //
  // GPS on simple attendance punch used to be hardcoded to null in TimbraSyncService, even
  // though a position was often available for free. PunchNotifier now captures it, silently and
  // best-effort, for interval-opening events (ingresso/ripresa) only.

  group('PunchNotifier GPS capture', () {
    late AppDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = _makeDb();
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('punch-in (ingresso) persists the captured position', () async {
      container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          timbraSyncServiceProvider.overrideWithValue(_noopSyncService()),
          locationServiceProvider.overrideWithValue(
            const _FakeLocationService((
              lat: 45.4654,
              lng: 9.1859,
              accuracy: 8.0,
            )),
          ),
        ],
      );

      await container
          .read(punchNotifierProvider.notifier)
          .punch(const TimbraState());

      container.listen(todaySessionsProvider, (_, _) {});
      final sessions = await container.read(todaySessionsProvider.future);
      expect(sessions.single.eventType, 'ingresso');
      expect(sessions.single.latitude, 45.4654);
      expect(sessions.single.longitude, 9.1859);
      expect(sessions.single.gpsAccuracyMeters, 8.0);
    });

    test(
      'punch-out (fine) never carries a position, even when one is available',
      () async {
        container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            timbraSyncServiceProvider.overrideWithValue(_noopSyncService()),
            locationServiceProvider.overrideWithValue(
              const _FakeLocationService((
                lat: 45.4654,
                lng: 9.1859,
                accuracy: 8.0,
              )),
            ),
          ],
        );

        final notifier = container.read(punchNotifierProvider.notifier);
        await notifier.punch(const TimbraState());
        await notifier.punch(const TimbraState(isOnShift: true));

        container.listen(todaySessionsProvider, (_, _) {});
        final sessions = await container.read(todaySessionsProvider.future);
        final fine = sessions.firstWhere((s) => s.eventType == 'fine');
        expect(fine.latitude, isNull);
        expect(fine.longitude, isNull);
      },
    );

    test('no position available (GPS off/denied) → event persists with null coordinates, punch '
        'still succeeds', () async {
      container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          timbraSyncServiceProvider.overrideWithValue(_noopSyncService()),
          locationServiceProvider.overrideWithValue(
            const _FakeLocationService(null),
          ),
        ],
      );

      await container
          .read(punchNotifierProvider.notifier)
          .punch(const TimbraState());

      container.listen(todaySessionsProvider, (_, _) {});
      final sessions = await container.read(todaySessionsProvider.future);
      expect(sessions.single.eventType, 'ingresso');
      expect(sessions.single.latitude, isNull);
      expect(container.read(punchNotifierProvider), isA<AsyncData<void>>());
    });

    test(
      'never prompts for permission — skips capture instead of asking',
      () async {
        container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            timbraSyncServiceProvider.overrideWithValue(_noopSyncService()),
            locationServiceProvider.overrideWithValue(
              const _WouldPromptLocationService(),
            ),
          ],
        );

        // _WouldPromptLocationService.getCurrentPosition() throws if ever called — reaching this
        // line without throwing is the assertion that _captureGpsSilently short-circuited on
        // willPromptForPermission() instead of prompting.
        await container
            .read(punchNotifierProvider.notifier)
            .punch(const TimbraState());

        container.listen(todaySessionsProvider, (_, _) {});
        final sessions = await container.read(todaySessionsProvider.future);
        expect(sessions.single.latitude, isNull);
        expect(container.read(punchNotifierProvider), isA<AsyncData<void>>());
      },
    );

    test('ripresa (resume) also captures a position, like ingresso', () async {
      container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          timbraSyncServiceProvider.overrideWithValue(_noopSyncService()),
          locationServiceProvider.overrideWithValue(
            const _FakeLocationService((lat: 45.5, lng: 9.5, accuracy: 6.0)),
          ),
        ],
      );

      final notifier = container.read(punchNotifierProvider.notifier);
      await notifier.punch(const TimbraState()); // ingresso
      await notifier.togglePause(const TimbraState(isOnShift: true)); // pausa
      await notifier.togglePause(
        const TimbraState(isOnShift: true, isOnPause: true),
      ); // ripresa

      container.listen(todaySessionsProvider, (_, _) {});
      final sessions = await container.read(todaySessionsProvider.future);
      final ripresa = sessions.firstWhere((s) => s.eventType == 'ripresa');
      expect(ripresa.latitude, 45.5);
      expect(ripresa.longitude, 9.5);
    });
  });
}
