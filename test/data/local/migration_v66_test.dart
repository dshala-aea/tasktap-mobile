// dart format width=100
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';

/// Schema 65 -> 66: the offline stock mirror (EPIC 25 M0-8).
///
/// Additive table only. The fixture rewinds `user_version` on the CURRENT schema, where the table
/// already exists, so it pins the `IF NOT EXISTS` re-create the migration relies on for both a
/// genuine 65 database and a rewound fixture.
void main() {
  late Directory dir;
  late File file;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    dir = Directory.systemTemp.createTempSync('tasktap_mig66_');
    file = File('${dir.path}/app.sqlite');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('a schema-65 database gains giacenze and keeps existing rows', () async {
    final before = AppDatabase(NativeDatabase(file));
    await before.into(before.giacenze).insert(
          GiacenzeCompanion.insert(
            magazzinoId: 'mag-1',
            materialeId: 'mat-1',
            magazzinoNome: 'Furgone Rossi',
            materialeNome: 'Tassello',
            quantita: 4,
            lastSyncedAt: DateTime.utc(2026, 12, 16, 10),
          ),
        );
    await before.customStatement('PRAGMA user_version = 65');
    await before.close();

    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);

    final rows = await db.select(db.giacenze).get();
    expect(rows, hasLength(1));
    expect(rows.single.quantita, 4);
    expect(rows.single.materialeNome, 'Tassello');
  });
}
