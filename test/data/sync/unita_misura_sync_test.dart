// The units-of-measure half of the sync.
//
// `unitaMisura` travels whole on every full sync, in the order the pickers show, so the mirror is
// replaced wholesale. A server that predates it omits the key and a checklist-only answer sends it
// empty: neither says anything about the company's units.

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show OrderingTerm, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';

class MockDio extends Mock implements Dio {}

Response<Map<String, dynamic>> ok(Map<String, dynamic> data) => Response(
  data: data,
  statusCode: 200,
  requestOptions: RequestOptions(path: '/api/sync/mobile'),
);

Map<String, dynamic> unita(String codice, [String? descrizione]) => {
  'codice': codice,
  'descrizione': descrizione ?? codice,
};

Map<String, dynamic> base({List<Map<String, dynamic>>? unitaMisura}) => {
  'syncedAt': '2026-12-30T08:00:00Z',
  'since': null,
  'customers': <Object>[],
  'tickets': <Object>[],
  'unitaMisura': ?unitaMisura,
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

  Future<void> syncWith(Map<String, dynamic> body) async {
    when(
      () => dio.get<Map<String, dynamic>>(any(), queryParameters: any(named: 'queryParameters')),
    ).thenAnswer((_) async => ok(body));
    await SyncService(db: db, dio: dio).sync();
  }

  Future<List<String>> codes() async {
    final rows = await (db.select(
      db.unitaMisuraLocali,
    )..orderBy([(u) => OrderingTerm.asc(u.ordine)])).get();
    return [for (final r in rows) r.codice];
  }

  test('payload units replace the previous ones, in the server order', () async {
    await syncWith(base(unitaMisura: [unita('pz', 'Pezzi'), unita('kg'), unita('Tanica')]));
    expect(await codes(), ['pz', 'kg', 'Tanica']);

    await syncWith(base(unitaMisura: [unita('rotolo'), unita('pz')]));
    expect(await codes(), ['rotolo', 'pz']);
  });

  test('a payload without unitaMisura keeps the units', () async {
    await syncWith(base(unitaMisura: [unita('pz')]));
    await syncWith(base());
    expect(await codes(), ['pz']);
  });

  test('an empty unitaMisura keeps the units', () async {
    await syncWith(base(unitaMisura: [unita('pz')]));
    await syncWith(base(unitaMisura: const []));
    expect(await codes(), ['pz']);
  });

  test('a blank or repeated code never fails the sync', () async {
    await syncWith(base(unitaMisura: [unita('pz'), unita(' '), unita('pz'), unita('kg')]));
    expect(await codes(), ['pz', 'kg']);
  });
}
