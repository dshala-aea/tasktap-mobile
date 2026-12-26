// Clock-out from the site detail sheet: the recorded time is the tap.

import 'dart:io' show sleep;

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/location/location_service.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_worklog_api_client.dart';
import 'package:tasktap_mobile/features/cantiere/cantiere_close_sheet.dart';

import '../../support/server_time_label.dart';

// ── Fakes ─────────────────────────────────────────────────────────────────────

class _FakeApiClient extends CantiereWorklogApiClient {
  _FakeApiClient({this.endShouldThrow = false}) : super(Dio(), currentUserId: () async => 'me');

  final bool endShouldThrow;

  final List<EndCantiereRequest?> endRequests = [];
  final List<List<CantiereMobileSessionDto>> upsertCalls = [];

  // Overridden so ChiudiTurnoScreen's own `activeCantiereLogProvider.notifier` read (to call
  // `clearActive()` on a successful end) doesn't fall through to the real base implementation's
  // network call — with no baseUrl configured that hangs for a very long default timeout instead
  // of failing fast, which is what made this fake necessary in the original
  // cantiere_timbra_screen_test.dart's own `_FakeApiClient` too.
  /// The visit being closed is open on the server, as long as the server can be reached.
  @override
  Future<List<CantiereWorkLogDto>> getActive() async {
    if (endShouldThrow) {
      throw DioException(
        requestOptions: RequestOptions(path: '/api/cantiereworklog'),
        type: DioExceptionType.connectionError,
      );
    }
    return [
      CantiereWorkLogDto(
        id: 'open',
        userId: 'me',
        cantiereId: 'cant-1',
        customerId: 'cust-1',
        workDate: DateTime.utc(2020),
        startTime: '08:00:00',
      ),
    ];
  }

  @override
  Future<EndCantiereResult> endCantiere([EndCantiereRequest? request]) async {
    if (endShouldThrow) {
      throw DioException(
        requestOptions: RequestOptions(path: '/api/cantiereworklog/end'),
        type: DioExceptionType.connectionError,
      );
    }
    endRequests.add(request);
    return const EndCantiereResult();
  }

  @override
  Future<List<CantiereMobileSessionResult>> upsertSessions(
    List<CantiereMobileSessionDto> sessions,
  ) async {
    upsertCalls.add(List.of(sessions));
    return sessions
        .map(
          (s) => CantiereMobileSessionResult(
            clientId: s.clientId,
            cantiereWorkLogId: 'wl-${s.clientId}',
            startTime: serverTimeLabel(s.startTime),
            endTime: s.endTime == null ? null : serverTimeLabel(s.endTime!),
            isActive: s.endTime == null,
          ),
        )
        .toList();
  }
}

class _SlowLocationService extends ILocationService {
  late DateTime answeredAt;

  @override
  Future<GpsCoords?> getCurrentPosition() async {
    sleep(const Duration(milliseconds: 1100));
    answeredAt = DateTime.now().toUtc();
    return (lat: 45.4654, lng: 9.1859, accuracy: 10.0);
  }
}

// ── Helpers ───────────────────────────────────────────────────────────────────

AppDatabase _makeDb() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  return AppDatabase(NativeDatabase.memory());
}

void main() {
  late AppDatabase db;
  setUp(() => db = _makeDb());
  tearDown(() async => db.close());

  for (final offline in [false, true]) {
    testWidgets('records the tap time, not the time GPS answered (offline: $offline)', (
      tester,
    ) async {
      final api = _FakeApiClient(endShouldThrow: offline);
      final gps = _SlowLocationService();
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cantiereWorklogApiClientProvider.overrideWithValue(api),
            locationServiceProvider.overrideWithValue(gps),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => showCantiereCloseSheet(
                    context,
                    cantiereId: 'cant-1',
                    cantiereName: 'Cantiere Via Roma',
                    startTime: DateTime.now().toUtc().subtract(const Duration(hours: 1)),
                    workLogId: 'theirs',
                  ),
                  child: const Text('apri'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('apri'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      await tester.tap(find.text('Conferma uscita'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }

      final row = (await db.select(db.cantierePunches).get()).single;
      expect(row.workLogId, 'theirs');
      final recorded = offline
          ? row.eventTime.toUtc()
          : api.endRequests.single!.deviceUtc!;
      expect(gps.answeredAt.difference(recorded).inMilliseconds, greaterThanOrEqualTo(1000));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  }
}
