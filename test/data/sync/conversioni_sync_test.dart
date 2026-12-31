// dart format width=100
// The unit-conversion half of the sync.
//
// `conversioniArticoli` travels whole on every full sync, so the table is replaced, and an empty list
// is a fact ("none"). A server that predates it omits the key and a checklist-only answer sends it
// null: neither says anything, and the table stays.

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';

class MockDio extends Mock implements Dio {}

const _absent = Object();

Map<String, dynamic> riga(String materialeId, String unita, Object fattore) => {
  'materialeId': materialeId,
  'unita': unita,
  'fattore': fattore,
};

Map<String, dynamic> body({Object? conversioni = _absent}) => {
  'syncedAt': '2026-12-30T08:00:00Z',
  'since': null,
  'customers': <Object>[],
  'tickets': <Object>[],
  if (!identical(conversioni, _absent)) 'conversioniArticoli': conversioni,
};

Map<String, dynamic> materiale(String id, {Object? fattore = _absent}) => {
  'id': id,
  'tenantId': 't1',
  'createdAt': '2026-12-30T08:00:00Z',
  'reportId': 'r1',
  'materialeId': 'art-1',
  'quantity': 2,
  'unitOfMeasure': 'box',
  if (!identical(fattore, _absent)) 'fattoreConversione': fattore,
};

void main() {
  late AppDatabase db;
  late MockDio dio;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase(NativeDatabase.memory());
    dio = MockDio();
  });
  tearDown(() => db.close());

  Future<void> syncWith(Map<String, dynamic> data) async {
    when(
      () => dio.get<Map<String, dynamic>>(any(), queryParameters: any(named: 'queryParameters')),
    ).thenAnswer(
      (_) async => Response(
        data: data,
        statusCode: 200,
        requestOptions: RequestOptions(path: '/api/sync/mobile'),
      ),
    );
    await SyncService(db: db, dio: dio).sync();
  }

  Future<Set<String>> stored() async => {
    for (final r in await db.select(db.conversioniLocali).get())
      '${r.materialeId} ${r.unita} ${r.fattore}',
  };

  test('payload conversions replace the previous ones', () async {
    await syncWith(body(conversioni: [riga('a', 'box', 100), riga('b', 'cf', 6)]));
    expect(await stored(), {'a box 100.0', 'b cf 6.0'});

    await syncWith(body(conversioni: [riga('a', 'box', '50')]));
    expect(await stored(), {'a box 50.0'});
  });

  test('an empty list clears, a missing or null one keeps', () async {
    await syncWith(body(conversioni: [riga('a', 'box', 100)]));
    await syncWith(body());
    expect(await stored(), {'a box 100.0'});
    await syncWith(body(conversioni: null));
    expect(await stored(), {'a box 100.0'});

    await syncWith(body(conversioni: <Object>[]));
    expect(await stored(), isEmpty);
  });

  test('a blank, repeated or zero-factor row never fails the sync', () async {
    await syncWith(
      body(
        conversioni: [
          riga('a', 'box', 100),
          riga('a', 'box', 100),
          riga('a', ' ', 5),
          riga('', 'box', 5),
          riga('a', 'cf', 0),
        ],
      ),
    );
    expect(await stored(), {'a box 100.0'});
  });

  test('a mirrored report row converts only when the server stored a factor, and never carries a '
      'shown factor', () async {
    await db
        .into(db.draftReports)
        .insert(
          DraftReportsCompanion.insert(
            id: 'r1',
            tenantId: 't1',
            createdAt: DateTime.utc(2026, 12, 30),
            title: 'Rapportino',
            insertedUserId: 'u1',
            locationId: 'l1',
            isLocalOnly: const Value(false),
          ),
        );

    await syncWith({
      ...body(),
      'reportStaff': <Object>[],
      'reportMateriali': [
        materiale('converted', fattore: 100),
        materiale('unconverted', fattore: null),
        materiale('old-server'),
      ],
      'reportVersions': [
        {'reportId': 'r1', 'version': 'v1'},
      ],
    });

    final rows = {for (final r in await db.select(db.reportMateriali).get()) r.id: r};
    expect(rows['converted']!.convertiUnita, isTrue);
    expect(rows['unconverted']!.convertiUnita, isFalse);
    expect(rows['old-server']!.convertiUnita, isFalse);
    expect(rows.values.map((r) => r.fattoreMostrato), everyElement(isNull));
    expect(rows['converted']!.fattoreConversione, 100);
    expect(rows['unconverted']!.fattoreConversione, isNull);
    expect(rows['old-server']!.fattoreConversione, isNull);
  });
}
