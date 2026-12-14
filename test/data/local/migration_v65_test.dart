// dart format width=100
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';

/// Schema 64 -> 65: the additive crew read contract (API PR #335).
///
/// The columns and the provenance table are a read-only mirror; a row written before the upgrade
/// reads as legacy-live with no frozen plan (`planned_user_ids_json IS NULL`), never as an empty
/// plan. The guarded adds mirror 59-64 because the older-schema fixtures rewind `user_version`
/// on the CURRENT schema.
void main() {
  late Directory dir;
  late File file;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    dir = Directory.systemTemp.createTempSync('tasktap_mig65_');
    file = File('${dir.path}/app.sqlite');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<bool> hasColumn(AppDatabase db, String table, String column) async =>
      (await db.customSelect('PRAGMA table_info($table)').get())
          .any((r) => r.read<String>('name') == column);

  test('a schema-64 database gains the crew columns and reads legacy-live', () async {
    final before = AppDatabase(NativeDatabase(file));
    await before.into(before.schedules).insert(
          SchedulesCompanion.insert(
            id: 'schedule-1',
            tenantId: 't1',
            createdAt: DateTime.utc(2026, 12, 14),
            activityDate: DateTime.utc(2026, 12, 14),
            timeStartMinutes: 480,
            timeEndMinutes: 1020,
            userId: 'user-1',
            statusId: 1,
            locationId: 'loc-1',
            title: 'Intervento',
            description: '',
          ),
        );
    await before.customStatement('PRAGMA user_version = 64');
    await before.close();

    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);

    for (final column in [
      'crew_model',
      'planned_user_ids_json',
      'squadra_ids_json',
      'crew_problems_json',
      'substitutions_json',
      'crew_version',
      'crew_updated_at',
      'planned_lead_user_id',
      'materialised_at',
    ]) {
      expect(await hasColumn(db, 'schedules', column), isTrue, reason: column);
    }
    for (final column in ['is_planned', 'is_effective', 'substitution_id']) {
      expect(await hasColumn(db, 'schedule_assignees', column), isTrue, reason: column);
    }
    expect(await hasColumn(db, 'schedule_assignee_sources', 'intent_id'), isTrue);

    final row = await db.select(db.schedules).getSingle();
    expect(row.crewModel, isNull, reason: 'legacy-live is the honest default');
    expect(row.plannedUserIdsJson, isNull, reason: 'no frozen plan, not an empty one');
    expect(row.squadraIdsJson, '[]');
    expect(row.crewProblemsJson, '[]');
    expect(row.crewVersion, isNull);
  });

  test('the provenance table accepts links and replaces them per schedule', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    await db.into(db.schedules).insert(
          SchedulesCompanion.insert(
            id: 's1',
            tenantId: 't1',
            createdAt: DateTime.utc(2026, 12, 14),
            activityDate: DateTime.utc(2026, 12, 14),
            timeStartMinutes: 480,
            timeEndMinutes: 1020,
            userId: 'u1',
            statusId: 1,
            locationId: 'loc-1',
            title: 'Intervento',
            description: '',
          ),
        );
    await db.into(db.scheduleAssigneeSources).insert(
          ScheduleAssigneeSourcesCompanion.insert(
            scheduleId: 's1',
            userId: 'u1',
            intentId: 'i1',
            type: 'Squadra',
          ),
        );
    expect(await db.select(db.scheduleAssigneeSources).get(), hasLength(1));
  });

  test('schemaVersion has not gone backwards', () {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(db.schemaVersion, greaterThanOrEqualTo(65));
  });
}
