// One-tap removals on the report can be taken back: the saved rows return exactly as they were.

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tasktap_mobile/core/widgets/compartment_sheet.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/reports/draft_report_repository.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/features/rapportino/steps/step_ore.dart';
import 'package:tasktap_mobile/presentation/providers/report_editor_providers.dart';

const _reportId = 'draft-1';

void main() {
  late AppDatabase db;
  late ReportEditorNotifier editor;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    editor = ReportEditorNotifier(
      initialState: const ReportEditorState(
        reportId: _reportId,
        tenantId: 'tenant-1',
        insertedUserId: 'user-1',
      ),
      repo: DraftReportRepository(db),
    );
  });
  tearDown(() async => db.close());

  Future<void> seedTechnician() async {
    await editor.addStaff(
      const StaffRow(id: 'staff-1', userId: 'user-1', displayName: 'Mario', hoursWorked: 1),
    );
    await DraftReportRepository(db).upsertSegments([
      ReportStaffSegmentsCompanion.insert(
        id: 'seg-1',
        tenantId: 'tenant-1',
        createdAt: DateTime.utc(2026, 8, 31),
        reportId: _reportId,
        userId: 'user-1',
        startUtc: DateTime.utc(2026, 8, 31, 6),
        endUtc: DateTime.utc(2026, 8, 31, 7),
        clientId: const Value('claimed-by-another-device'),
      ),
    ]);
  }

  test('a technician comes back with their timer intervals untouched', () async {
    await seedTechnician();
    final repo = DraftReportRepository(db);
    final before = (await repo.getStaff(_reportId), await repo.getSegments(_reportId));

    final undo = await editor.removeStaff('staff-1');
    expect(await repo.getStaff(_reportId), isEmpty);
    await undo();

    expect(await repo.getStaff(_reportId), before.$1);
    expect(await repo.getSegments(_reportId), before.$2);
    expect(editor.state.staffRows.single.displayName, 'Mario');
  });

  test('undo does not add a person who was added again', () async {
    await editor.addStaff(const StaffRow(id: 'srv-1', userId: 'user-1', hoursWorked: 4));
    final undo = await editor.removeStaff('srv-1');
    await editor.addStaff(const StaffRow(id: 'staff-user-1', userId: 'user-1'));
    await undo();

    expect(editor.state.staffRows.map((r) => r.id), ['staff-user-1']);
    expect(await DraftReportRepository(db).getStaff(_reportId), hasLength(1));
  });

  test('a material comes back in its place', () async {
    for (final id in ['m1', 'm2', 'm3']) {
      await editor.addMateriale(
        MaterialeRow(id: id, reportId: _reportId, freeTextName: id, quantity: 2),
      );
    }
    final undo = await editor.removeMateriale('m2');
    await undo();

    expect(editor.state.materialeRows.map((m) => m.id), ['m1', 'm2', 'm3']);
    expect(await DraftReportRepository(db).getMateriali(_reportId), hasLength(3));
  });

  test('a photo comes back without being queued for upload a second time', () async {
    await editor.addAllegato(
      const AllegatoRow(
        id: 'a1',
        localPath: '/tmp/b2-undo.jpg',
        fileName: 'b2-undo.jpg',
        contentType: 'image/jpeg',
        sizeBytes: 1,
      ),
    );
    await (db.update(db.reportAllegati)..where((a) => a.id.equals('a1'))).write(
      const ReportAllegatiCompanion(isPendingUpload: Value(false)),
    );

    final undo = await editor.removeAllegato('a1');
    await undo();

    final saved = await DraftReportRepository(db).getAllegati(_reportId);
    expect(saved.single.isPendingUpload, isFalse);
    expect(editor.state.allegatoRows.single.id, 'a1');
  });

  testWidgets('Annulla on the toast is reachable above the sheet and restores the row', (
    tester,
  ) async {
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        reportEditorProvider(_reportId).overrideWith((ref) => editor),
      ],
    );
    addTearDown(container.dispose);
    // Drift needs a real event loop for this write; the widget tester's clock is fake.
    await tester.runAsync(
      () => editor.addStaff(
        const StaffRow(id: 'staff-1', userId: 'user-1', displayName: 'Mario', hoursWorked: 3),
      ),
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openCompartmentSheet(
                  context,
                  label: 'Ore',
                  content: const StepOre(reportId: _reportId),
                ),
                child: const Text('apri'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('apri'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Rimuovi'));
    await tester.pumpAndSettle();
    expect(find.text('Tecnico rimosso'), findsOneWidget);

    await tester.tap(find.text('Annulla'));
    await tester.pumpAndSettle();

    expect(editor.state.staffRows.single.hoursWorked, 3);
    expect(find.text('Mario'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }, semanticsEnabled: false);
}
