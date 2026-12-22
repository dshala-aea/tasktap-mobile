// dart format width=100
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';

/// Schema 66 -> 67: durable offline DDT d'ingresso upload outbox (EPIC 25 D-2).
///
/// Additive tables only. The fixture rewinds `user_version` on the CURRENT schema (where the
/// tables already exist), so it pins the idempotent re-create the migration relies on for both a
/// genuine 66 database and a rewound fixture; then it verifies the queued row round-trips with
/// value assertions and that `wipeAllData` clears both tables.
void main() {
  late Directory dir;
  late File file;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    dir = Directory.systemTemp.createTempSync('tasktap_mig67_');
    file = File('${dir.path}/app.sqlite');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('a schema-66 database gains the DDT outbox tables and keeps queued rows', () async {
    final before = AppDatabase(NativeDatabase(file));
    await before
        .into(before.pendingDdtUploads)
        .insert(
          PendingDdtUploadsCompanion.insert(
            id: 'client-1',
            createdAt: DateTime.utc(2026, 12, 20, 9, 30),
            magazzinoId: 'mag-1',
            fornitoreId: const Value('forn-1'),
            numeroDocumento: const Value('123/2026'),
            dataDocumento: const Value('2026-12-20'),
            state: const Value('pendingSync'),
            updatedAt: Value(DateTime.utc(2026, 12, 20, 9, 31)),
          ),
        );
    await before
        .into(before.pendingDdtFiles)
        .insert(
          PendingDdtFilesCompanion.insert(
            id: 'client-1:1',
            uploadId: 'client-1',
            numero: 1,
            localPath: '/tmp/captures/p1.jpg',
            fileName: 'p1.jpg',
            contentType: 'image/jpeg',
            sizeBytes: 2048,
          ),
        );
    await before.customStatement('PRAGMA user_version = 66');
    await before.close();

    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);

    expect(db.schemaVersion, greaterThanOrEqualTo(67));
    final tables = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN "
          "('pending_ddt_uploads', 'pending_ddt_files')",
        )
        .get();
    expect(
      tables.map((r) => r.read<String>('name')).toSet(),
      {'pending_ddt_uploads', 'pending_ddt_files'},
    );

    final upload = (await db.select(db.pendingDdtUploads).get()).single;
    expect(upload.id, 'client-1');
    expect(upload.magazzinoId, 'mag-1');
    expect(upload.fornitoreId, 'forn-1');
    expect(upload.numeroDocumento, '123/2026');
    expect(upload.dataDocumento, '2026-12-20');
    expect(upload.state, 'pendingSync');
    expect(upload.error, isNull);
    expect(upload.serverDdtId, isNull);

    final page = (await db.select(db.pendingDdtFiles).get()).single;
    expect(page.uploadId, 'client-1');
    expect(page.numero, 1);
    expect(page.localPath, '/tmp/captures/p1.jpg');
    expect(page.fileName, 'p1.jpg');
    expect(page.contentType, 'image/jpeg');
    expect(page.sizeBytes, 2048);

    await db.wipeAllData();
    expect(await db.select(db.pendingDdtUploads).get(), isEmpty);
    expect(await db.select(db.pendingDdtFiles).get(), isEmpty);
  });
}
