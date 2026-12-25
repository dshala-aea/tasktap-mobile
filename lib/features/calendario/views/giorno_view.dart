// lib/features/calendario/views/giorno_view.dart
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';
import 'package:tasktap_mobile/core/widgets/app_tappable.dart';

import '../../../core/theme/status_colors.dart';
import '../../../data/local/app_database.dart';
import '../../../presentation/providers/schedule_providers.dart';
import '../calendario_providers.dart';
import '../widgets/calendario_empty.dart';
import 'giorno_layout.dart';

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_rack.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';

/// Width reserved for the hour labels column.
const double _kLabelWidth = 48.0;

// Line heights the block can actually afford, matching the font sizes used below. A block is
// absolutely positioned by its time slot, so nothing inside it can shrink: whatever does not fit
// overflows with the yellow-and-black stripes rather than being clipped.
const double _kTitleLineHeight = 15;
const double _kMetaLineHeight = 13;
const double _kBlockPadding = AppSpacing.xs * 2; // vertical padding, both sides

/// Height of an all-day job in the band above the grid.
const double _kAllDayHeight = 56;

/// Narrowest column a colliding job is squeezed to; past that the grid scrolls sideways.
const double _kMinColumnWidth = 88;

/// The customer/site lines a block of [height] can hold, or none.
///
/// A 30-minute job is 44dp tall and a two-hour one 128dp, so these lines are shown only when they
/// fit, and folded onto one line when only one fits — rather than drawn always and clipped. A
/// block too short for even one line still has both in `ScheduleInfoSheet` and in the Lista row.
List<String> _placeLines(
  ScheduleWhere? where,
  double height, {
  required bool withTime,
}) {
  final customer = where?.customerName;
  final address = where?.address;
  final lines = <String>[?customer, ?address];
  if (lines.isEmpty) return const [];

  final budget =
      height -
      _kBlockPadding -
      _kTitleLineHeight -
      (withTime ? _kMetaLineHeight : 0);
  if (budget >= _kMetaLineHeight * lines.length) return lines;
  if (budget >= _kMetaLineHeight) return [lines.join(' · ')];
  return const [];
}

/// Calendario → Giorno view: vertical hour grid with coloured event blocks
/// positioned by timeStartMinutes / timeEndMinutes.
///
/// Tapping an event block with a ticketId triggers [onTapTicket]; otherwise
/// [onTapSchedule] is called to show an info sheet.
class GiornoView extends ConsumerWidget {
  const GiornoView({
    super.key,
    required this.schedules,
    this.onTapTicket,
    this.onTapSchedule,
  });

  final List<Schedule> schedules;
  final void Function(String ticketId)? onTapTicket;
  final void Function(Schedule schedule)? onTapSchedule;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (schedules.isEmpty) {
      return const CalendarioEmpty(
        title: 'Nessun intervento',
        body: 'Non ci sono interventi pianificati per questo giorno.',
      );
    }

    final teamScheduleIds =
        ref.watch(teamAssignedScheduleIdsProvider).value ?? const {};
    // An all-day job's minutes are placeholder bounds: it sits above the grid instead of
    // stretching it and narrowing everything else.
    final allDay = schedules.where((s) => s.allDay).toList();
    final timed = schedules.where((s) => !s.allDay).toList();
    final layout = layoutDay([
      for (final s in timed)
        (start: s.timeStartMinutes, end: s.timeEndMinutes),
    ]);

    Widget block(Schedule s, double height) => _EventBlock(
      schedule: s,
      height: height,
      onTapTicket: onTapTicket,
      onTapSchedule: onTapSchedule,
      isTeam: teamScheduleIds.contains(s.id),
    );

    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(0, AppSpacing.sm, 0, context.navClearance),
      child: Column(
        children: [
          for (final s in allDay)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                _kLabelWidth + 4,
                0,
                12,
                AppSpacing.xs,
              ),
              child: SizedBox(
                height: _kAllDayHeight,
                width: double.infinity,
                child: block(s, _kAllDayHeight),
              ),
            ),
          SizedBox(
            height: layout.height + 8,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── Hour labels ────────────────────────────────────────────
                SizedBox(
                  width: _kLabelWidth,
                  child: Column(
                    children: [
                      for (int h = layout.startHour; h < layout.endHour; h++)
                        SizedBox(
                          height: kHourHeight,
                          child: Align(
                            alignment: Alignment.topRight,
                            child: Padding(
                              padding: const EdgeInsets.only(
                                right: AppSpacing.sm,
                                top: AppSpacing.xs,
                              ),
                              child: Text(
                                '${h.toString().padLeft(2, '0')}:00',
                                style: TextStyle(
                                  fontFamily: 'Archivo',
                                  fontSize: 10,
                                  fontWeight: FontWeight.w500,
                                  color: context.colors.inkMuted,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),

                // ── Hour grid + event blocks ───────────────────────────────
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final width = math.max(
                        constraints.maxWidth,
                        layout.maxColumns * _kMinColumnWidth,
                      );
                      final grid = SizedBox(
                        width: width,
                        height: layout.height,
                        child: Stack(
                          children: [
                            // Grid lines
                            Column(
                              children: [
                                for (
                                  int h = layout.startHour;
                                  h < layout.endHour;
                                  h++
                                )
                                  Container(
                                    height: kHourHeight,
                                    decoration: BoxDecoration(
                                      border: Border(
                                        bottom: BorderSide(
                                          color: context.colors.borderLight,
                                          width: 1,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),

                            // Event blocks
                            for (final (i, s) in timed.indexed)
                              Positioned(
                                top: layout.slots[i].top,
                                height: layout.slots[i].height,
                                left:
                                    width /
                                        layout.slots[i].columns *
                                        layout.slots[i].column +
                                    4,
                                width: width / layout.slots[i].columns - 8,
                                child: block(s, layout.slots[i].height),
                              ),
                          ],
                        ),
                      );
                      if (width <= constraints.maxWidth) return grid;
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: grid,
                      );
                    },
                  ),
                ),

                const SizedBox(width: 8),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EventBlock extends ConsumerWidget {
  const _EventBlock({
    required this.schedule,
    required this.height,
    this.onTapTicket,
    this.onTapSchedule,
    this.isTeam = false,
  });

  final Schedule schedule;
  final double height;
  final void Function(String ticketId)? onTapTicket;
  final void Function(Schedule schedule)? onTapSchedule;

  /// See `_ScheduleListRow.isTeam` in `lista_view.dart` for what this flag means and why it has
  /// no squadra name attached.
  final bool isTeam;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Who the job is for and where it is, resolved from the mirror by the same provider the Lista
    // row and the detail sheet use — no wire field, nothing to fetch, so it works with no signal.
    final where = ref
        .watch(
          scheduleWhereProvider((
            ticketId: schedule.ticketId,
            locationId: schedule.locationId,
          )),
        )
        .value;
    final statusName = scheduleStatusName(schedule.statusId);
    final pair = statusColor(context, statusName);
    final placeLines = _placeLines(where, height, withTime: !schedule.allDay);

    // AppTappable, not GestureDetector + AnimatedContainer: the 200ms colour morph only ran when
    // a job's stato changed under the user, while the missing press feedback was felt on every
    // single tap. Feedback wins the trade.
    return AppTappable(
        onTap: () {
          if (schedule.ticketId != null && onTapTicket != null) {
            onTapTicket!(schedule.ticketId!);
          } else if (onTapSchedule != null) {
            onTapSchedule!(schedule);
          }
        },
        color: pair.background,
        borderRadius: AppRack.insetShape,
        border: Border.all(color: pair.foreground.withAlpha(51), width: 1),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isTeam) ...[
                  Icon(
                    LucideIcons.users,
                    size: 10,
                    color: pair.foreground.withAlpha(204),
                  ),
                  const SizedBox(width: 3),
                ],
                Flexible(
                  child: Text(
                    schedule.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Archivo',
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: pair.foreground,
                    ),
                  ),
                ),
              ],
            ),
            // No height gate on the time: the 44dp floor makes the old `height > 36` test
            // always true, and a block that shows a title without its hours is worth less than
            // the space it saves.
            //
            // An all-day schedule has no meaningful time-of-day, though — its
            // timeStartMinutes/timeEndMinutes are just placeholder bounds used to position the
            // block in this grid, not a real range worth reading back to the user.
            if (!schedule.allDay)
              Text(
                '${formatMinutes(schedule.timeStartMinutes)} – '
                '${formatMinutes(schedule.timeEndMinutes)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: 'Archivo',
                  fontSize: 10,
                  fontWeight: FontWeight.w500,
                  color: pair.foreground.withAlpha(179),
                ),
              ),
            // Customer, then site address — the two things a technician needs before driving off,
            // where the box has the height to show them (see _placeLines).
            for (final line in placeLines)
              Text(
                line,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: 'Archivo',
                  fontSize: 10,
                  fontWeight: FontWeight.w500,
                  color: pair.foreground.withAlpha(179),
                ),
              ),
            // The link icon only ever had room at the bottom of a tall block; once the customer
            // and address are using that space the icon would be the line that overflows.
            if (placeLines.isEmpty && schedule.ticketId != null && height > 52)
              Icon(
                LucideIcons.link,
                size: 10,
                color: pair.foreground.withAlpha(153),
              ),
          ],
        ),
    );
  }
}
