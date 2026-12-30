import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';

/// Schema 69 -> 70: `unita_misura_locali`, the company's units of measure for the offline pickers.
void main() {
  late Directory dir;
  late File file;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    dir = Directory.systemTemp.createTempSync('tasktap_mig70_');
    file = File('${dir.path}/app.sqlite');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  for (final tableMissing in [true, false]) {
    test('the unit table arrives empty and a queued punch survives '
        '(table missing: $tableMissing)', () async {
      final before = AppDatabase(NativeDatabase(file));
      final tapped = DateTime.utc(2026, 12, 29, 16);
      await before
          .into(before.cantierePunches)
          .insert(
            CantierePunchesCompanion.insert(id: 'out', eventTime: tapped, eventType: 'uscita'),
          );
      await before.close();

      final db = AppDatabase(
        NativeDatabase(
          file,
          setup: (raw) {
            if (tableMissing) raw.execute('DROP TABLE unita_misura_locali');
            raw.execute('PRAGMA user_version = 69');
          },
        ),
      );
      addTearDown(db.close);

      final row = (await db.select(db.cantierePunches).get()).single;
      expect(row.eventTime.toUtc(), tapped);
      expect(row.isPendingSync, isTrue);

      expect(await db.select(db.unitaMisuraLocali).get(), isEmpty);
      await db
          .into(db.unitaMisuraLocali)
          .insert(UnitaMisuraLocaliCompanion.insert(codice: 'pz', descrizione: 'Pezzi', ordine: 0));
      expect((await db.select(db.unitaMisuraLocali).get()).single.codice, 'pz');
    });
  }
}
