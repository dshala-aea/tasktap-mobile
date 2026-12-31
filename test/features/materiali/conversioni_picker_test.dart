// dart format width=100
// The picker and the saved row show what a secondary unit converts to, and only then does the row
// say a factor was shown.

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/data/ai/ai_api_client.dart';
import 'package:tasktap_mobile/data/api/dio_client.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/reports/draft_report_repository.dart';
import 'package:tasktap_mobile/data/reports/import_server_report.dart';
import 'package:tasktap_mobile/data/reports/server_report_api_client.dart';
import 'package:tasktap_mobile/data/reports/server_report_dto.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_freshness_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/features/materiali/materiale_picker_dialog.dart';
import 'package:tasktap_mobile/features/rapportino/ai_report/ai_review_step.dart';
import 'package:tasktap_mobile/features/rapportino/steps/step_materiali_fold.dart';
import 'package:tasktap_mobile/presentation/providers/report_editor_providers.dart';

import '../../data/reports/server_report_dto_test.dart' show backendFixture;

class MockDio extends Mock implements Dio {}

const _rid = 'r1';
const _serverRid = '11111111-1111-1111-1111-111111111111';

/// A report on the server holding one row: 2 box, stored with [fattore].
class _Server extends ServerReportApiClient {
  _Server(this.fattore) : super(Dio());
  final num fattore;

  @override
  Future<ServerReportDto> fetchReport(String id) async => ServerReportDto.fromJson({
    ...backendFixture(),
    'materiali': [
      {'materialeId': 'mat-1', 'quantity': 2, 'unitOfMeasure': 'box', 'fattoreConversione': fattore},
    ],
  });
}

void main() {
  late AppDatabase db;
  late MockDio dio;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase(NativeDatabase.memory());
    dio = MockDio();
    await db
        .into(db.materiali)
        .insert(
          MaterialiCompanion.insert(
            id: 'mat-1',
            tenantId: 't1',
            createdAt: DateTime.utc(2026, 1, 1),
            code: 'ART-1',
            name: 'Vite',
            unitOfMeasure: const Value('pz'),
          ),
        );
    await db
        .into(db.conversioniLocali)
        .insert(ConversioniLocaliCompanion.insert(materialeId: 'mat-1', unita: 'box', fattore: 100));
    await db.batch(
      (b) => b.insertAll(db.unitaMisuraLocali, [
        UnitaMisuraLocaliCompanion.insert(codice: 'kg', descrizione: 'Chili', ordine: 0),
        UnitaMisuraLocaliCompanion.insert(codice: 'pz', descrizione: 'Pezzi', ordine: 1),
        UnitaMisuraLocaliCompanion.insert(codice: 'box', descrizione: 'Scatole', ordine: 2),
      ]),
    );
  });

  tearDown(() => db.close());

  List<Object> overrides() => [
    appDatabaseProvider.overrideWithValue(db),
    dioProvider.overrideWithValue(dio),
    isOnlineProvider.overrideWithValue(false),
    hasSyncedAtLeastOnceProvider.overrideWith((ref) => Stream.value(true)),
  ];

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  Future<List<MaterialePickerResult>> openPicker(WidgetTester tester) async {
    final results = <MaterialePickerResult>[];
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [...overrides().cast()],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    final r = await showMaterialePickerDialog(
                      context,
                      showSource: false,
                      showFabbisognoSuggestions: false,
                    );
                    if (r != null) results.add(r);
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextFormField).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Vite'));
    await tester.pumpAndSettle();
    return results;
  }

  Future<void> pickUnit(WidgetTester tester, String label) async {
    final dropdown = find.byType(DropdownButtonFormField<String?>);
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  Future<void> add(WidgetTester tester) async {
    await tester.tap(find.text('Aggiungi'));
    await tester.pumpAndSettle();
  }

  testWidgets('picker shows 2 box = 200 pz and marks the row', (tester) async {
    final results = await openPicker(tester);
    await tester.enterText(find.byKey(const Key('materiale-qty-field')), '2');
    await pickUnit(tester, 'box (= 100 pz)');

    expect(find.text('2 box = 200 pz'), findsOneWidget);
    await add(tester);

    expect(results.single.unitOfMeasure, 'box');
    expect(results.single.convertiUnita, isTrue);
    expect(results.single.fattoreMostrato, 100);
    await unmount(tester);
  });

  testWidgets('the article\'s own unit shows no conversion and no shown factor', (tester) async {
    final results = await openPicker(tester);

    expect(find.textContaining(' = '), findsNothing);
    await add(tester);

    expect(results.single.unitOfMeasure, 'pz');
    expect(results.single.convertiUnita, isTrue);
    expect(results.single.fattoreMostrato, isNull);
    await unmount(tester);
  });

  testWidgets('a company unit without a conversion stays selectable and shows nothing', (
    tester,
  ) async {
    final results = await openPicker(tester);
    await pickUnit(tester, 'kg');

    expect(find.textContaining(' = '), findsNothing);
    await add(tester);

    expect(results.single.unitOfMeasure, 'kg');
    expect(results.single.convertiUnita, isTrue);
    expect(results.single.fattoreMostrato, isNull);
    await unmount(tester);
  });

  testWidgets('the base unit comes first, then the article\'s secondary units', (tester) async {
    await openPicker(tester);
    final items = tester
        .widget<DropdownButton<String?>>(find.byType(DropdownButton<String?>))
        .items!;

    expect([for (final i in items) i.value], [null, 'pz', 'box', 'kg']);
    await unmount(tester);
  });

  Future<ProviderContainer> pumpStep(WidgetTester tester, MaterialeRow row) async {
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        ...overrides().cast(),
        reportEditorProvider(_rid).overrideWith(
          (ref) => ReportEditorNotifier(
            initialState: ReportEditorState(
              reportId: _rid,
              tenantId: 't1',
              insertedUserId: 'u1',
              materialeRows: [row],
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
          home: Scaffold(body: SingleChildScrollView(child: StepMaterialiFold(reportId: _rid))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  const boxRow = MaterialeRow(
    id: 'row-1',
    reportId: _rid,
    materialeId: 'mat-1',
    quantity: 2,
    unitOfMeasure: 'box',
    convertiUnita: true,
    fattoreMostrato: 100,
  );

  testWidgets('a saved converting row shows its conversion and follows the quantity', (
    tester,
  ) async {
    final container = await pumpStep(tester, boxRow);
    expect(find.text('box · = 200 pz'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('materiale-qty-field')), '3');
    await tester.pumpAndSettle();
    expect(find.text('box · = 300 pz'), findsOneWidget);

    final row = container.read(reportEditorProvider(_rid)).materialeRows.single;
    expect(row.convertiUnita, isTrue);
    expect(row.fattoreMostrato, 100);
    final stored = (await DraftReportRepository(db).getMateriali(_rid)).single;
    expect(stored.convertiUnita, isTrue);
    expect(stored.fattoreMostrato, 100);
    await unmount(tester);
  });

  testWidgets('a row that will not be converted shows none', (tester) async {
    await pumpStep(
      tester,
      const MaterialeRow(
        id: 'row-1',
        reportId: _rid,
        materialeId: 'mat-1',
        quantity: 2,
        unitOfMeasure: 'box',
      ),
    );

    expect(find.text('box'), findsOneWidget);
    expect(find.textContaining(' = '), findsNothing);
    await unmount(tester);
  });

  /// The editor over what importing the server's report wrote, loaded as the app loads it.
  Future<ProviderContainer> pumpImported(WidgetTester tester, num fattore) async {
    await importServerReport(db: db, api: _Server(fattore), reportId: _serverRid);
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        ...overrides().cast(),
        reportEditorProvider(_serverRid).overrideWith(
          (ref) => ReportEditorNotifier(
            initialState: const ReportEditorState(reportId: _serverRid),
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
          home: Scaffold(body: SingleChildScrollView(child: StepMaterialiFold(reportId: _serverRid))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Future<void> typeQuantity(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(const Key('materiale-qty-field')), text);
    await tester.pumpAndSettle();
  }

  testWidgets('an old box row the server holds with factor 1 shows no conversion, until edited', (
    tester,
  ) async {
    await pumpImported(tester, 1);

    expect(find.text('box'), findsOneWidget);
    expect(find.textContaining(' = '), findsNothing);

    // A changed row is computed again by the server, with the factor of today.
    await typeQuantity(tester, '3');
    expect(find.text('box · = 300 pz'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('an imported row shows the factor the server stored, not the current one', (
    tester,
  ) async {
    await pumpImported(tester, 50);

    expect(find.text('box · = 100 pz'), findsOneWidget);
    // Typing the same quantity again changes nothing on the row.
    await typeQuantity(tester, '2');
    expect(find.text('box · = 100 pz'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('the AI draft review shows the conversion before the draft is confirmed', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [...overrides().cast()],
        child: MaterialApp(
          home: Scaffold(
            body: AiReviewStep(
                draft: const AiCopilotDraftDto(
                  workers: [],
                  materials: [
                    AiDraftMaterialUsage(
                      materialId: 'mat-1',
                      name: 'Vite',
                      quantity: 2.5,
                      unit: 'box',
                      state: AiResolutionState.operatorConfirmed,
                    ),
                  ],
                  controlli: [],
                  strumenti: [],
                  activities: [],
                  openItems: [],
                ),
                busy: false,
                onAccept: (_) {},
                onResolveHeld: (_, {required reAdd}) {},
              ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('2,5 box = 250 pz'), findsOneWidget);
    await unmount(tester);
  });

  test('a changed unit or article drops the factor shown for the old one', () {
    expect(boxRow.copyWith(quantity: 3).fattoreMostrato, 100);
    expect(boxRow.copyWith(unitOfMeasure: 'kg').fattoreMostrato, isNull);
    expect(boxRow.copyWith(materialeId: 'mat-2').fattoreMostrato, isNull);
  });
}
