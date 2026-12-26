// test/features/ticket/new_ticket_form_test.dart
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/localized_test_app.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/core/widgets/app_button.dart';
import 'package:tasktap_mobile/data/api/dio_client.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/data/tickets/ticket_creation_queue_watcher.dart';
import 'package:tasktap_mobile/features/ticket/new_ticket_form_screen.dart';
import 'package:tasktap_mobile/features/ticket/new_ticket_form_state.dart';

class MockDio extends Mock implements Dio {}

/// Unmounts inside the test body and lets the next frame settle.
///
/// Disposing the ProviderScope arms drift's zero-duration stream-removal timer. Left to the
/// framework's own teardown, that timer is still pending when the test is checked for leftovers.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

void main() {
  group('NewTicketFormState', () {
    test('initial state has all fields null', () {
      const state = NewTicketFormState();
      expect(state.customerId, isNull);
      expect(state.locationId, isNull);
      expect(state.title, isNull);
      expect(state.description, isNull);
      expect(state.typeId, isNull);
      expect(state.statusId, isNull);
      expect(state.assignedUserId, isNull);
    });

    test('copyWith preserves unmentioned fields', () {
      const initial = NewTicketFormState(
        customerId: 'c1',
        locationId: 'l1',
        title: 'Test',
        typeId: 2,
        statusId: 1,
      );

      final updated = initial.copyWith(title: 'Updated');
      expect(updated.customerId, 'c1');
      expect(updated.locationId, 'l1');
      expect(updated.title, 'Updated');
      expect(updated.typeId, 2);
      expect(updated.statusId, 1);
    });

    test('copyWith with clear flags sets fields to null', () {
      const initial = NewTicketFormState(
        customerId: 'c1',
        locationId: 'l1',
        title: 'Test',
      );

      final updated = initial.copyWith(
        clearCustomerId: true,
        clearLocationId: true,
      );
      expect(updated.customerId, isNull);
      expect(updated.locationId, isNull);
      expect(updated.title, 'Test');
    });

    test('isValid returns false when required fields are missing', () {
      const empty = NewTicketFormState();
      expect(empty.isValid, isFalse);

      const justCustomer = NewTicketFormState(customerId: 'c1');
      expect(justCustomer.isValid, isFalse);

      const justTitle = NewTicketFormState(title: 'Test');
      expect(justTitle.isValid, isFalse);
    });

    test('isValid returns true when all required fields are set', () {
      const valid = NewTicketFormState(
        customerId: 'c1',
        locationId: 'l1',
        title: 'Manutenzione',
        typeId: 1,
        statusId: 1,
      );
      expect(valid.isValid, isTrue);
    });

    // CreateTicketRequest on the backend requires customerId, locationId,
    // statusId and typeId as non-nullable — verify each one individually
    // blocks submission when missing, not just the aggregate empty-state case.
    test('isValid is false when only customerId is missing', () {
      const state = NewTicketFormState(
        locationId: 'l1',
        title: 'Manutenzione',
        typeId: 1,
        statusId: 1,
      );
      expect(state.isValid, isFalse);
    });

    test('isValid is false when only locationId is missing', () {
      const state = NewTicketFormState(
        customerId: 'c1',
        title: 'Manutenzione',
        typeId: 1,
        statusId: 1,
      );
      expect(state.isValid, isFalse);
    });

    test('isValid is false when only statusId is missing', () {
      const state = NewTicketFormState(
        customerId: 'c1',
        locationId: 'l1',
        title: 'Manutenzione',
        typeId: 1,
      );
      expect(state.isValid, isFalse);
    });

    test('isValid is false when only typeId is missing', () {
      const state = NewTicketFormState(
        customerId: 'c1',
        locationId: 'l1',
        title: 'Manutenzione',
        statusId: 1,
      );
      expect(state.isValid, isFalse);
    });

    test('isValid returns false for empty title', () {
      const state = NewTicketFormState(
        customerId: 'c1',
        locationId: 'l1',
        title: '   ',
        typeId: 1,
        statusId: 1,
      );
      expect(state.isValid, isFalse);
    });

    test('isValid does not require assignedUserId', () {
      const withoutAssignment = NewTicketFormState(
        customerId: 'c1',
        locationId: 'l1',
        title: 'Test',
        typeId: 1,
        statusId: 1,
      );
      expect(withoutAssignment.isValid, isTrue);

      const withAssignment = NewTicketFormState(
        customerId: 'c1',
        locationId: 'l1',
        title: 'Test',
        typeId: 1,
        statusId: 1,
        assignedUserId: 'u1',
      );
      expect(withAssignment.isValid, isTrue);
    });

    test('copyWith cascade preserves all fields', () {
      const initial = NewTicketFormState();
      final step1 = initial.copyWith(customerId: 'c1');
      final step2 = step1.copyWith(locationId: 'l1');
      final step3 = step2.copyWith(title: 'Manutenzione', typeId: 2);
      final step4 = step3.copyWith(statusId: 1);

      expect(step4.isValid, isTrue);
      expect(step4.customerId, 'c1');
      expect(step4.locationId, 'l1');
      expect(step4.title, 'Manutenzione');
      expect(step4.typeId, 2);
      expect(step4.statusId, 1);
    });
  });

  // ══════════════════════════════════════════════════════════════════════════
  // Widget-level: the wizard actually blocks progression on the real screen.
  //
  // The four required fields aren't validated behind a single submit button —
  // NewTicketFormScreen is a 4-step wizard (Cliente/Sede → Dettagli →
  // Assegna → Riepilogo) and the "Avanti" button on each step is disabled
  // (onPressed: null) until that step's required fields are set:
  //   - Cliente/Sede step: customerId + locationId
  //   - Dettagli step:     title + typeId
  // statusId is auto-assigned from the cached TicketStatuses the moment the
  // screen loads (see _ensureDefaultStatus), which is why it's covered by
  // the isValid unit tests above rather than a UI step of its own.
  group('NewTicketFormScreen wizard', () {
    late AppDatabase db;
    late MockDio mockDio;

    setUpAll(() {
      registerFallbackValue(RequestOptions(path: '/'));
    });

    setUp(() async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      db = AppDatabase(NativeDatabase.memory());
      mockDio = MockDio();

      await db
          .into(db.customers)
          .insert(
            CustomersCompanion.insert(
              id: 'cust-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              companyName: 'Acme Srl',
            ),
          );
      await db
          .into(db.locations)
          .insert(
            LocationsCompanion.insert(
              id: 'loc-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              customerId: 'cust-1',
              name: 'Sede Milano',
            ),
          );
      await db
          .into(db.ticketTypes)
          .insert(
            TicketTypesCompanion.insert(
              id: const Value(1),
              tenantId: 'tenant-1',
              name: 'Manutenzione',
            ),
          );
      await db
          .into(db.ticketStatuses)
          .insert(
            TicketStatusesCompanion.insert(
              id: const Value(1),
              tenantId: 'tenant-1',
              name: 'Aperto',
            ),
          );
    });

    tearDown(() async {
      await db.close();
    });

    Widget buildScreen() {
      return ProviderScope(retry: (_, _) => null, 
        overrides: [
          domainLexiconTestOverride,
          appDatabaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(mockDio),
        ],
        child: localizedMaterialApp(home: NewTicketFormScreen()),
      );
    }

    AppButton avantiButton(WidgetTester tester) =>
        tester.widget<AppButton>(find.widgetWithText(AppButton, 'Avanti'));

    testWidgets(
      'blocks submit until cliente, sede, titolo and tipo are chosen',
      (tester) async {
        await tester.pumpWidget(buildScreen());
        await tester.pumpAndSettle();

        // ── Step 1 (Cliente/Sede): neither field chosen → Avanti disabled ──
        expect(avantiButton(tester).onPressed, isNull);

        // Choose cliente only — sede still missing, still blocked.
        await tester.tap(find.byKey(const ValueKey('cliente-null')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Acme Srl').last);
        await tester.pumpAndSettle();
        expect(avantiButton(tester).onPressed, isNull);

        // Choose sede too — step 1's requirements are now satisfied.
        await tester.tap(find.byKey(const ValueKey('sede-null')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sede Milano').last);
        await tester.pumpAndSettle();
        expect(avantiButton(tester).onPressed, isNotNull);

        await tester.tap(find.text('Avanti'));
        await tester.pumpAndSettle();

        // ── Step 2 (Dettagli): titolo + tipo required ───────────────────────
        expect(avantiButton(tester).onPressed, isNull);

        await tester.enterText(
          find.byType(TextFormField).first,
          'Perdita idrica',
        );
        await tester.pump();
        // Titolo alone isn't enough — tipo is still missing.
        expect(avantiButton(tester).onPressed, isNull);

        await tester.tap(find.byKey(const ValueKey('tipo-null')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Manutenzione').last);
        await tester.pumpAndSettle();
        expect(avantiButton(tester).onPressed, isNotNull);

        // Never reached Riepilogo, and the mock Dio was never asked to POST —
        // proof that nothing got submitted while fields were missing.
        verifyNever(
          () => mockDio.post<Map<String, dynamic>>(
            any(),
            data: any(named: 'data'),
          ),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets('back goes one step, then asks before dropping what was entered', (tester) async {
      await tester.pumpWidget(buildScreen());
      await tester.pumpAndSettle();
      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      await tester.tap(find.byKey(const ValueKey('cliente-null')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Acme Srl').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sede-null')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sede Milano').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Avanti'));
      await tester.pumpAndSettle();

      await back();
      expect(find.text('Vuoi uscire senza salvare?'), findsNothing);
      expect(find.byKey(const ValueKey('cliente-cust-1')), findsOneWidget);

      await back();
      expect(find.text('Vuoi uscire senza salvare?'), findsOneWidget);
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();
      expect(find.byType(NewTicketFormScreen), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    // Item 11 of the admin-form audit: onFreeText on the Sede field used to only clear the field
    // on empty text and otherwise do nothing — typing a genuinely new address silently went
    // nowhere, permanently blocking the wizard (locationId is a plain FK with no free-text
    // fallback). Now it creates a real Location for the selected client and selects it.
    testWidgets(
      'typing a new address for Sede creates and selects a real Location',
      (tester) async {
        when(
          () => mockDio.post<Map<String, dynamic>>(
            '/api/locations',
            data: any(named: 'data'),
          ),
        ).thenAnswer(
          (_) async => Response<Map<String, dynamic>>(
            data: {'id': 'loc-new'},
            statusCode: 200,
            requestOptions: RequestOptions(path: '/api/locations'),
          ),
        );

        await tester.pumpWidget(
          ProviderScope(retry: (_, _) => null, 
            overrides: [
          domainLexiconTestOverride,
              appDatabaseProvider.overrideWithValue(db),
              dioProvider.overrideWithValue(mockDio),
              isOnlineProvider.overrideWithValue(true),
            ],
            child: localizedMaterialApp(home: NewTicketFormScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // Choose the client first — createLocation needs a customerId to attach the new sede to.
        await tester.tap(find.byKey(const ValueKey('cliente-null')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Acme Srl').last);
        await tester.pumpAndSettle();

        // Type a brand new address into Sede instead of picking 'Sede Milano' from the suggestions.
        await tester.enterText(
          find.descendant(
            of: find.byKey(const ValueKey('sede-null')),
            matching: find.byType(TextFormField),
          ),
          'Via Nuova 5',
        );
        // Pausing is not asking: nothing is written until the create row is tapped.
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        verifyNever(
          () => mockDio.post<Map<String, dynamic>>(any(), data: any(named: 'data')),
        );
        await tester.tap(find.byKey(const ValueKey('crea-sede')));
        await tester.pumpAndSettle();

        final captured =
            verify(
                  () => mockDio.post<Map<String, dynamic>>(
                    '/api/locations',
                    data: captureAny(named: 'data'),
                  ),
                ).captured.single
                as Map;
        expect(captured['customerId'], 'cust-1');
        expect(captured['name'], 'Via Nuova 5');

        // The wizard only unblocks once a real locationId is selected — proves the new sede was
        // actually selected, not just posted.
        expect(avantiButton(tester).onPressed, isNotNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });

  // ══════════════════════════════════════════════════════════════════════════
  // Offline persistence — the load-bearing scenario from the offline-first
  // rework: a ticket created with no connection must never be silently
  // discarded, and must be sent automatically once the queue is flushed
  // (what the reconnect watcher does in the real app).
  // ══════════════════════════════════════════════════════════════════════════
  group('NewTicketFormScreen — offline persistence', () {
    late AppDatabase db;
    late MockDio mockDio;

    setUpAll(() {
      registerFallbackValue(RequestOptions(path: '/'));
    });

    setUp(() async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      db = AppDatabase(NativeDatabase.memory());
      mockDio = MockDio();

      await db
          .into(db.customers)
          .insert(
            CustomersCompanion.insert(
              id: 'cust-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              companyName: 'Acme Srl',
            ),
          );
      await db
          .into(db.locations)
          .insert(
            LocationsCompanion.insert(
              id: 'loc-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              customerId: 'cust-1',
              name: 'Sede Milano',
            ),
          );
      await db
          .into(db.ticketTypes)
          .insert(
            TicketTypesCompanion.insert(
              id: const Value(1),
              tenantId: 'tenant-1',
              name: 'Manutenzione',
            ),
          );
      await db
          .into(db.ticketStatuses)
          .insert(
            TicketStatusesCompanion.insert(
              id: const Value(1),
              tenantId: 'tenant-1',
              name: 'Aperto',
            ),
          );
    });

    tearDown(() async {
      await db.close();
    });

    // Wraps the form behind a launcher screen (like the real /ticket/new
    // push) so a successful pop(true) is observable, instead of popping the
    // MaterialApp's lone root route.
    Widget buildLauncher({required bool isOnline}) {
      return ProviderScope(retry: (_, _) => null, 
        overrides: [
          domainLexiconTestOverride,
          appDatabaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(mockDio),
          isOnlineProvider.overrideWithValue(isOnline),
        ],
        child: localizedMaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => const NewTicketFormScreen(),
                    ),
                  ),
                  child: const Text('Apri form'),
                ),
              ),
            ),
          ),
        ),
      );
    }

    // [onDettagli] runs after tipo is chosen but before "Avanti" — the hook a test uses to also
    // fill the field-parity fields (dueDate/technicianNotes/agentId/tags) added to this same
    // step, without duplicating the whole wizard walk.
    Future<void> fillWizardAndReachRiepilogo(
      WidgetTester tester, {
      Future<void> Function(WidgetTester)? onDettagli,
    }) async {
      await tester.tap(find.text('Apri form'));
      await tester.pumpAndSettle();

      // Step 1: Cliente/Sede
      await tester.tap(find.byKey(const ValueKey('cliente-null')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Acme Srl').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sede-null')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sede Milano').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Avanti'));
      await tester.pumpAndSettle();

      // Step 2: Dettagli
      await tester.enterText(
        find.byType(TextFormField).first,
        'Perdita idrica',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('tipo-null')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manutenzione').last);
      await tester.pumpAndSettle();
      if (onDettagli != null) await onDettagli(tester);
      await tester.tap(find.text('Avanti'));
      await tester.pumpAndSettle();

      // Step 3: Assegnazione — optional, just advance.
      await tester.tap(find.text('Avanti'));
      await tester.pumpAndSettle();

      // Now on Step 4: Riepilogo, ready to submit.
    }

    // The Riepilogo ListView's last item ("Crea ticket") sits at the bottom
    // of a small test surface, in the same region the app's SnackBar
    // overlay occupies once any earlier interaction has shown one — a real
    // AbsorbPointer in that overlay, not a bug in the screen under test.
    // Invoking the button's callback directly is the standard, reliable way
    // to drive a submit in a widget test when the button itself (found via
    // its exact label) is unambiguous, sidestepping that layering.
    Future<void> tapCreaTicket(WidgetTester tester) async {
      // The Riepilogo ListView lazily builds only what's within its viewport + cache extent
      // (standard Sliver behaviour, not test-specific) — the priority row (item 7 of the
      // feature audit) added enough height that "Crea ticket" no longer falls inside that
      // window on the test surface without scrolling to it first.
      await tester.scrollUntilVisible(
        find.widgetWithText(AppButton, 'Crea intervento'),
        300,
      );
      final button = tester.widget<AppButton>(
        find.widgetWithText(AppButton, 'Crea intervento'),
      );
      button.onPressed!();
      await tester.pumpAndSettle();
    }

    // The SnackBar shown on submit starts its own auto-dismiss Timer; fast
    // -forward past its display duration so nothing is left pending when
    // the test ends (flutter_test asserts no pending timers). Call this
    // only after any assertion that needs the SnackBar still visible.
    Future<void> flushSnackBarTimer(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'a ticket created offline is persisted locally and never touches the network',
      (tester) async {
        await tester.pumpWidget(buildLauncher(isOnline: false));
        await tester.pumpAndSettle();
        await fillWizardAndReachRiepilogo(tester);

        await tapCreaTicket(tester);

        // The create request was never sent — nothing to duplicate later.
        verifyNever(
          () => mockDio.post<Map<String, dynamic>>(
            any(),
            data: any(named: 'data'),
          ),
        );

        // The typed ticket is safe in the local outbox, not discarded.
        final rows = await db.select(db.pendingTickets).get();
        expect(rows.length, 1);
        expect(rows.first.title, 'Perdita idrica');
        expect(rows.first.customerId, 'cust-1');
        expect(rows.first.locationId, 'loc-1');
        expect(rows.first.typeId, 1);
        expect(rows.first.state, 'pendingSync');

        // Honest, plain-language offline message — not a generic Dio error.
        expect(find.textContaining('offline'), findsOneWidget);

        // Popped back to the caller — the screen didn't get stuck.
        expect(find.text('Apri form'), findsOneWidget);

        await flushSnackBarTimer(tester);
        await _unmount(tester);
      },
    );

    // Field-parity gap: dueDate/technicianNotes/agentId/tags — added to StepDettagliTicket
    // (shared with EditTicketScreen) but the CREATE path threads them through a different route:
    // NewTicketFormScreen → TicketCreationQueue.create → PendingTicketRepository.insert →
    // pendingTickets row. Proves the whole chain, not just the widget or the API client in
    // isolation (both already covered by their own unit tests).
    testWidgets(
      'technicianNotes and tags reach the pendingTickets row on offline submit',
      (tester) async {
        await tester.pumpWidget(buildLauncher(isOnline: false));
        await tester.pumpAndSettle();
        await fillWizardAndReachRiepilogo(
          tester,
          onDettagli: (tester) async {
            await tester.drag(find.byType(ListView), const Offset(0, -500));
            await tester.pumpAndSettle();
            final notesField = find.descendant(
              of: find.byKey(const ValueKey('technician-notes-field')),
              matching: find.byType(TextFormField),
            );
            final tagsField = find.descendant(
              of: find.byKey(const ValueKey('tags-field')),
              matching: find.byType(TextFormField),
            );
            await tester.enterText(notesField, 'Verificare guarnizione');
            await tester.enterText(tagsField, 'urgente, garanzia');
            await tester.pump();
          },
        );

        await tapCreaTicket(tester);

        final rows = await db.select(db.pendingTickets).get();
        expect(rows.single.technicianNotes, 'Verificare guarnizione');
        expect(rows.single.tagsJson, '["urgente","garanzia"]');

        await flushSnackBarTimer(tester);
        await _unmount(tester);
      },
    );

    testWidgets(
      'changing the customer clears the sede, and Avanti waits for a new one',
      (tester) async {
        // A second customer with a sede of their own, seeded here rather than in setUp: every other
        // test in this group picks a customer by name out of the suggestion list, and a third name
        // in it would change what they see.
        await db
            .into(db.customers)
            .insert(
              CustomersCompanion.insert(
                id: 'cust-2',
                tenantId: 'tenant-1',
                createdAt: DateTime.utc(2026, 1, 1),
                companyName: 'Beta Srl',
              ),
            );
        await db
            .into(db.locations)
            .insert(
              LocationsCompanion.insert(
                id: 'loc-2',
                tenantId: 'tenant-1',
                createdAt: DateTime.utc(2026, 1, 1),
                customerId: 'cust-2',
                name: 'Sede Roma',
              ),
            );

        await tester.pumpWidget(buildLauncher(isOnline: false));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Apri form'));
        await tester.pumpAndSettle();

        // A customer and a sede of theirs: step 1 is complete.
        await tester.tap(find.byKey(const ValueKey('cliente-null')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Acme Srl').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('sede-null')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sede Milano').last);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<AppButton>(find.widgetWithText(AppButton, 'Avanti'))
              .onPressed,
          isNotNull,
        );

        // Switch to the other customer. The field is re-opened by typing rather than by tapping:
        // once a value is picked the field offers no suggestions until its text changes, and
        // typing is what releases the pick it is holding.
        await tester.tap(find.byKey(const ValueKey('cliente-cust-1')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(
            of: find.byKey(const ValueKey('cliente-cust-1')),
            matching: find.byType(TextFormField),
          ),
          'Beta',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Beta Srl').last);
        await tester.pumpAndSettle();

        expect(find.text('Sede non ancora selezionata'), findsOneWidget);
        expect(
          tester
              .widget<AppButton>(find.widgetWithText(AppButton, 'Avanti'))
              .onPressed,
          isNull,
          reason: 'a customer without a sede is not a complete step 1',
        );

        // And the new customer's own sede completes it again.
        await tester.tap(find.byKey(const ValueKey('sede-null')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sede Roma').last);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<AppButton>(find.widgetWithText(AppButton, 'Avanti'))
              .onPressed,
          isNotNull,
        );

        // Unmount inside the body and let the frame after it settle: this test's ProviderScope
        // disposes its container here, under the test's own pumps, which is also where drift's
        // zero-duration stream-removal timer is armed and then elapses. Left to the framework's
        // teardown the timer is still pending with the tree already gone, and flutter_test asserts
        // no pending timers when a test ends. No SnackBar was shown here, so there is no
        // auto-dismiss timer to fast-forward past.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    // ── Repair mode (Task B6) ────────────────────────────────────────────────
    //
    // The queue refused a queued ticket over a reference that no longer resolves and held it out of
    // the retry sweeps. The wizard is where it gets fixed — and the one thing it must never do is
    // create a second LOCAL row or take the `PUT` route for a server ticket that has never existed.
    // Online it DOES send the corrected ticket, from here: that send was the missing half, and the
    // online test below is what pins it.
    Future<PendingTicket> seedRepairRow() async {
      await db
          .into(db.pendingTickets)
          .insert(
            PendingTicketsCompanion.insert(
              id: 'pt-repair',
              createdAt: DateTime.utc(2026, 6, 1),
              title: 'Perdita idrica',
              customerId: 'cust-gone',
              locationId: 'loc-1',
              statusId: 1,
              typeId: 1,
              state: const Value('failed'),
              error: const Value(
                'Non trovato sul server. Potrebbe essere stato eliminato.',
              ),
              repairableField: const Value('customerId'),
            ),
          );
      return db.select(db.pendingTickets).getSingle();
    }

    /// Walks the seeded repair to the "Salva correzione" tap. The one thing every repair shares,
    /// online or offline, is the wizard journey; only what happens at the save differs.
    Future<void> walkRepairToSave(WidgetTester tester) async {
      // Step 1: the Cliente field is empty — that is the field the server refused — and the notice
      // above it says as much.
      expect(find.text('Correggi intervento'), findsOneWidget);
      expect(
        find.text('Il riferimento non è più valido: scegline un altro'),
        findsOneWidget,
      );

      // Re-pick a live customer. The references scoped to the customer being dropped go with it —
      // the sede too, which is why it is re-picked below rather than assumed to survive.
      await tester.tap(find.byKey(const ValueKey('cliente-null')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Acme Srl').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AppButton>(find.widgetWithText(AppButton, 'Avanti'))
            .onPressed,
        isNull,
        reason: 'the sede was cleared with the customer that owned it',
      );

      // Pick a sede of the new customer, and only then is step 1 valid again. Naming the sede
      // explicitly is the point: the row happens to carry `loc-1`, which this fixture's own customer
      // owns, so leaving it to chance would let the assertion pass for a reason the wizard never
      // promised.
      await tester.tap(find.byKey(const ValueKey('sede-null')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sede Milano').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AppButton>(find.widgetWithText(AppButton, 'Avanti'))
            .onPressed,
        isNotNull,
        reason: 'a live customer and a sede of theirs — step 1 is valid again',
      );

      await tester.tap(find.text('Avanti'));
      await tester.pumpAndSettle();

      // Step 2 arrived with the ticket's own title and type — nothing was retyped.
      expect(find.text('Perdita idrica'), findsOneWidget);
      await tester.tap(find.text('Avanti'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Avanti'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.widgetWithText(AppButton, 'Salva correzione'),
        300,
      );
      tester
          .widget<AppButton>(find.widgetWithText(AppButton, 'Salva correzione'))
          .onPressed!();
      await tester.pumpAndSettle();
    }

    testWidgets(
      'a repair writes the correction back onto the rejected row and sends it — one row, no PUT',
      (tester) async {
        final rejected = await seedRepairRow();

        // The corrected ticket is accepted this time.
        when(
          () => mockDio.post<Map<String, dynamic>>(
            '/api/tickets',
            data: any(named: 'data'),
          ),
        ).thenAnswer(
          (_) async => Response<Map<String, dynamic>>(
            data: {'id': 'server-ticket-1'},
            statusCode: 200,
            requestOptions: RequestOptions(path: '/api/tickets'),
          ),
        );

        await tester.pumpWidget(
          ProviderScope(retry: (_, _) => null, 
            overrides: [
          domainLexiconTestOverride,
              appDatabaseProvider.overrideWithValue(db),
              dioProvider.overrideWithValue(mockDio),
              isOnlineProvider.overrideWithValue(true),
            ],
            child: localizedMaterialApp(home: NewTicketFormScreen(repairRow: rejected)),
          ),
        );
        await tester.pumpAndSettle();

        await walkRepairToSave(tester);

        // One row, the same row — the repair UPDATEd it, it did not insert beside it.
        final rows = await db.select(db.pendingTickets).get();
        expect(rows, hasLength(1), reason: 'a repair is not a second ticket');
        expect(rows.single.id, 'pt-repair');
        expect(
          rows.single.customerId,
          'cust-1',
          reason: 'the corrected reference was written back',
        );
        expect(rows.single.repairableField, isNull);
        expect(
          rows.single.state,
          'submitted',
          reason: 'online, the repair sends the ticket now — the toast is not an empty promise',
        );

        // Exactly one create, carrying the CORRECTED payload and the row's own id as the dedup key.
        // The old `verifyNever(post)` sat here and is precisely what locked the bug in: it asserted
        // the ticket was never sent, which is the defect, not the contract.
        final posted =
            verify(
                  () => mockDio.post<Map<String, dynamic>>(
                    '/api/tickets',
                    data: captureAny(named: 'data'),
                  ),
                ).captured.single
                as Map;
        expect(posted['customerId'], 'cust-1');
        expect(posted['clientId'], 'pt-repair');

        // A PUT would reach for a server ticket that has never existed.
        verifyNever(
          () => mockDio.put<Map<String, dynamic>>(
            any(),
            data: any(named: 'data'),
          ),
        );

        expect(
          find.textContaining('Ticket creato con successo'),
          findsOneWidget,
        );
        await flushSnackBarTimer(tester);
        await _unmount(tester);
      },
    );

    testWidgets(
      'a repair never re-sends a template the catalogue no longer offers',
      (tester) async {
        // The row was queued when its template was still on offer; the catalogue has since retired it,
        // so the picker no longer shows it — but the id is still sitting in the row this repair
        // re-sends, and a repair writes the form's values back over the row. Left alone, the server
        // answers that template with a 400 whose body carries no `field`, and the create queue can only
        // classify a 404-with-field as repairable: the row would retry forever. So the send must drop
        // it, and the row must not keep it either.
        await db
            .into(db.maintenanceTemplates)
            .insert(
              MaintenanceTemplatesCompanion.insert(
                id: 'tpl-live',
                origin: 'System',
                name: 'Caldaia',
                latestPublishedVersion: const Value(1),
              ),
            );
        await seedRepairRow();
        await (db.update(
          db.pendingTickets,
        )..where((r) => r.id.equals('pt-repair'))).write(
          const PendingTicketsCompanion(
            maintenanceTemplateId: Value('tpl-gone'),
          ),
        );
        final stale = await db.select(db.pendingTickets).getSingle();
        expect(
          stale.maintenanceTemplateId,
          'tpl-gone',
          reason: 'the row really does carry the retired id, so the drop below is not vacuous',
        );

        when(
          () => mockDio.post<Map<String, dynamic>>(
            '/api/tickets',
            data: any(named: 'data'),
          ),
        ).thenAnswer(
          (_) async => Response<Map<String, dynamic>>(
            data: {'id': 'server-ticket-1'},
            statusCode: 200,
            requestOptions: RequestOptions(path: '/api/tickets'),
          ),
        );

        await tester.pumpWidget(
          ProviderScope(retry: (_, _) => null, 
            overrides: [
          domainLexiconTestOverride,
              appDatabaseProvider.overrideWithValue(db),
              dioProvider.overrideWithValue(mockDio),
              isOnlineProvider.overrideWithValue(true),
            ],
            child: localizedMaterialApp(home: NewTicketFormScreen(repairRow: stale)),
          ),
        );
        await tester.pumpAndSettle();

        await walkRepairToSave(tester);

        final posted =
            verify(
                  () => mockDio.post<Map<String, dynamic>>(
                    '/api/tickets',
                    data: captureAny(named: 'data'),
                  ),
                ).captured.single
                as Map;
        expect(
          posted.containsKey('maintenanceTemplateId'),
          isFalse,
          reason: 'a template the catalogue does not offer is left to the server to resolve, not sent',
        );

        final row = await db.select(db.pendingTickets).getSingle();
        expect(
          row.maintenanceTemplateId,
          isNull,
          reason: 'nor kept on the row, where the next sweep would send it straight from the row',
        );

        await flushSnackBarTimer(tester);
        await _unmount(tester);
      },
    );

    testWidgets(
      'a repair made offline is queued, not sent — and promises the automatic send',
      (tester) async {
        final rejected = await seedRepairRow();

        await tester.pumpWidget(
          ProviderScope(retry: (_, _) => null, 
            overrides: [
          domainLexiconTestOverride,
              appDatabaseProvider.overrideWithValue(db),
              dioProvider.overrideWithValue(mockDio),
              isOnlineProvider.overrideWithValue(false),
            ],
            child: localizedMaterialApp(home: NewTicketFormScreen(repairRow: rejected)),
          ),
        );
        await tester.pumpAndSettle();

        await walkRepairToSave(tester);

        // Nothing left the device.
        verifyNever(
          () => mockDio.post<Map<String, dynamic>>(
            any(),
            data: any(named: 'data'),
          ),
        );

        final rows = await db.select(db.pendingTickets).get();
        expect(rows, hasLength(1), reason: 'a repair is not a second ticket');
        expect(rows.single.id, 'pt-repair');
        expect(rows.single.customerId, 'cust-1');
        expect(rows.single.repairableField, isNull);
        expect(
          rows.single.state,
          'pendingSync',
          reason: 'a never-sent correction is queued for the reconnect, not left showing the 404',
        );

        expect(
          find.textContaining('verrà inviato automaticamente'),
          findsOneWidget,
        );
        await flushSnackBarTimer(tester);
        await _unmount(tester);
      },
    );

    testWidgets('the default status is the one flagged isDefault, not the first row SQLite happens to '
        'return', (tester) async {
      // setUp already inserted status id 1 ("Aperto") with isDefault: false (the schema's own
      // column default). Insert a second status, flagged isDefault, with a HIGHER id — so it is
      // NOT the first row a no-ORDER-BY query returns. Before the fix, `_applyDefaultStatus`
      // picked `statusMap.entries.firstOrNull`, which — for a freshly-inserted table with no
      // deletes — is SQLite's rowid order, i.e. id 1 ("Aperto"), regardless of which status is
      // actually flagged as the tenant's default. This proves the fix reads `isDefault` instead.
      await db
          .into(db.ticketStatuses)
          .insert(
            TicketStatusesCompanion.insert(
              id: const Value(2),
              tenantId: 'tenant-1',
              name: 'Assegnato',
              isDefault: const Value(true),
            ),
          );

      await tester.pumpWidget(buildLauncher(isOnline: false));
      await tester.pumpAndSettle();
      await fillWizardAndReachRiepilogo(tester);
      await tapCreaTicket(tester);

      final rows = await db.select(db.pendingTickets).get();
      expect(rows.single.statusId, 2);

      await flushSnackBarTimer(tester);
      await _unmount(tester);
    });

    testWidgets(
      'a ticket created offline survives and is sent once the queue is flushed on reconnect',
      (tester) async {
        await tester.pumpWidget(buildLauncher(isOnline: false));
        await tester.pumpAndSettle();
        await fillWizardAndReachRiepilogo(tester);
        await tapCreaTicket(tester);
        await flushSnackBarTimer(tester);

        final queued = await db.select(db.pendingTickets).get();
        expect(queued.single.state, 'pendingSync');

        // Reconnect: the server now accepts the create. The backend returns the shared
        // BasicPkResponse — {"id": ...} — not {"ticketId": ...}; see ticket_api_client_test.dart.
        when(
          () => mockDio.post<Map<String, dynamic>>(
            any(),
            data: any(named: 'data'),
          ),
        ).thenAnswer(
          (_) async => Response(
            requestOptions: RequestOptions(path: '/api/tickets'),
            data: {'id': 'server-ticket-1'},
            statusCode: 200,
          ),
        );

        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
          domainLexiconTestOverride,
            appDatabaseProvider.overrideWithValue(db),
            dioProvider.overrideWithValue(mockDio),
          ],
        );
        addTearDown(container.dispose);

        // This is exactly what the reconnect watcher calls in the real app
        // (TicketCreationQueueWatcher.initTicketCreationQueueWatcher).
        await container.read(ticketCreationQueueProvider).processAll();

        final synced = await db.select(db.pendingTickets).get();
        expect(synced.single.state, 'submitted');
        expect(synced.single.serverTicketId, 'server-ticket-1');
        await _unmount(tester);
      },
    );
  });
}
