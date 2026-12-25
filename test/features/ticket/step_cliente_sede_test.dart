// dart format width=100
// test/features/ticket/step_cliente_sede_test.dart
//
// Step 1's two reference pickers are shared by two wizards with different powers: the create
// wizard can move both, and `EditTicketScreen`'s two-step mini-wizard can move neither — its PUT
// (`UpdateTicketRequest`) carries no `ContractId` and applies a commessa set-only. These tests pin
// the two flags that let the step say so instead of offering picks the save would drop.

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';
import 'package:tasktap_mobile/data/api/dio_client.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/features/ticket/new_ticket_form_state.dart';
import 'package:tasktap_mobile/features/ticket/steps/read_only_caption.dart';
import 'package:tasktap_mobile/features/ticket/steps/step_cliente_sede.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';

class MockDio extends Mock implements Dio {}

/// The step is stateless about its own selection — it hands every change up through `onChanged` —
/// so the tests need a small owner that feeds the new [NewTicketFormState] back in, exactly the way
/// `NewTicketFormScreen._onFormChanged` does.
class _ClienteSedeHarness extends StatefulWidget {
  const _ClienteSedeHarness({
    super.key,
    required this.initialState,
    this.contractEditable = true,
    this.commessaClearable = true,
    this.prefillAgentFromCustomer = true,
  });

  final NewTicketFormState initialState;
  final bool contractEditable;
  final bool commessaClearable;
  final bool prefillAgentFromCustomer;

  @override
  State<_ClienteSedeHarness> createState() => _ClienteSedeHarnessState();
}

class _ClienteSedeHarnessState extends State<_ClienteSedeHarness> {
  late NewTicketFormState _state = widget.initialState;

  /// What the step is currently holding — the state a refusal must leave untouched.
  NewTicketFormState get state => _state;

  /// Every state the step handed up. A refusal must leave this empty — that is what makes it a
  /// refusal rather than a state change nobody noticed.
  final List<NewTicketFormState> changes = [];

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: StepClienteSede(
          state: _state,
          contractEditable: widget.contractEditable,
          commessaClearable: widget.commessaClearable,
          prefillAgentFromCustomer: widget.prefillAgentFromCustomer,
          onChanged: (s) {
            changes.add(s);
            setState(() => _state = s);
          },
        ),
      ),
    );
  }
}

/// The key the picker's underlying lookup field carries, derived from its label — see
/// [ReferencePickerField.fieldKey].
const _contrattoField = ValueKey('reference-picker-contratto');
const _commessaField = ValueKey('reference-picker-commessa');

/// The Commessa field's own key: the epoch the step bumps when it changes the commessa on purpose
/// (`StepClienteSede._commessaPickerEpoch`) — a pick, a refused clear, a customer change. The value
/// it is showing is deliberately *not* part of the key: the picker reports a pick released by editing
/// the text as a null selection, so a key built from the value could not tell a commit from a
/// keystroke and would rebuild the field mid-word, wiping what the technician had just typed.
ValueKey<String> commessaFieldKey([int epoch = 0]) => ValueKey('commessa-$epoch');

/// As [commessaFieldKey], for the Contratto field (`StepClienteSede._contractPickerEpoch`).
ValueKey<String> contrattoFieldKey([int epoch = 0]) => ValueKey('contratto-$epoch');

void main() {
  late AppDatabase db;
  late MockDio mockDio;

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    registerFallbackValue(RequestOptions(path: '/'));
  });

  setUp(() async {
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
    // The customer's references, as a sync would have written them.
    await db
        .into(db.contracts)
        .insert(
          ContractsCompanion.insert(
            id: 'ctr-1',
            tenantId: 'tenant-1',
            createdAt: DateTime.utc(2026, 1, 1),
            name: 'Contratto Annuale',
            customerId: 'cust-1',
            startDate: DateTime.utc(2026, 1, 1),
          ),
        );
    for (final c in [
      ('com-1', 'COM-001', 'Rifacimento bagno'),
      ('com-2', 'COM-002', 'Manutenzione caldaie'),
    ]) {
      await db
          .into(db.commesse)
          .insert(
            CommesseCompanion.insert(
              id: c.$1,
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              codice: c.$2,
              customerId: const Value('cust-1'),
              descrizione: Value(c.$3),
            ),
          );
    }
  });

  tearDown(() => db.close());

  /// A ticket that really carries a contract and a commessa — the state edit mode seeds.
  const seeded = NewTicketFormState(
    customerId: 'cust-1',
    locationId: 'loc-1',
    title: 'Perdita idrica',
    typeId: 1,
    statusId: 1,
    contractId: 'ctr-1',
    commessaId: 'com-1',
  );

  Future<GlobalKey<_ClienteSedeHarnessState>> pumpStep(
    WidgetTester tester, {
    NewTicketFormState state = seeded,
    bool contractEditable = true,
    bool commessaClearable = true,
    bool prefillAgentFromCustomer = true,
  }) async {
    final key = GlobalKey<_ClienteSedeHarnessState>();
    await tester.pumpWidget(
      ProviderScope(retry: (_, _) => null, 
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(mockDio),
          isOnlineProvider.overrideWithValue(true),
        ],
        child: _ClienteSedeHarness(
          key: key,
          initialState: state,
          contractEditable: contractEditable,
          commessaClearable: commessaClearable,
          prefillAgentFromCustomer: prefillAgentFromCustomer,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return key;
  }

  /// The customer the customer-change branch switches to. Inserted per test — `setUp` builds a fresh
  /// database for each one.
  Future<void> insertSecondCustomer() async {
    await db
        .into(db.customers)
        .insert(
          CustomersCompanion.insert(
            id: 'cust-2',
            tenantId: 'tenant-1',
            createdAt: DateTime.utc(2026, 1, 1),
            companyName: 'Beta Spa',
          ),
        );
  }

  /// Switch the Cliente field to Beta Spa: open it, type enough to suggest it, take the suggestion.
  Future<void> selectBetaSpa(WidgetTester tester) async {
    final clienteField = find.byKey(const ValueKey('cliente-cust-1'));
    await tester.tap(clienteField);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(of: clienteField, matching: find.byType(TextFormField)),
      'Beta',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Beta Spa').last);
    await tester.pumpAndSettle();
  }

  /// The X on a resolved field — the only gesture that releases a pick.
  Finder clearButtonOf(Key fieldKey) =>
      find.descendant(of: find.byKey(fieldKey), matching: find.byType(IconButton));

  /// What a picker's text box currently holds. Read off the field's own [EditableText] rather than
  /// through `find.text`: a focused picker offers suggestions out of the mirror, so the text typed
  /// into it and the suggestion row that matches it are two widgets with the same string, and only
  /// one of them is the field.
  String fieldText(WidgetTester tester, Key fieldKey) => tester
      .widget<EditableText>(
        find.descendant(of: find.byKey(fieldKey), matching: find.byType(EditableText)),
      )
      .controller
      .text;

  /// Unmount inside the body and let the frame after it settle — same two lines the sibling step
  /// tests end on: the ProviderScope disposes its container here, which cancels the drift stream
  /// queries and arms drift's zero-duration stream-removal timer, both of which have to happen
  /// under this test's own pumps.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  // ── Contratto: drawn, never offered ─────────────────────────────────────────

  testWidgets('contractEditable: false still shows the contract, with the reason under it', (
    tester,
  ) async {
    await pumpStep(tester, contractEditable: false);

    // The record's real contract is on screen — a read-only field that showed nothing would be a
    // second lie in place of the first.
    expect(find.text('Contratto Annuale'), findsOneWidget);
    expect(find.text(kReadOnlyFieldCaption), findsOneWidget);

    // Read-only the way the picker already means it: an absorbing pointer, so neither a tap nor a
    // keystroke reaches the field. Matched on `absorbing` rather than on the type alone — the
    // framework puts non-absorbing `AbsorbPointer`s of its own in the tree.
    expect(
      find.ancestor(
        of: find.byKey(_contrattoField),
        matching: find.byWidgetPredicate((w) => w is AbsorbPointer && w.absorbing),
      ),
      findsOneWidget,
    );

    await unmount(tester);
  });

  testWidgets('contractEditable: false cannot be picked or typed into', (tester) async {
    final key = await pumpStep(tester, contractEditable: false);

    await tester.tap(find.byKey(_contrattoField), warnIfMissed: false);
    await tester.pumpAndSettle();

    // Nothing was handed up: a tap that changed the contract would be a change this screen cannot
    // save, which is the defect the flag exists to close.
    expect(key.currentState!.changes, isEmpty);
    expect(key.currentState!.state.contractId, 'ctr-1');

    await unmount(tester);
  });

  testWidgets('contractEditable (the default) leaves the contract editable', (tester) async {
    final key = await pumpStep(tester);

    // Guards the default: the create wizard's own contract pick must stay live.
    expect(find.text('Contratto Annuale'), findsOneWidget);
    expect(find.text(kReadOnlyFieldCaption), findsNothing);
    expect(
      find.ancestor(
        of: find.byKey(_contrattoField),
        matching: find.byWidgetPredicate((w) => w is AbsorbPointer && w.absorbing),
      ),
      findsNothing,
    );

    // Releasing the pick releases it in state, as before.
    await tester.tap(clearButtonOf(_contrattoField));
    await tester.pumpAndSettle();
    expect(key.currentState!.state.contractId, isNull);

    await unmount(tester);
  });

  // ── Commessa: picking is real, clearing is not ──────────────────────────────

  testWidgets('commessaClearable: false refuses the clear, says why, and changes nothing', (
    tester,
  ) async {
    final key = await pumpStep(tester, commessaClearable: false);

    expect(find.text('COM-001'), findsOneWidget);
    await tester.tap(clearButtonOf(commessaFieldKey()));
    await tester.pump();

    // Nothing was handed up at all, so the stored commessa survives a gesture that would otherwise
    // have dropped it — and, because the server applies a commessa set-only, a null that reached
    // the PUT would have been a removal that never happened.
    expect(key.currentState!.changes, isEmpty);
    expect(key.currentState!.state.commessaId, 'com-1');

    // And the refusal is said out loud: a field that just ignored the gesture is the bug.
    expect(find.text('La commessa non può essere rimossa da qui.'), findsOneWidget);

    await unmount(tester);
  });

  /// D1: the refusal is right, what followed it was not. A refusal deliberately changes no state, so
  /// nothing rebuilt the field and the box stayed empty — the technician saw no commessa over a
  /// record that still carried one, and what the save then sent contradicted the field. The stored
  /// code has to come back: the field is the thing that was wrong, so the field is what is asserted.
  testWidgets('a refused commessa clear puts the stored commessa back on the field', (tester) async {
    final key = await pumpStep(tester, commessaClearable: false);

    expect(find.text('COM-001'), findsOneWidget);
    await tester.tap(clearButtonOf(commessaFieldKey()));
    await tester.pump();

    // The refusal itself is unchanged: nothing was handed up, so the stored commessa survives...
    expect(key.currentState!.changes, isEmpty);
    expect(key.currentState!.state.commessaId, 'com-1');
    expect(find.text('La commessa non può essere rimossa da qui.'), findsOneWidget);

    // ...and the field no longer sits empty over it. The epoch bumped the key, the field was rebuilt
    // from the stored id, and the code is back on it, ticked as the resolved record it is.
    expect(find.byKey(commessaFieldKey(1)), findsOneWidget);
    expect(find.text('COM-001'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(commessaFieldKey(1)),
        matching: find.byIcon(LucideIcons.check),
      ),
      findsOneWidget,
    );

    await unmount(tester);
  });

  testWidgets('commessaClearable: false still allows picking a different commessa', (tester) async {
    final key = await pumpStep(tester, commessaClearable: false);

    // The field is not disabled — only the *release* is refused, so picking has to keep working end
    // to end. `AppLookupField` shows no suggestions for an already-resolved field until its text
    // changes (`_suggestions` returns nothing while `_selectedId != null`), so a pick starts by
    // typing: that releases the old pick, which is exactly the gesture that is now refused, and the
    // search still runs behind it.
    await tester.enterText(
      find.descendant(of: find.byKey(_commessaField), matching: find.byType(TextFormField)),
      'COM-002',
    );

    // Typing raises no refusal at all: the refusal belongs to the emptied box — the X — and this is
    // the pin for that. The pump comes first because the pin needs it: a toast is an overlay entry,
    // and an overlay entry builds on the *next* frame, so an assertion taken straight after
    // `enterText` — which pumps none — would pass whatever the keystroke had raised.
    await tester.pump();
    expect(find.text('La commessa non può essere rimossa da qui.'), findsNothing);

    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    await tester.tap(find.text('COM-002').last);
    await tester.pumpAndSettle();

    expect(key.currentState!.state.commessaId, 'com-2');

    await unmount(tester);
  });

  testWidgets('commessaClearable (the default) clears as it always did', (tester) async {
    final key = await pumpStep(tester);

    // Guards the default: the create wizard's own clear must not have been made a refusal.
    expect(find.text('COM-001'), findsOneWidget);
    await tester.tap(clearButtonOf(commessaFieldKey()));
    await tester.pumpAndSettle();

    expect(key.currentState!.state.commessaId, isNull);
    expect(find.text('La commessa non può essere rimossa da qui.'), findsNothing);

    await unmount(tester);
  });

  /// The picker's own tick marks a resolved field; a clear must not leave the tick behind over an
  /// empty box. Cheap sanity on the affordance the tests above drive.
  testWidgets('the resolved commessa field is ticked, not marked as free text', (tester) async {
    await pumpStep(tester);

    expect(
      find.descendant(
        of: find.byKey(commessaFieldKey()),
        matching: find.byIcon(LucideIcons.check),
      ),
      findsOneWidget,
    );

    await unmount(tester);
  });

  // ── The epoch key: what it is actually for ──────────────────────────────────

  /// The rebuild a customer change has to ask for now that the key is an epoch. Switching customer
  /// clears the commessa in *state* (it belongs to the customer being dropped), and `AppLookupField`
  /// never clears its own text on an update — only ever fills it in — so the step has to move the
  /// epoch for the field to be rebuilt from the state that no longer holds a commessa. Under the
  /// value key that rebuild came for free, which is exactly why removing the value from the key makes
  /// this test load-bearing.
  testWidgets('changing the customer takes the commessa off the field, not just out of state', (
    tester,
  ) async {
    await insertSecondCustomer();

    final key = await pumpStep(tester);
    expect(find.text('COM-001'), findsOneWidget);

    await selectBetaSpa(tester);

    expect(key.currentState!.state.customerId, 'cust-2');
    expect(key.currentState!.state.commessaId, isNull);
    // The epoch moved, so the field was rebuilt from that state...
    expect(find.byKey(commessaFieldKey(1)), findsOneWidget);
    expect(find.byKey(commessaFieldKey()), findsNothing);
    // ...and no longer claims a commessa the state does not hold.
    expect(find.text('COM-001'), findsNothing);

    await unmount(tester);
  });

  // ── The same epoch on the Contratto field ───────────────────────────────────

  /// D2: the customer-change branch sets `clearContractId` too (and so does emptying the Cliente
  /// field), and the Contratto field carried no key at all — so the previous customer's contract
  /// name stayed on the field over a null selection. Edit mode draws that field read-only, which is
  /// what made it worse than an editable field with the same defect: there was no gesture left that
  /// could have corrected it.
  testWidgets(
    'changing the customer takes the previous contract off the field, not just out of state',
    (tester) async {
      await insertSecondCustomer();

      final key = await pumpStep(tester);
      expect(find.byKey(contrattoFieldKey()), findsOneWidget);
      expect(find.text('Contratto Annuale'), findsOneWidget);

      await selectBetaSpa(tester);

      expect(key.currentState!.state.customerId, 'cust-2');
      expect(key.currentState!.state.contractId, isNull);
      // The customer change bumped the epoch, so the field was rebuilt empty rather than left
      // standing over a selection the record no longer points at.
      expect(find.byKey(contrattoFieldKey(1)), findsOneWidget);
      expect(find.text('Contratto Annuale'), findsNothing);

      await unmount(tester);
    },
  );

  /// The direction an epoch key could plausibly have broken: an ordinary pick on an empty field. The
  /// epoch moves on the commit, so a pick *does* rebuild the field — and that rebuild has to resolve
  /// the picked id to its name, not reset the field to blank over a real selection.
  testWidgets('a contract picked on the default build lands on the field', (tester) async {
    final key = await pumpStep(tester, state: seeded.copyWith(clearContractId: true));

    final contractField = find.byKey(_contrattoField);
    await tester.tap(contractField);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(of: contractField, matching: find.byType(TextFormField)),
      'Contratto Annuale',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Contratto Annuale').last);
    await tester.pumpAndSettle();

    expect(key.currentState!.state.contractId, 'ctr-1');
    expect(find.byKey(contrattoFieldKey(1)), findsOneWidget);
    expect(find.text('Contratto Annuale'), findsOneWidget);

    await unmount(tester);
  });

  // ── Typing over a resolved reference (default flags: the create wizard) ──────

  /// The direction a value key breaks. Releasing a pick by editing the text is the one way back to a
  /// suggestion list once a field holds a pick — and both these fields report that release as a null
  /// selection, which the create wizard turns into a cleared id. While the key carried the id, that
  /// cleared id *was* the wipe: the key moved, the subtree was rebuilt, and the character just typed
  /// went with it. `AppLookupField.didUpdateWidget` only ever fills text in and never clears it, so
  /// the field has to survive a state change it did not make.
  testWidgets('typing to search another commessa does not wipe what was typed', (tester) async {
    final key = await pumpStep(tester);

    final field = find.byKey(_commessaField);
    expect(find.text('COM-001'), findsOneWidget);
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(of: field, matching: find.byType(TextFormField)),
      'COM-002',
    );
    await tester.pumpAndSettle();

    // What survived is the *field's* text, so that is what is read: a bare `find.text('COM-002')`
    // would also count the suggestion row the mirror offers for what was typed — the list is open
    // while the field has focus — and cannot tell the two apart. The claim is about the field.
    expect(fieldText(tester, _commessaField), 'COM-002');

    // The other half of the same gesture, and the reason the key must not carry the value: that
    // release also took the id out of state. The field now holds a query with no tick, and a record
    // still holding the old commessa would be the two disagreeing — so the two have to hold together,
    // and this is the half a "the text survived" assertion would not notice going missing.
    expect(key.currentState!.state.commessaId, isNull);

    await unmount(tester);
  });

  /// As the commessa above, on the field whose release goes through the same null.
  testWidgets('typing to search another contract does not wipe what was typed', (tester) async {
    final key = await pumpStep(tester);

    final field = find.byKey(_contrattoField);
    expect(find.text('Contratto Annuale'), findsOneWidget);
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(of: field, matching: find.byType(TextFormField)),
      'Contratto Nuovo',
    );
    await tester.pumpAndSettle();

    expect(fieldText(tester, _contrattoField), 'Contratto Nuovo');
    expect(key.currentState!.state.contractId, isNull);

    await unmount(tester);
  });

  // ── Riferimento: pre-filled from the customer's agent ───────────────────────

  /// Beta Spa with whatever agent the test wants, and the mirrored agents a sync would have written.
  Future<void> insertBeta({String? agentId, List<String> mirroredAgents = const []}) async {
    await db
        .into(db.customers)
        .insert(
          CustomersCompanion.insert(
            id: 'cust-2',
            tenantId: 'tenant-1',
            createdAt: DateTime.utc(2026, 1, 1),
            companyName: 'Beta Spa',
            agentId: Value(agentId),
          ),
        );
    for (final id in mirroredAgents) {
      await db
          .into(db.agents)
          .insert(
            AgentsCompanion.insert(
              id: id,
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              nome: 'Agente $id',
            ),
          );
    }
  }

  testWidgets('picking a customer with a mirrored agent pre-fills Riferimento', (tester) async {
    await insertBeta(agentId: 'ag-1', mirroredAgents: ['ag-1']);
    final key = await pumpStep(tester);

    await selectBetaSpa(tester);

    expect(key.currentState!.state.customerId, 'cust-2');
    expect(key.currentState!.state.agentId, 'ag-1');
    expect(key.currentState!.state.autoFilledAgentId, 'ag-1');
    await unmount(tester);
  });

  testWidgets('a customer whose agent is not mirrored leaves Riferimento empty', (tester) async {
    // The agent id is on the customer, but this device holds no row to label it with: nothing is
    // pre-filled rather than a blank selection over an id the technician cannot see.
    await insertBeta(agentId: 'ag-missing');
    final key = await pumpStep(tester);

    await selectBetaSpa(tester);

    expect(key.currentState!.state.customerId, 'cust-2');
    expect(key.currentState!.state.agentId, isNull);
    await unmount(tester);
  });

  testWidgets('a customer without an agent leaves Riferimento empty', (tester) async {
    await insertBeta(mirroredAgents: ['ag-1']);
    final key = await pumpStep(tester);

    await selectBetaSpa(tester);

    expect(key.currentState!.state.agentId, isNull);
    await unmount(tester);
  });

  testWidgets('an agent the technician chose is not overwritten by the new customer', (
    tester,
  ) async {
    await insertBeta(agentId: 'ag-1', mirroredAgents: ['ag-1', 'ag-2']);
    final key = await pumpStep(tester, state: seeded.copyWith(agentId: 'ag-2'));

    await selectBetaSpa(tester);

    expect(key.currentState!.state.customerId, 'cust-2');
    expect(key.currentState!.state.agentId, 'ag-2');
    await unmount(tester);
  });

  testWidgets('a previous customer\'s pre-filled agent is replaced, or cleared when there is none', (
    tester,
  ) async {
    await insertBeta(agentId: 'ag-2', mirroredAgents: ['ag-1', 'ag-2']);
    final key = await pumpStep(
      tester,
      state: seeded.copyWith(agentId: 'ag-1', autoFilledAgentId: 'ag-1'),
    );

    await selectBetaSpa(tester);

    expect(key.currentState!.state.agentId, 'ag-2');
    await unmount(tester);
  });

  testWidgets('a previous pre-fill is cleared when the new customer has no agent', (tester) async {
    await insertBeta(mirroredAgents: ['ag-1']);
    final key = await pumpStep(
      tester,
      state: seeded.copyWith(agentId: 'ag-1', autoFilledAgentId: 'ag-1'),
    );

    await selectBetaSpa(tester);

    expect(key.currentState!.state.agentId, isNull);
    expect(key.currentState!.state.autoFilledAgentId, isNull);
    await unmount(tester);
  });

  testWidgets('edit mode (prefillAgentFromCustomer: false) never rewrites the reference', (
    tester,
  ) async {
    await insertBeta(agentId: 'ag-1', mirroredAgents: ['ag-1', 'ag-2']);
    final key = await pumpStep(
      tester,
      state: seeded.copyWith(agentId: 'ag-2'),
      prefillAgentFromCustomer: false,
    );

    await selectBetaSpa(tester);

    expect(key.currentState!.state.customerId, 'cust-2');
    expect(key.currentState!.state.agentId, 'ag-2');
    await unmount(tester);
  });

  testWidgets('edit mode leaves an empty reference empty', (tester) async {
    await insertBeta(agentId: 'ag-1', mirroredAgents: ['ag-1']);
    final key = await pumpStep(tester, prefillAgentFromCustomer: false);

    await selectBetaSpa(tester);

    expect(key.currentState!.state.agentId, isNull);
    await unmount(tester);
  });

  // ── Sede: searching never creates ──────────────────────────────────────────

  const noSede = NewTicketFormState(customerId: 'cust-1');
  final createRow = find.byKey(const ValueKey('crea-sede'));
  Finder sedeInput() => find.byType(TextFormField).at(1);
  String sedeText(WidgetTester tester) => tester
      .widget<EditableText>(find.descendant(of: sedeInput(), matching: find.byType(EditableText)))
      .controller
      .text;

  void stubCreate() {
    when(
      () => mockDio.post<Map<String, dynamic>>('/api/locations', data: any(named: 'data')),
    ).thenAnswer(
      (_) async => Response<Map<String, dynamic>>(
        data: {'id': 'loc-new'},
        statusCode: 200,
        requestOptions: RequestOptions(path: '/api/locations'),
      ),
    );
  }

  void verifyNoCreate() => verifyNever(
    () => mockDio.post<Map<String, dynamic>>(any(), data: any(named: 'data')),
  );

  testWidgets('a pause while searching the sede creates nothing', (tester) async {
    stubCreate();
    await pumpStep(tester, state: noSede);

    await tester.enterText(sedeInput(), 'via ro');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    verifyNoCreate();
    expect(createRow, findsOneWidget);
    expect(find.text('Crea nuova sede «via ro»'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('tapping the create row creates the sede once and selects it', (tester) async {
    stubCreate();
    final key = await pumpStep(tester, state: noSede);

    await tester.enterText(sedeInput(), 'Via Nuova 5');
    await tester.pumpAndSettle();
    await tester.tap(createRow);
    await tester.pumpAndSettle();

    final data =
        verify(
              () => mockDio.post<Map<String, dynamic>>(
                '/api/locations',
                data: captureAny(named: 'data'),
              ),
            ).captured.single
            as Map;
    expect(data['customerId'], 'cust-1');
    expect(data['name'], 'Via Nuova 5');
    expect(key.currentState!.state.locationId, 'loc-new');
    expect(sedeText(tester), 'Via Nuova 5');
    expect(createRow, findsNothing);
    await unmount(tester);
  });

  testWidgets('no create row for the exact name of a sede the customer already has', (tester) async {
    await pumpStep(tester, state: noSede);

    await tester.enterText(sedeInput(), 'sede milano');
    await tester.pumpAndSettle();

    expect(createRow, findsNothing);
    await unmount(tester);
  });

  testWidgets('typing over a chosen sede releases it and keeps the typed text', (tester) async {
    final key = await pumpStep(tester);

    await tester.enterText(sedeInput(), 'Sede Mil');
    await tester.pumpAndSettle();

    expect(key.currentState!.state.locationId, isNull);
    expect(sedeText(tester), 'Sede Mil');
    expect(createRow, findsOneWidget);
    await unmount(tester);
  });

  testWidgets('changing the customer drops the half-typed sede', (tester) async {
    await insertSecondCustomer();
    await pumpStep(tester, state: noSede);

    await tester.enterText(sedeInput(), 'Via Ro');
    await tester.pumpAndSettle();
    await selectBetaSpa(tester);

    expect(sedeText(tester), isEmpty);
    expect(createRow, findsNothing);
    await unmount(tester);
  });
}
