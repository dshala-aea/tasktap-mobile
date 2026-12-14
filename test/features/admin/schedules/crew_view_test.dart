import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/features/admin/schedules/crew_view.dart';

/// The read-only crew view of one schedule (Plan C slice 2): tri-state planned ids, problem
/// labels and substitution rows as the mirrored columns carry them.
void main() {
  late AppDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  Future<Schedule> seedSchedule({
    String? crewModel,
    String? plannedUserIdsJson,
    String? crewProblemsJson = '[]',
    String? substitutionsJson = '[]',
  }) async {
    await db.into(db.schedules).insert(
          SchedulesCompanion.insert(
            id: 's1',
            tenantId: 't1',
            createdAt: DateTime.utc(2026, 12, 14),
            activityDate: DateTime.utc(2026, 12, 14),
            timeStartMinutes: 480,
            timeEndMinutes: 1020,
            userId: 'u0',
            statusId: 1,
            locationId: 'loc-1',
            title: 'Intervento',
            description: '',
            crewModel: Value(crewModel),
            plannedUserIdsJson: Value(plannedUserIdsJson),
            crewProblemsJson: Value(crewProblemsJson ?? '[]'),
            substitutionsJson: Value(substitutionsJson ?? '[]'),
          ),
        );
    return db.select(db.schedules).getSingle();
  }

  Future<void> seedAssignee(String userId, {bool effective = false, bool planned = false}) async {
    await db.into(db.scheduleAssignees).insert(
          ScheduleAssigneesCompanion.insert(
            scheduleId: 's1',
            userId: userId,
            isPlanned: Value(planned),
            isEffective: Value(effective),
          ),
        );
  }

  test('an older mirror derives to nothing', () async {
    final schedule = await seedSchedule();
    final view = deriveCrewView(schedule: schedule, assignees: const []);
    expect(view.hasContent, isFalse);
  });

  test('a materialised zero-member plan is content, with no diff rows', () async {
    final schedule = await seedSchedule(crewModel: 'materialised', plannedUserIdsJson: '[]');
    final view = deriveCrewView(schedule: schedule, assignees: []);
    expect(view.hasContent, isTrue);
    expect(view.showPlannedBadge, isTrue);
    expect(view.plannedOnlyUserIds, isEmpty);
    expect(view.effectiveOnlyUserIds, isEmpty);
  });

  test('null planned ids is legacy-live, not an empty plan', () async {
    final schedule = await seedSchedule(crewModel: 'legacy-live');
    final view = deriveCrewView(schedule: schedule, assignees: []);
    expect(view.showPlannedBadge, isFalse);
    expect(view.hasContent, isFalse);
  });

  test('diffs planned against effective and labels problems', () async {
    final schedule = await seedSchedule(
      crewModel: 'materialised',
      plannedUserIdsJson: '["u1","u2"]',
      crewProblemsJson: '["lead_absent","future_code"]',
    );
    await seedAssignee('u2', effective: true, planned: true);
    await seedAssignee('u3', effective: true);
    final rows = await db.select(db.scheduleAssignees).get();
    final view = deriveCrewView(schedule: schedule, assignees: rows);
    expect(view.plannedOnlyUserIds, ['u1']);
    expect(view.effectiveOnlyUserIds, ['u3']);
    expect(view.problemLabels, ['Responsabile assente', 'future_code']);
  });

  test('a blocked substitution is carried as blocked; malformed json is ignored', () async {
    final schedule = await seedSchedule(
      crewModel: 'materialised',
      plannedUserIdsJson: '["u1"]',
      crewProblemsJson: 'not json',
      substitutionsJson:
          '[{"originalUserId":"u1","replacementUserId":"u2","effectiveState":"blocked","blockedReason":"replacement_unavailable"}]',
    );
    final view = deriveCrewView(schedule: schedule, assignees: []);
    expect(view.problemLabels, isEmpty);
    expect(view.substitutions.single.effectiveState, 'blocked');
    expect(view.substitutions.single.blockedReason, 'replacement_unavailable');
  });
}
