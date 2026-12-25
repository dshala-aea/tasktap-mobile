import 'dart:math' as math;

/// Height in logical pixels for one hour row of the day grid.
const double kHourHeight = 64.0;

/// 44dp floor: at 64dp/hour a half-hour job paints 32dp, under the minimum target for a gloved
/// thumb.
const double kMinBlockHeight = 44.0;

/// Where one timed job goes: its vertical extent, and its column among the jobs it collides with.
typedef DaySlot = ({double top, double height, int column, int columns});

class DayLayout {
  const DayLayout({
    required this.startHour,
    required this.endHour,
    required this.height,
    required this.maxColumns,
    required this.slots,
  });

  final int startHour;
  final int endHour;

  /// Height of the grid, never less than the bottom of the lowest block.
  final double height;
  final int maxColumns;

  /// One per input job, in input order.
  final List<DaySlot> slots;
}

/// Lays out one day's timed jobs (minutes since midnight): 07:00–21:00, widened to whole hours
/// when a job falls outside, with colliding jobs side by side.
///
/// Collisions are judged on what is painted, floor included: a 15-minute job is drawn
/// [kMinBlockHeight] tall and would otherwise cover the job that follows it.
DayLayout layoutDay(List<({int start, int end})> input) {
  // A job ending past midnight runs to the end of this day.
  final jobs = [
    for (final j in input) (start: j.start, end: j.end < j.start ? 24 * 60 : j.end),
  ];
  var startHour = 7;
  var endHour = 21;
  for (final j in jobs) {
    startHour = math.min(startHour, j.start ~/ 60);
    endHour = math.max(endHour, (math.max(j.start, j.end) / 60).ceil());
  }
  startHour = math.max(startHour, 0);
  endHour = math.min(endHour, 24);

  final tops = [for (final j in jobs) (j.start / 60 - startHour) * kHourHeight];
  final heights = [
    for (final j in jobs)
      math.max((j.end - j.start) / 60 * kHourHeight, kMinBlockHeight),
  ];
  final order = [for (var i = 0; i < jobs.length; i++) i]
    ..sort((a, b) => tops[a].compareTo(tops[b]));

  final columns = List.filled(jobs.length, 0);
  final counts = List.filled(jobs.length, 1);
  var cluster = <int>[];
  var columnBottoms = <double>[];
  var maxColumns = 1;
  void closeCluster() {
    for (final i in cluster) {
      counts[i] = columnBottoms.length;
    }
    maxColumns = math.max(maxColumns, columnBottoms.length);
    cluster = [];
    columnBottoms = [];
  }

  // Half a pixel of slack: back-to-back times must not collide over rounding.
  bool clear(double bottom, double top) => bottom <= top + 0.5;

  for (final i in order) {
    if (columnBottoms.every((b) => clear(b, tops[i]))) closeCluster();
    var c = columnBottoms.indexWhere((b) => clear(b, tops[i]));
    if (c < 0) {
      c = columnBottoms.length;
      columnBottoms.add(0);
    }
    columnBottoms[c] = tops[i] + heights[i];
    columns[i] = c;
    cluster.add(i);
  }
  closeCluster();

  var height = (endHour - startHour) * kHourHeight;
  for (var i = 0; i < jobs.length; i++) {
    height = math.max(height, tops[i] + heights[i]);
  }

  return DayLayout(
    startHour: startHour,
    endHour: endHour,
    height: height,
    maxColumns: maxColumns,
    slots: [
      for (var i = 0; i < jobs.length; i++)
        (
          top: tops[i],
          height: heights[i],
          column: columns[i],
          columns: counts[i],
        ),
    ],
  );
}
