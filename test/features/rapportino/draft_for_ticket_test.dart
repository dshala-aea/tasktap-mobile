// dart format width=100
// test/features/rapportino/draft_for_ticket_test.dart
//
// "Crea rapporto" used to mint a second Bozza for a ticket that already had one. These cover the
// query that notices the existing draft and the dialog that asks what to do about it.

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tasktap_mobile/data/ai/ai_api_client.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart' show appDatabaseProvider;
import 'package:tasktap_mobile/features/rapportino/apply_confirmed_draft.dart';
import 'package:tasktap_mobile/features/rapportino/draft_for_ticket.dart';
import 'package:tasktap_mobile/presentation/providers/auth_providers.dart';

Future<void> _seedDraft(
  AppDatabase db, {
  required String id,
  String? ticketId = 'tk1',
  String stato = 'Bozza',
  String submissionState = 'draft',
  DateTime? updatedAt,
  bool isLocalOnly = true,
}) => db
    .into(db.draftReports)
    .insert(
      DraftReportsCompanion.insert(
        id: id,
        tenantId: 't1',
        createdAt: DateTime.utc(2026, 6, 1),
        title: 'Bozza $id',
        insertedUserId: 'u1',
        locationId: '',
        ticketId: Value(ticketId),
        stato: Value(stato),
        submissionState: Value(submissionState),
        updatedAt: Value(updatedAt),
        isLocalOnly: Value(isLocalOnly),
      ),
    );

/// Applies one confirm for [sessionId] and returns the created/reused report id.
Future<String?> _applyConfirm(
  WidgetTester tester,
  ProviderContainer container, {
  required String sessionId,
  String ticketId = 'tk1',
}) async {
  String? result;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) => ElevatedButton(
            onPressed: () async {
              result = await applyConfirmedDraft(
                ref,
                response: AiConversationConfirmResponse(title: 'Bozza AI', ticketId: ticketId),
                sessionId: sessionId,
              );
            },
            child: const Text('go'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('go'));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  group('editableDraftsForTicket', () {
    test('returns only editable Bozze of that ticket, newest first', () async {
      await _seedDraft(db, id: 'old', updatedAt: DateTime.utc(2026, 6, 1));
      await _seedDraft(db, id: 'new', updatedAt: DateTime.utc(2026, 6, 5));
      await _seedDraft(db, id: 'sent', stato: 'Inviato');
      // Submitted on this device, `stato` not yet flipped by the next sync: reopening it would
      // re-open a report the server already holds.
      await _seedDraft(db, id: 'submitted', submissionState: 'submitted');
      await _seedDraft(db, id: 'other-ticket', ticketId: 'tk2');
      await _seedDraft(db, id: 'no-ticket', ticketId: null);

      final drafts = await editableDraftsForTicket(db, 'tk1');
      expect(drafts.map((d) => d.id), ['new', 'old']);
    });

    test(
      'a server-authored Bozza counts too — the check must see sync rows, not just local ones',
      () async {
        await _seedDraft(db, id: 'server', isLocalOnly: false);
        final drafts = await editableDraftsForTicket(db, 'tk1');
        expect(drafts.single.id, 'server');
      },
    );

    test('no drafts for the ticket returns empty', () async {
      await _seedDraft(db, id: 'x', ticketId: 'tk9');
      expect(await editableDraftsForTicket(db, 'tk1'), isEmpty);
    });
  });

  group('askAboutExistingDraft', () {
    /// Pumps a host that runs the dialog and records what it answered.
    Future<void> host(
      WidgetTester tester,
      List<DraftReport> drafts,
      void Function(ExistingDraftChoice?) record,
    ) async {
      await tester.pumpWidget(
        _DialogHost(
          onRun: (ctx) async {
            record(await askAboutExistingDraft(ctx, drafts: drafts));
          },
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<DraftReport> one() async {
      await _seedDraft(db, id: 'a', updatedAt: DateTime.utc(2026, 6, 1));
      return (await editableDraftsForTicket(db, 'tk1')).single;
    }

    testWidgets('names the existing draft rather than a bare count', (tester) async {
      final d = await one();
      await host(tester, [d], (_) {});
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text('Bozza già presente'), findsOneWidget);
      expect(find.textContaining('«Bozza a»'), findsOneWidget);
    });

    testWidgets('Apri bozza and Crea nuova answer distinctly', (tester) async {
      final d = await one();
      for (final (label, expected) in [
        ('Apri bozza', ExistingDraftChoice.openExisting),
        ('Crea nuova', ExistingDraftChoice.createNew),
      ]) {
        ExistingDraftChoice? result;
        await host(tester, [d], (v) => result = v);
        await tester.tap(find.text('go'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(result, expected);
      }
    });

    testWidgets('a dismissed dialog answers cancelled, so nothing is created', (tester) async {
      final d = await one();
      ExistingDraftChoice? result;
      await host(tester, [d], (v) => result = v);
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5)); // the barrier
      await tester.pumpAndSettle();
      expect(result, ExistingDraftChoice.cancelled);
    });
  });

  /// Confirming the same session twice must land in the report the first confirm wrote, not mint a
  /// second one. `applyConfirmedDraft` binds the session to the report it creates, so the existing
  /// linked-report lookup at the top of the function finds it on the retry and applies into it.
  /// (The ticket-level guard the manual entries use is deliberately not part of the confirm path —
  /// commit 8449df43 — so this pins session reuse, not a new dedupe mechanism.)
  testWidgets('re-confirming the same session reuses the draft it already wrote', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        internalUserIdProvider.overrideWith((ref) async => 'internal-guid-2'),
      ],
    );
    addTearDown(container.dispose);

    final first = await _applyConfirm(tester, container, sessionId: 'sess-dupe');
    expect(first, isNotNull);
    final second = await _applyConfirm(tester, container, sessionId: 'sess-dupe');

    expect(second, first, reason: 'the second confirm resolves into the report it already wrote');
    final rows = await db.select(db.draftReports).get();
    expect(rows, hasLength(1), reason: 'one Bozza for the session, not two');
    expect(
      (await editableDraftsForTicket(db, 'tk1')).map((d) => d.id),
      [first],
      reason:
          'the manual-entry guard can see the AI-authored Bozza; the confirm path itself does not '
          'consult it (8449df43)',
    );
  });

  /// The deliberate counterpart: a NEW session for the same ticket is a new intent, so it mints a
  /// new Bozza. This pins `8449df43`'s decision that confirm never runs the manual-entry guard —
  /// dedupe is session-scoped, not ticket-scoped.
  testWidgets('a new session for the same ticket creates a second draft', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        internalUserIdProvider.overrideWith((ref) async => 'internal-guid-2'),
      ],
    );
    addTearDown(container.dispose);

    final first = await _applyConfirm(tester, container, sessionId: 'sess-a');
    final second = await _applyConfirm(tester, container, sessionId: 'sess-b');

    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(second, isNot(first));
    expect(await db.select(db.draftReports).get(), hasLength(2));
  });
}

class _DialogHost extends StatelessWidget {
  const _DialogHost({required this.onRun});

  final Future<void> Function(BuildContext ctx) onRun;

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Builder(
      builder: (ctx) => Scaffold(
        body: Center(
          child: ElevatedButton(onPressed: () => onRun(ctx), child: const Text('go')),
        ),
      ),
    ),
  );
}
