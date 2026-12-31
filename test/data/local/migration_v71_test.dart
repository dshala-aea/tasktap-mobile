// dart format width=100
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';

/// Schema 70 -> 71: `conversioni_locali`, and on `report_materiali` the unit-conversion marker.
/// A rapportino queued before the update must stay exactly what it was: rows that do not convert.
void main() {
  late Directory dir;
  late File file;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    dir = Directory.systemTemp.createTempSync('tasktap_mig71_');
    file = File('${dir.path}/app.sqlite');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  for (final oldShape in [true, false]) {
    test('a queued rapportino survives and its rows are not converting '
        '(old table shape: $oldShape)', () async {
      final before = AppDatabase(NativeDatabase(file));
      await before
          .into(before.draftReports)
          .insert(
            DraftReportsCompanion.insert(
              id: 'r1',
              tenantId: 't1',
              createdAt: DateTime.utc(2026, 12, 30),
              title: 'Coda',
              insertedUserId: 'u1',
              locationId: 'l1',
              submissionState: const Value('readyToSubmit'),
              idempotencyKey: const Value('k1'),
            ),
          );
      await before
          .into(before.reportMateriali)
          .insert(
            ReportMaterialiCompanion.insert(
              id: 'm1',
              tenantId: 't1',
              createdAt: DateTime.utc(2026, 12, 30),
              reportId: 'r1',
              materialeId: const Value('art-1'),
              quantity: 2,
              unitOfMeasure: const Value('box'),
              unitPrice: const Value(3.5),
              magazzinoId: const Value('mag-1'),
            ),
          );
      await before.close();

      final db = AppDatabase(
        NativeDatabase(
          file,
          setup: (raw) {
            // The rewind happens once: after the upgrade the version is 71 again.
            if (raw.select('PRAGMA user_version').first.values.first != 71) return;
            if (oldShape) {
              raw.execute('DROP TABLE conversioni_locali');
              raw.execute('ALTER TABLE report_materiali DROP COLUMN converti_unita');
              raw.execute('ALTER TABLE report_materiali DROP COLUMN fattore_mostrato');
              raw.execute('ALTER TABLE report_materiali DROP COLUMN fattore_conversione');
            }
            raw.execute('PRAGMA user_version = 70');
          },
        ),
      );
      addTearDown(db.close);

      final row = (await db.select(db.reportMateriali).get()).single;
      expect(row.quantity, 2);
      expect(row.unitOfMeasure, 'box');
      expect(row.unitPrice, 3.5);
      expect(row.magazzinoId, 'mag-1');
      expect(row.convertiUnita, isFalse);
      expect(row.fattoreMostrato, isNull);
      expect(row.fattoreConversione, isNull);

      final draft = (await db.select(db.draftReports).get()).single;
      expect(draft.submissionState, 'readyToSubmit');
      expect(draft.idempotencyKey, 'k1');

      expect(await db.select(db.conversioniLocali).get(), isEmpty);
      await db
          .into(db.conversioniLocali)
          .insert(
            ConversioniLocaliCompanion.insert(materialeId: 'art-1', unita: 'box', fattore: 100),
          );
      expect((await db.select(db.conversioniLocali).get()).single.fattore, 100);
    });
  }
}
