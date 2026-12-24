// dart format width=100
// test/features/rapportino/rapportino_form_screen_test.dart
//
// Widget tests for the rapportino checklist (Dettagli/Ore/Materiali tiles + the completion
// card that opens Riepilogo as the pre-confirm review, not a fourth peer tile).
//
// Covers:
//   1. All 3 tiles render.
//   2. Each tile opens its step's content in a bottom sheet.
//   3. The completion card opens Riepilogo.
//   4. Submit blocks when validation not satisfied.
//   5. Submit calls the queue when the draft is valid.

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:tasktap_mobile/core/location/location_service.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/reports/draft_report_repository.dart';
import 'package:tasktap_mobile/data/sync/submission_queue.dart';
import 'package:tasktap_mobile/data/sync/submission_queue_watcher.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/features/rapportino/rapportino_form_screen.dart';
import 'package:tasktap_mobile/presentation/providers/auth_providers.dart';
import 'package:tasktap_mobile/presentation/providers/report_editor_providers.dart';

/// These widget tests do not assert semantics; Flutter 3.47's semantics tree asserts during
/// pumpAndSettle on these screens. Semantics-specific tests keep using testWidgets directly.
void testWidgetsNoSemantics(
  String description,
  WidgetTesterCallback callback,
) => testWidgets(description, callback, semanticsEnabled: false);

// ── Mocks ─────────────────────────────────────────────────────────────────────

class MockSubmissionQueue extends Mock implements SubmissionQueue {}

/// A fake location service, injected per `location_service.dart`'s own doc comment ("tested via a
/// fake injected implementation"). Never touches real GPS/platform channels — returns a fixed
/// fix immediately, with no permission prompt (the `ILocationService` base already answers
/// `willPromptForPermission` with `false`, i.e. "permission already decided").
class _FakeLocationServiceWithFix extends ILocationService {
  const _FakeLocationServiceWithFix();

  @override
  Future<GpsCoords?> getCurrentPosition() async => (lat: 45.4642, lng: 9.1900, accuracy: 8.0);
}

// ── Helpers ───────────────────────────────────────────────────────────────────

AppDatabase _makeDb() => AppDatabase(NativeDatabase.memory());

/// The Ore tile seeds this (when the staff list is still empty) on first open — a fixed test
/// value so assertions can check exactly who got added, distinct from any AuthUser id in this
/// file to make it obvious which provider a given assertion is really reading.
const _testInternalUserId = 'internal-guid-1';

Future<void> _seedDraft(AppDatabase db, String reportId, {String? details}) async {
  await db
      .into(db.draftReports)
      .insert(
        DraftReportsCompanion.insert(
          id: reportId,
          tenantId: 'tenant-1',
          createdAt: DateTime.utc(2026, 6, 22),
          title: 'Test draft',
          details: Value(details),
          insertedUserId: 'user-1',
          locationId: '',
          isLocalOnly: const Value(true),
          stato: const Value('Bozza'),
        ),
      );
}

Widget _buildForm({
  required AppDatabase db,
  required String reportId,
  SubmissionQueue? fakeQueue,
  String? internalUserId = _testInternalUserId,
}) {
  return ProviderScope(retry: (_, _) => null, 
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      if (fakeQueue != null) realSubmissionQueueProvider.overrideWithValue(fakeQueue),
      internalUserIdProvider.overrideWith((ref) async => internalUserId),
    ],
    child: MaterialApp(home: RapportinoFormScreen(reportId: reportId)),
  );
}

Future<void> _openTile(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Future<void> _openRiepilogo(WidgetTester tester) async {
  await tester.tap(find.text('Rivedi e invia'));
  await tester.pumpAndSettle();
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  late AppDatabase db;

  setUp(() => db = _makeDb());
  tearDown(() async => db.close());

  const reportId = 'draft-test-1';

  group('RapportinoFormScreen — checklist grid layout', () {
    testWidgetsNoSemantics('checklist grid lays out 2-per-row on a phone-width screen', (tester) async {
      tester.view.physicalSize = const Size(
        960,
        1920,
      ); // 480dp logical width (phone-class, < wideBreakpoint)
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);

      await _seedDraft(db, reportId);
      await tester.pumpWidget(_buildForm(db: db, reportId: reportId));
      await tester.pumpAndSettle();

      final gridView = tester.widget<GridView>(find.byType(GridView));
      final delegate = gridView.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 2);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgetsNoSemantics('checklist grid widens to 4-per-row on a tablet/wide screen', (tester) async {
      tester.view.physicalSize = const Size(1600, 2400); // 800dp logical width
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);

      await _seedDraft(db, reportId);
      await tester.pumpWidget(_buildForm(db: db, reportId: reportId));
      await tester.pumpAndSettle();

      final gridView = tester.widget<GridView>(find.byType(GridView));
      final delegate = gridView.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 4);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  });

  group('RapportinoFormScreen — checklist tiles', () {
    testWidgetsNoSemantics('renders all three tiles + the review-and-send completion card', (tester) async {
      await _seedDraft(db, reportId);
      await tester.pumpWidget(_buildForm(db: db, reportId: reportId));
      await tester.pumpAndSettle();

      expect(find.text('Dettagli'), findsOneWidget);
      expect(find.text('Ore'), findsOneWidget);
      expect(find.text('Materiali'), findsOneWidget);
      expect(find.text('Foto e allegati (0)'), findsOneWidget);
      expect(find.text('Rivedi e invia'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgetsNoSemantics('Dettagli tile opens a sheet with the titolo field', (tester) async {
      await _seedDraft(db, reportId);
      await tester.pumpWidget(_buildForm(db: db, reportId: reportId));
      await tester.pumpAndSettle();

      await _openTile(tester, 'Dettagli');

      // Field labels are static text above the field now, not Material floating labels inside
      // it, and a required marker is a coloured span — so this is rich text.
      expect(find.textContaining('TITOLO', findRichText: true), findsWidgets);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgetsNoSemantics('Ore tile opens a sheet with staff-related content', (tester) async {
      await _seedDraft(db, reportId);
      await tester.pumpWidget(_buildForm(db: db, reportId: reportId));
      await tester.pumpAndSettle();

      await _openTile(tester, 'Ore');

      expect(find.text('Aggiungi tecnico'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgetsNoSemantics('Materiali tile opens a sheet with Aggiungi materiale button', (tester) async {
      await _seedDraft(db, reportId);
      await tester.pumpWidget(_buildForm(db: db, reportId: reportId));
      await tester.pumpAndSettle();

      await _openTile(tester, 'Materiali');

      expect(find.text('Aggiungi materiale'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgetsNoSemantics('Dettagli does not count as done when only the pre-filled title exists', (tester) async {
      await _seedDraft(db, reportId);
      await tester.pumpWidget(_buildForm(db: db, reportId: reportId));
      await tester.pumpAndSettle();

      expect(find.text('1 di 4'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgetsNoSemantics('Dettagli counts as done once details text is written', (tester) async {
      await _seedDraft(db, reportId, details: 'Sostituito il filtro');
      await tester.pumpWidget(_buildForm(db: db, reportId: reportId));
      await tester.pumpAndSettle();

      expect(find.text('2 di 4'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgetsNoSemantics('whitespace-only details does not count as done', (tester) async {
      await _seedDraft(db, reportId, details: '   \n ');
      await tester.pumpWidget(_buildForm(db: db, reportId: reportId));
      await tester.pumpAndSettle();

      expect(find.text('1 di 4'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgetsNoSemantics('completion card opens Riepilogo with firma blocks + validation panel', (
      tester,
    ) async {
      await _seedDraft(db, reportId);
      await tester.pumpWidget(_buildForm(db: db, reportId: reportId));
      await tester.pumpAndSettle();

      await _openRiepilogo(tester);

      // Invia button present but disabled (missing sigs)
      expect(find.text('Invia rapporto di intervento'), findsOneWidget);
      // Validation messages visible
      expect(find.text('Da completare prima dell\'invio:'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  });

  group('RapportinoFormScreen — ready card, tile state, header', () {
    const tech = StaffRow(id: 'staff-1', userId: 'user-1', hoursWorked: 8);

    Widget form({
      String? customerId = 'cust-1',
      List<StaffRow> staff = const [tech],
      List<AllegatoRow> allegati = const [],
    }) => ProviderScope(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        reportEditorProvider(reportId).overrideWith(
          (ref) => ReportEditorNotifier(
            initialState: ReportEditorState(
              reportId: reportId,
              tenantId: 'tenant-1',
              insertedUserId: 'user-1',
              title: 'Test',
              details: 'Fatto',
              customerId: customerId,
              locationId: 'loc-1',
              materialiNotRequired: true,
              staffRows: staff,
              allegatoRows: allegati,
            ),
            repo: DraftReportRepository(db),
          ),
        ),
      ],
      child: MaterialApp(home: RapportinoFormScreen(reportId: reportId)),
    );

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }

    testWidgetsNoSemantics('says ready only when sending would be accepted', (tester) async {
      await tester.pumpWidget(form());
      await tester.pumpAndSettle();
      expect(find.text('Pronto per l\'invio'), findsOneWidget);
      expect(find.text('Fatto'), findsNWidgets(4));
      await close(tester);
    });

    testWidgetsNoSemantics('names what is missing instead of saying ready', (tester) async {
      await tester.pumpWidget(form(customerId: null));
      await tester.pumpAndSettle();
      expect(find.text('4 di 4'), findsOneWidget);
      expect(find.text('Pronto per l\'invio'), findsNothing);
      expect(find.textContaining('Cliente non specificato'), findsOneWidget);
      await close(tester);
    });

    testWidgetsNoSemantics('a technician with zero hours does not complete Ore', (tester) async {
      await tester.pumpWidget(form(staff: const [StaffRow(id: 'staff-1', userId: 'user-1')]));
      await tester.pumpAndSettle();
      expect(find.text('3 di 4'), findsOneWidget);
      expect(find.text('Da fare'), findsOneWidget);
      expect(find.textContaining('Ore a zero'), findsOneWidget);
      await close(tester);
    });

    testWidgetsNoSemantics('the header says saved on the phone, photos are counted', (
      tester,
    ) async {
      AllegatoRow file(String id, {bool isSignature = false}) => AllegatoRow(
        id: id,
        fileName: '$id.jpg',
        contentType: 'image/jpeg',
        localPath: '/tmp/b2-$id.jpg',
        sizeBytes: 1,
        isSignature: isSignature,
      );
      // A small phone: the header words and the tile states must fit without overflowing.
      tester.view.physicalSize = const Size(720, 1400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(form(allegati: [file('a'), file('b'), file('s', isSignature: true)]));
      await tester.pumpAndSettle();
      expect(find.text('Salvato sul telefono'), findsOneWidget);
      expect(find.text('Foto e allegati (2)'), findsOneWidget);
      await close(tester);
    });
  });

  group('RapportinoFormScreen — submit flow', () {
    testWidgetsNoSemantics('Invia rapportino button is disabled when validation not satisfied', (
      tester,
    ) async {
      await _seedDraft(db, reportId);
      final fakeQueue = MockSubmissionQueue();
      await tester.pumpWidget(_buildForm(db: db, reportId: reportId, fakeQueue: fakeQueue));
      await tester.pumpAndSettle();

      await _openRiepilogo(tester);

      // Tap "Invia rapportino" — should be no-op because validation fails
      final inviaBtn = find.text('Invia rapporto di intervento');
      expect(inviaBtn, findsOneWidget);
      await tester.ensureVisible(inviaBtn);
      await tester.pumpAndSettle();
      await tester.tap(inviaBtn);
      await tester.pumpAndSettle();

      // Queue should NOT have been called
      verifyNever(() => fakeQueue.enqueue(any()));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgetsNoSemantics('submit calls queue.enqueue + processAll when draft is valid', (tester) async {
      await _seedDraft(db, reportId);
      final fakeQueue = MockSubmissionQueue();
      when(() => fakeQueue.enqueue(any())).thenAnswer((_) async {});
      when(() => fakeQueue.processAll(force: true)).thenAnswer((_) async {});

      // Pre-populate editor state with customer + signatures using the repo
      // so validateDraft() returns isValid=true.
      //
      // This is the seed the real ReportEditorNotifier hydrates from (see
      // ReportEditorNotifier._hydrate) — the ProviderScope override below is only the state's
      // starting point for the brief window before hydration completes and replaces it, so this
      // row has to be complete on its own, not just enough to make the override look right.
      // materialiNotRequired must be true here for the same reason the override sets it: without
      // it, hydration would reload a draft that still needs a materiali row.
      final repo = DraftReportRepository(db);
      // Update draft to have customer, staff, and mark sigs
      await repo.saveDraft(
        DraftReportsCompanion(
          id: const Value(reportId),
          tenantId: const Value('tenant-1'),
          createdAt: Value(DateTime.utc(2026, 6, 22)),
          updatedAt: Value(DateTime.utc(2026, 6, 22)),
          title: const Value('Test'),
          insertedUserId: const Value('user-1'),
          locationId: const Value('loc-1'),
          customerId: const Value('cust-1'),
          customerSignatureAllegatoId: const Value('sig-c-1'),
          technicianSignatureAllegatoId: const Value('sig-t-1'),
          materialiNotRequired: const Value(true),
          stato: const Value('Bozza'),
          isLocalOnly: const Value(true),
        ),
      );
      // Insert a staff row so staffCount >= 1
      await db
          .into(db.reportStaffTable)
          .insert(
            ReportStaffTableCompanion.insert(
              id: 'staff-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 6, 22),
              updatedAt: Value(DateTime.utc(2026, 6, 22)),
              reportId: reportId,
              userId: 'user-1',
              hoursWorked: const Value(8.0),
            ),
          );

      await tester.pumpWidget(
        ProviderScope(retry: (_, _) => null, 
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            realSubmissionQueueProvider.overrideWithValue(fakeQueue),
            // Pre-fill editor state directly
            reportEditorProvider(reportId).overrideWith(
              (ref) => ReportEditorNotifier(
                initialState: ReportEditorState(
                  reportId: reportId,
                  tenantId: 'tenant-1',
                  insertedUserId: 'user-1',
                  title: 'Test',
                  customerId: 'cust-1',
                  locationId: 'loc-1',
                  customerSignatureAllegatoId: 'sig-c-1',
                  customerSignatureLocalPath: '/tmp/sig-c.png',
                  technicianSignatureAllegatoId: 'sig-t-1',
                  technicianSignatureLocalPath: '/tmp/sig-t.png',
                  materialiNotRequired: true,
                  staffRows: [
                    StaffRow(
                      id: 'staff-1',
                      userId: 'user-1',
                      displayName: 'Mario Rossi',
                      hoursWorked: 8.0,
                    ),
                  ],
                ),
                repo: DraftReportRepository(db),
              ),
            ),
          ],
          child: MaterialApp(home: RapportinoFormScreen(reportId: reportId)),
        ),
      );
      await tester.pumpAndSettle();

      await _openRiepilogo(tester);

      // Invia button present + enabled
      final inviaBtn = find.text('Invia rapporto di intervento');
      expect(inviaBtn, findsOneWidget);
      await tester.ensureVisible(inviaBtn);
      await tester.pumpAndSettle();
      await tester.tap(inviaBtn);
      await tester.pump();

      // Queue must have been called
      verify(() => fakeQueue.enqueue(reportId)).called(1);
      verify(() => fakeQueue.processAll(force: true)).called(1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  });

  group('RapportinoFormScreen — GPS auto-capture', () {
    // The exact integration gap the diagnosis found: `_seedDraft` gives the draft a non-empty
    // title, the same shape every real draft-creation entry point (ticket detail's "Crea
    // rapportino", the rapportini list's "Nuovo rapportino", create_draft.dart's
    // createCantiereReportDraft) leaves a fresh draft in. That title means the Dettagli auto-open
    // never fires and the technician never taps the Dettagli tile in this test — so a coordinate
    // landing on the draft anyway proves the capture is reachable independently of Dettagli, not
    // just that the notifier method works in isolation.
    testWidgetsNoSemantics(
      'captures GPS silently on screen load for a title-prefilled draft, with no tap at all',
      (tester) async {
        await _seedDraft(db, reportId);

        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            internalUserIdProvider.overrideWith((ref) async => _testInternalUserId),
            gpsPreferenceProvider.overrideWithValue(true),
            locationServiceProvider.overrideWithValue(const _FakeLocationServiceWithFix()),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(home: RapportinoFormScreen(reportId: reportId)),
          ),
        );
        await tester.pumpAndSettle();

        final state = container.read(reportEditorProvider(reportId));
        expect(state.gpsLatitude, closeTo(45.4642, 0.0001));
        expect(state.gpsLongitude, closeTo(9.1900, 0.0001));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgetsNoSemantics('does not capture GPS when the draft already has a coordinate (rework)', (
      tester,
    ) async {
      // Pre-fills editor state directly with an existing coordinate, same override pattern as the
      // "submit calls queue" test above — the point here is the gpsLatitude == null guard, which
      // doesn't care how the draft got its state, only what it already holds by the time this
      // screen's first build runs.
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          internalUserIdProvider.overrideWith((ref) async => _testInternalUserId),
          gpsPreferenceProvider.overrideWithValue(true),
          locationServiceProvider.overrideWithValue(const _FakeLocationServiceWithFix()),
          reportEditorProvider(reportId).overrideWith(
            (ref) => ReportEditorNotifier(
              initialState: ReportEditorState(
                reportId: reportId,
                tenantId: 'tenant-1',
                insertedUserId: 'user-1',
                title: 'Test draft',
                gpsLatitude: 41.9,
                gpsLongitude: 12.5,
              ),
              repo: DraftReportRepository(db),
              // The fake with a fix, not DisabledLocationService — so if the gpsLatitude == null
              // guard were ever broken, this test would actually catch it (the coordinate would
              // change to the fake's fix) instead of passing vacuously because nothing captures.
              locationService: const _FakeLocationServiceWithFix(),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(home: RapportinoFormScreen(reportId: reportId)),
        ),
      );
      await tester.pumpAndSettle();

      final state = container.read(reportEditorProvider(reportId));
      // Untouched — the pre-existing coordinate, not the fake service's fix.
      expect(state.gpsLatitude, 41.9);
      expect(state.gpsLongitude, 12.5);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  });
}
