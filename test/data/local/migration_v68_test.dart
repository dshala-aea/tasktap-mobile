// dart format width=100
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';

/// Schema 67 -> 68: `cantiere_punches.work_log_id`, the server's id of the visit a clock-out ends.
void main() {
  late Directory dir;
  late File file;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    dir = Directory.systemTemp.createTempSync('tasktap_mig68_');
    file = File('${dir.path}/app.sqlite');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  for (final columnMissing in [true, false]) {
    test('a queued clock-out survives and can be given a name '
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
              raw.execute('ALTER TABLE cantiere_punches DROP COLUMN work_log_id');
            }
            raw.execute('PRAGMA user_version = 67');
          },
        ),
      );
      addTearDown(db.close);

      final row = (await db.select(db.cantierePunches).get()).single;
      expect(row.eventTime.toUtc(), tapped);
      expect(row.isPendingSync, isTrue);
      expect(row.workLogId, isNull);

      await db
          .update(db.cantierePunches)
          .write(const CantierePunchesCompanion(workLogId: Value('w1')));
      expect((await db.select(db.cantierePunches).get()).single.workLogId, 'w1');
    });
  }
}
