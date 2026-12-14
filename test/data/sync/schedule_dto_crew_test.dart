import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/sync/sync_dto.dart';

/// The additive crew read contract (API PR #335) as the sync DTO reads it. Everything is
/// optional, and `plannedUserIds` is tri-state: null means no frozen plan, [] means a
/// materialised plan with nobody on it. Collapsing the two would make an empty team look like a
/// server that predates the contract.
void main() {
  Map<String, dynamic> json({Map<String, dynamic> extra = const {}}) => {
        'id': 's1',
        'tenantId': 'tenant1',
        'createdAt': '2026-12-14T00:00:00Z',
        'activityDate': '2026-12-14T00:00:00Z',
        'timeStart': '08:00:00',
        'timeEnd': '17:00:00',
        'userId': 'u1',
        'statusId': 1,
        'locationId': 'loc-1',
        'allDay': false,
        'title': 'Cantiere',
        'description': '',
        ...extra,
      };

  test('an older server reads as legacy-live with no frozen plan', () {
    final dto = ScheduleDto.fromJson(json());
    expect(dto.crewModel, isNull);
    expect(dto.plannedUserIds, isNull);
    expect(dto.squadraIds, isEmpty);
    expect(dto.crewProblems, isEmpty);
    expect(dto.crewVersion, isNull);
  });

  test('null and [] plannedUserIds stay distinct', () {
    expect(ScheduleDto.fromJson(json(extra: {'plannedUserIds': null})).plannedUserIds, isNull);
    expect(ScheduleDto.fromJson(json(extra: {'plannedUserIds': <String>[]})).plannedUserIds,
        isEmpty);
    expect(
      ScheduleDto.fromJson(json(extra: {'plannedUserIds': ['u1', 'u2']})).plannedUserIds,
      ['u1', 'u2'],
    );
  });

  test('parses the plan, problems, substitutions and version', () {
    final dto = ScheduleDto.fromJson(json(extra: {
      'crewModel': 'materialised',
      'squadraIds': ['sq-1', 'sq-2'],
      'crewProblems': ['lead_absent', 'future_code'],
      'crewVersion': 7,
      'crewUpdatedAt': '2026-12-14T10:00:00Z',
      'plannedLeadUserId': 'u1',
      'materialisedAt': '2026-12-01T08:00:00Z',
      'substitutions': [
        {'id': 'sub-1', 'originalUserId': 'u1', 'replacementUserId': 'u2',
         'status': 'active', 'effectiveState': 'blocked', 'blockedReason': 'replacement_unavailable'},
      ],
    }));
    expect(dto.crewModel, 'materialised');
    expect(dto.squadraIds, ['sq-1', 'sq-2']);
    expect(dto.crewProblems, ['lead_absent', 'future_code']);
    expect(dto.crewVersion, 7);
    expect(dto.materialisedAt, isNotNull);
    expect(dto.substitutions.single['effectiveState'], 'blocked');
  });

  test('assignee provenance parses, and an older server reads no sources', () {
    final old = ScheduleDto.fromJson(json(extra: {
      'assignees': [
        {'userId': 'u1', 'isDirect': true},
      ],
    }));
    expect(old.assignees.single.sources, isEmpty);
    expect(old.assignees.single.isPlanned, isFalse);
    expect(old.assignees.single.isEffective, isFalse);

    final dto = ScheduleDto.fromJson(json(extra: {
      'assignees': [
        {
          'userId': 'u1', 'isDirect': true, 'isPlanned': true, 'isEffective': true,
          'substitutionId': 'sub-1',
          'sources': [
            {'intentId': 'i1', 'type': 'Direct', 'squadraId': null, 'squadraName': null},
            {'intentId': 'i2', 'type': 'Squadra', 'squadraId': 'sq-1', 'squadraName': 'Nord'},
          ],
        },
      ],
    }));
    final a = dto.assignees.single;
    expect(a.isPlanned, isTrue);
    expect(a.isEffective, isTrue);
    expect(a.substitutionId, 'sub-1');
    expect(a.sources.map((s) => s.intentId), ['i1', 'i2']);
    expect(a.sources.last.squadraName, 'Nord');
  });
}
