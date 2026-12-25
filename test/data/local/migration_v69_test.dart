// dart format width=100
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';

/// Schema 68 -> 69: `cantiere_punches.overruled_end`, the end the server kept instead of a
/// clock-out's own.
void main() {
  late Directory dir;
  late File file;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    dir = Directory.systemTemp.createTempSync('tasktap_mig69_');
    file = File('${dir.path}/app.sqlite');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  for (final columnMissing in [true, false]) {
    test('a queued clock-out survives, with no notice '
        '(column missing: $columnMissing)', () async {
      final before = AppDatabase(NativeDatabase(file));
      final tapped = DateTime.utc(2026, 12, 20, 16);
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
            if (columnMissing) {
              raw.execute('ALTER TABLE cantiere_punches DROP COLUMN overruled_end');
            }
            raw.execute('PRAGMA user_version = 68');
          },
        ),
      );
      addTearDown(db.close);

      final row = (await db.select(db.cantierePunches).get()).single;
      expect(row.eventTime.toUtc(), tapped);
      expect(row.isPendingSync, isTrue);
      expect(row.overruledEnd, isNull);

      await db
          .update(db.cantierePunches)
          .write(const CantierePunchesCompanion(overruledEnd: Value('12:00')));
      expect((await db.select(db.cantierePunches).get()).single.overruledEnd, '12:00');
    });
  }
}
