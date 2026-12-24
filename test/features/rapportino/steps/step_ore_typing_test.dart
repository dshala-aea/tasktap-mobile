// The "Ore" box used to rewrite itself on every keystroke: the saved value came back as "7.0" while
// the technician was still typing "7,5". These tests type digit by digit, as a phone does.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tasktap_mobile/core/widgets/widgets.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/reports/draft_report_repository.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/features/rapportino/steps/step_ore.dart';
import 'package:tasktap_mobile/presentation/providers/report_editor_providers.dart';

const _reportId = 'draft-1';

Finder _box(String label) => find.descendant(
  of: find.byWidgetPredicate((w) => w is AppTextField && w.label == label),
  matching: find.byType(EditableText),
);

String _text(WidgetTester tester, String label, [int index = 0]) =>
    tester.widget<EditableText>(_box(label).at(index)).controller.text;

void main() {
  late AppDatabase db;
  late ProviderContainer container;

  // Flutter 3.47's semantics tree asserts on this screen; these tests assert no semantics.
  void testTyping(String name, WidgetTesterCallback body) =>
      testWidgets(name, body, semanticsEnabled: false);

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() async => db.close());

  Future<void> pump(WidgetTester tester, List<StaffRow> rows) async {
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        reportEditorProvider(_reportId).overrideWith(
          (ref) => ReportEditorNotifier(
            initialState: ReportEditorState(
              reportId: _reportId,
              tenantId: 'tenant-1',
              insertedUserId: 'user-1',
              staffRows: rows,
            ),
            repo: DraftReportRepository(db),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: StepOre(reportId: _reportId)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  StaffRow saved() => container.read(reportEditorProvider(_reportId)).staffRows.first;

  Future<void> type(WidgetTester tester, String label, String text) async {
    await tester.enterText(_box(label).first, text);
    await tester.pumpAndSettle();
  }

  const empty = StaffRow(id: 'staff-1', userId: 'user-1');

  testTyping('typing 10 one digit at a time stays 10', (tester) async {
    await pump(tester, const [empty]);
    await type(tester, 'Ore', '1');
    expect(_text(tester, 'Ore'), '1');
    await type(tester, 'Ore', '10');
    expect(_text(tester, 'Ore'), '10');
    expect(saved().hoursWorked, 10);
  });

  testTyping('typing 7,5 with a comma is kept as typed', (tester) async {
    await pump(tester, const [empty]);
    for (final step in ['7', '7,', '7,5']) {
      await type(tester, 'Ore', step);
      expect(_text(tester, 'Ore'), step);
    }
    expect(saved().hoursWorked, 7.5);
  });

  testTyping('a second separator is refused', (tester) async {
    await pump(tester, const [empty]);
    await type(tester, 'Ore', '7,5');
    await type(tester, 'Ore', '7,5,');
    expect(_text(tester, 'Ore'), '7,5');
    expect(saved().hoursWorked, 7.5);
  });

  testTyping('a saved quarter hour is shown with two decimals', (tester) async {
    await pump(tester, const [
      StaffRow(id: 'staff-1', userId: 'user-1', hoursWorked: 0.25, kmTraveled: 12.75),
    ]);
    expect(_text(tester, 'Ore'), '0,25');
    expect(_text(tester, 'Km percorsi'), '12,75');
    expect(find.text('0,25 h'), findsOneWidget);
  });

  testTyping('clearing the field clears the saved hours', (tester) async {
    await pump(tester, const [StaffRow(id: 'staff-1', userId: 'user-1', hoursWorked: 8)]);
    await type(tester, 'Ore', '');
    expect(_text(tester, 'Ore'), '');
    expect(saved().hoursWorked, isNull);
  });

  testTyping('clearing a row that has a start and end saves zero, not the span', (tester) async {
    await pump(tester, [
      StaffRow(
        id: 'staff-1',
        userId: 'user-1',
        hoursWorked: 3,
        startTime: DateTime.utc(2026, 8, 31, 6),
        endTime: DateTime.utc(2026, 8, 31, 14),
      ),
    ]);
    await type(tester, 'Ore', '');
    expect(_text(tester, 'Ore'), '');
    expect(saved().effectiveHours, 0);
  });

  testTyping('removing the first technician does not leave their figures on the next', (
    tester,
  ) async {
    await pump(tester, const [
      StaffRow(id: 'staff-1', userId: 'user-1', hoursWorked: 1, kmTraveled: 11),
      StaffRow(id: 'staff-2', userId: 'user-2', hoursWorked: 2),
    ]);
    await tester.tap(find.byTooltip('Rimuovi').first);
    await tester.pumpAndSettle();
    expect(_text(tester, 'Ore'), '2');
    expect(_text(tester, 'Km percorsi'), '');
  });
}
