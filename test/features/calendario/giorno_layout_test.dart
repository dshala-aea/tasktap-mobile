import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/features/calendario/views/giorno_layout.dart';

void main() {
  test('jobs that do not touch keep the full width on the default 07-21 grid', () {
    final d = layoutDay([(start: 480, end: 540), (start: 600, end: 660)]);
    expect((d.startHour, d.endHour), (7, 21));
    expect(d.slots.map((s) => (s.column, s.columns)), [(0, 1), (0, 1)]);
    expect(d.maxColumns, 1);
  });

  test('concurrent jobs share the width, and a free column is reused', () {
    final d = layoutDay([
      (start: 480, end: 600),
      (start: 510, end: 540),
      (start: 570, end: 660),
    ]);
    expect(d.slots.map((s) => (s.column, s.columns)), [(0, 2), (1, 2), (1, 2)]);
  });

  test('a short job floored to 44dp does not cover the job right after it', () {
    final d = layoutDay([(start: 480, end: 495), (start: 495, end: 555)]);
    expect(d.slots[0].height, kMinBlockHeight);
    expect(d.slots.map((s) => s.column), [0, 1]);
  });

  test('the grid extends to the earliest and latest job', () {
    final d = layoutDay([(start: 330, end: 390), (start: 1290, end: 1350)]);
    expect((d.startHour, d.endHour), (5, 23));
    expect(d.slots[0].top, 0.5 * kHourHeight);
  });

  test('a job at the very end of the day, or with no duration, still fits', () {
    final d = layoutDay([(start: 1430, end: 0)]);
    expect(d.endHour, 24);
    expect(d.height, greaterThanOrEqualTo(d.slots[0].top + d.slots[0].height));
  });

  test('a job ending past midnight fills the rest of the day', () {
    final d = layoutDay([(start: 1320, end: 360)]);
    expect((d.endHour, d.slots[0].height), (24, 2 * kHourHeight));
  });
}
