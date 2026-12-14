// dart format width=100
import 'dart:convert';

import '../../../data/local/app_database.dart';

/// Read-only view of the additive crew contract for one schedule (Plan C slice 2).
///
/// Pure on purpose: the detail screen renders what this returns, and the null/empty distinction
/// (`plannedUserIds == null` means "no frozen plan", `[]` means "materialised with nobody") is
/// easy to break in widget code. Unknown problem codes and substitution states are carried
/// through as themselves, never dropped.
class CrewView {
  const CrewView({
    required this.showPlannedBadge,
    required this.plannedOnlyUserIds,
    required this.effectiveOnlyUserIds,
    required this.problemLabels,
    required this.substitutions,
    required this.hasContent,
  });

  final bool showPlannedBadge;
  final List<String> plannedOnlyUserIds;
  final List<String> effectiveOnlyUserIds;
  final List<String> problemLabels;
  final List<CrewSubstitutionViewRow> substitutions;
  final bool hasContent;

  static const empty = CrewView(
    showPlannedBadge: false,
    plannedOnlyUserIds: [],
    effectiveOnlyUserIds: [],
    problemLabels: [],
    substitutions: [],
    hasContent: false,
  );
}

class CrewSubstitutionViewRow {
  const CrewSubstitutionViewRow({
    required this.originalUserId,
    required this.replacementUserId,
    required this.effectiveState,
    required this.blockedReason,
  });

  final String originalUserId;
  final String replacementUserId;
  final String effectiveState;
  final String? blockedReason;
}

const _problemLabels = {
  'lead_absent': 'Responsabile assente',
  'day_unstaffed': 'Giornata scoperta',
  'planned_team_unfilled': 'Squadra senza membri',
  'substitution_blocked': 'Sostituzione bloccata',
  'substitution_orphaned': 'Sostituzione orfana',
  'substitution_review_required': 'Sostituzione da rivedere',
  'multiple_active_substitutions': 'Sostituzioni multiple',
  'duplicate_effective_user': 'Doppia assegnazione',
};

List<String> _decodeStrings(String? json) {
  if (json == null || json.isEmpty) return const [];
  try {
    final raw = jsonDecode(json);
    if (raw is! List) return const [];
    return raw.whereType<String>().toList(growable: false);
  } catch (_) {
    // A malformed mirror must not take the detail screen down with it.
    return const [];
  }
}

/// `null` when the column is null (legacy-live), `[]` when it literally says `[]`.
List<String>? _decodeNullableStrings(String? json) {
  if (json == null) return null;
  return _decodeStrings(json);
}

List<Map<String, dynamic>> _decodeMaps(String? json) {
  if (json == null || json.isEmpty) return const [];
  try {
    final raw = jsonDecode(json);
    if (raw is! List) return const [];
    return raw.whereType<Map<String, dynamic>>().toList(growable: false);
  } catch (_) {
    return const [];
  }
}

/// Derives the display model from the mirrored schedule row plus its assignees.
CrewView deriveCrewView({
  required Schedule schedule,
  required List<ScheduleAssignee> assignees,
}) {
  final planned = _decodeNullableStrings(schedule.plannedUserIdsJson);
  final showBadge = schedule.crewModel == 'materialised';

  final effective = assignees
      .where((a) => a.isEffective)
      .map((a) => a.userId)
      .toSet();
  final plannedSet = planned?.toSet() ?? const <String>{};

  final plannedOnly = planned == null
      ? const <String>[]
      : planned.where((id) => !effective.contains(id)).toList(growable: false);
  final effectiveOnly = planned == null
      ? const <String>[]
      : effective.where((id) => !plannedSet.contains(id)).toList(growable: false);

  final problems = <String>[
    for (final code in _decodeStrings(schedule.crewProblemsJson))
      _problemLabels[code] ?? code,
  ];

  final substitutions = _decodeMaps(schedule.substitutionsJson)
      .map(
        (json) => CrewSubstitutionViewRow(
          originalUserId: json['originalUserId'] as String? ?? '',
          replacementUserId: json['replacementUserId'] as String? ?? '',
          effectiveState: json['effectiveState'] as String? ?? 'inactive',
          blockedReason: json['blockedReason'] as String?,
        ),
      )
      .where((row) => row.originalUserId.isNotEmpty && row.replacementUserId.isNotEmpty)
      .toList(growable: false);

  final hasContent =
      showBadge || planned != null || problems.isNotEmpty || substitutions.isNotEmpty;

  if (!hasContent) return CrewView.empty;

  return CrewView(
    showPlannedBadge: showBadge,
    plannedOnlyUserIds: plannedOnly,
    effectiveOnlyUserIds: effectiveOnly,
    problemLabels: problems,
    substitutions: substitutions,
    hasContent: true,
  );
}
