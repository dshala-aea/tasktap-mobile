// dart format width=100
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';

/// Schema 63 -> 64: `draft_reports.confirm_receipt`, the opaque server-issued confirmation receipt
/// for an AI-assisted draft (ADR-0025).
///
/// The receipt is written from Confirm's response and carried on submit, so it must survive an
/// upgrade without being invented. A draft created before this schema has none, which is exactly
/// the ordinary non-AI submit path.
///
/// The `addColumn` is guarded by `PRAGMA table_info` rather than by `from`, like schemas 59-63: the
/// older-schema fixtures in test/ rewind `user_version` on the CURRENT schema, which already
/// declares the column, so an unconditional add would die on `duplicate column name`.
void main() {
  late Directory dir;
  late File file;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    dir = Directory.systemTemp.createTempSync('tasktap_mig64_');
    file = File('${dir.path}/app.sqlite');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<bool> hasColumn(AppDatabase db, String table, String column) async =>
      (await db.customSelect('PRAGMA table_info($table)').get()).any(
        (r) => r.read<String>('name') == column,
      );

  /// A current-schema database holding one report. The value is set so the rewind has a receipt it
  /// could wrongly restore; the migration must read null afterwards, because the column was gone.
  Future<void> seedCurrent() async {
    final db = AppDatabase(NativeDatabase(file));
    await db
        .into(db.draftReports)
        .insert(
          DraftReportsCompanion.insert(
            id: 'report-1',
            tenantId: 't1',
            createdAt: DateTime.utc(2026, 1, 1),
            title: 'Rapportino',
            insertedUserId: 'user-1',
            locationId: 'loc-1',
            confirmReceipt: const Value('receipt-before-upgrade'),
          ),
        );
    await db.close();
  }

  /// Rewinds the file to the shape a real v63 database has: the column does not exist.
  NativeDatabase rewindToV63() => NativeDatabase(
    file,
    setup: (raw) {
      raw.execute('ALTER TABLE draft_reports DROP COLUMN confirm_receipt');
      raw.execute('PRAGMA user_version = 63');
    },
  );

  test('a v63 database gains the column and keeps its report', () async {
    await seedCurrent();

    final db = AppDatabase(rewindToV63());
    addTearDown(db.close);
    final reports = await db.select(db.draftReports).get();

    expect(await hasColumn(db, 'draft_reports', 'confirm_receipt'), isTrue);
    expect(reports, hasLength(1), reason: 'an additive migration drops no row');
    expect(reports.single.title, 'Rapportino');
    expect(reports.single.confirmReceipt, isNull, reason: 'no receipt can be invented on upgrade');
  });

  test('a database that already has the column does not die on a duplicate add', () async {
    await seedCurrent();

    final db = AppDatabase(
      NativeDatabase(file, setup: (raw) => raw.execute('PRAGMA user_version = 63')),
    );
    addTearDown(db.close);
    await db.select(db.draftReports).get();

    expect(await hasColumn(db, 'draft_reports', 'confirm_receipt'), isTrue);
  });

  test('schemaVersion has not gone backwards', () {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(db.schemaVersion, greaterThanOrEqualTo(64));
  });
}
