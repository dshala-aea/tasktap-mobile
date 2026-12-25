// A report created by "Nuovo" and left as it was is not kept (UX audit D24). Anything the
// technician put in it keeps it.

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/reports/draft_report_repository.dart';
import 'package:tasktap_mobile/features/rapportino/create_draft.dart';
import 'package:tasktap_mobile/presentation/providers/report_editor_providers.dart';
import 'package:tasktap_mobile/presentation/providers/strumenti_selection_providers.dart';

void main() {
  late AppDatabase db;
  late DraftReportRepository repo;
  late DraftReport fresh;

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = DraftReportRepository(db);
    await repo.createDraft(
      DraftReportsCompanion.insert(
        id: 'r1',
        tenantId: 't',
        createdAt: DateTime.utc(2026, 6, 1),
        title: '',
        insertedUserId: 'u1',
        locationId: '',
        isLocalOnly: const Value(true),
      ),
    );
    fresh = (await repo.getDraft('r1'))!;
  });

  tearDown(() => db.close());

  Future<void> patch(DraftReportsCompanion c) =>
      (db.update(db.draftReports)..where((r) => r.id.equals('r1'))).write(c);

  Future<bool> kept() async {
    await discardDraftIfUntouched(repo, fresh);
    return await repo.getDraft('r1') != null;
  }

  Future<void> seedKit() async {
    await db
        .into(db.strumenti)
        .insert(
          StrumentiCompanion.insert(
            id: 's1',
            name: 'Multimetro',
            matricola: 'm1',
            isMine: const Value(true),
          ),
        );
  }

  Future<void> addInstrument({bool acknowledged = false}) => repo.upsertLocalStrumento(
    ReportStrumentiCompanion.insert(
      id: 'r1-s1',
      reportId: 'r1',
      strumentoId: const Value('s1'),
      name: 'Multimetro',
      matricola: 'm1',
      expiredAcknowledged: Value(acknowledged),
      isLocal: const Value(true),
    ),
  );

  test('an untouched draft is removed', () async {
    expect(await kept(), isFalse);
  });

  test('automatic GPS, autosave time and the prefilled kit do not count', () async {
    await seedKit();
    await addInstrument();
    await patch(
      DraftReportsCompanion(
        updatedAt: Value(DateTime.utc(2026, 6, 2)),
        metadataJson: const Value('{"gpsLatitude":45.1,"gpsLongitude":9.1}'),
        strumentiPrefilled: const Value(true),
      ),
    );
    expect(await kept(), isFalse);
  });

  // The editor rewrites the whole header when the silent GPS fix lands.
  test('what the real editor saves on its own does not count', () async {
    final notifier = ReportEditorNotifier(
      initialState: const ReportEditorState(reportId: 'r1', isLoading: true),
      repo: repo,
    );
    addTearDown(notifier.dispose);
    for (var i = 0; i < 100 && notifier.state.isLoading; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    notifier.setGps(45.1, 9.1);
    for (var i = 0; i < 100 && (await repo.getDraft('r1'))!.metadataJson == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect((await repo.getDraft('r1'))!.metadataJson, isNotNull);

    expect(await kept(), isFalse);
  });

  final changes = <String, DraftReportsCompanion>{
    'a title': const DraftReportsCompanion(title: Value('Caldaia')),
    'a typed site': const DraftReportsCompanion(
      metadataJson: Value('{"locationFreeText":"Via Roma"}'),
    ),
    'no materials confirmed': const DraftReportsCompanion(materialiNotRequired: Value(true)),
    'a send in progress': const DraftReportsCompanion(submissionState: Value('readyToSubmit')),
    'unreadable metadata': const DraftReportsCompanion(metadataJson: Value('{"a":')),
  };
  for (final entry in changes.entries) {
    test('${entry.key} keeps it', () async {
      await patch(entry.value);
      expect(await kept(), isTrue);
    });
  }

  test('a technician row keeps it', () async {
    await repo.upsertStaff(
      ReportStaffTableCompanion.insert(
        id: 'st1',
        tenantId: 't',
        createdAt: DateTime.utc(2026, 6, 1),
        reportId: 'r1',
        userId: 'u1',
      ),
    );
    expect(await kept(), isTrue);
  });

  test('a removed kit instrument keeps it', () async {
    await seedKit();
    await patch(const DraftReportsCompanion(strumentiPrefilled: Value(true)));
    expect(await kept(), isTrue);
  });

  Future<ReportEditorNotifier> editor() async {
    final notifier = ReportEditorNotifier(
      initialState: const ReportEditorState(reportId: 'r1', isLoading: true),
      repo: repo,
    );
    addTearDown(notifier.dispose);
    for (var i = 0; i < 100 && notifier.state.isLoading; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return notifier;
  }

  // "Annulla" is still on screen after the row is gone: the draft has to stay.
  test('a material added and removed keeps it', () async {
    final notifier = await editor();
    await notifier.addMateriale(
      const MaterialeRow(id: 'm1', reportId: 'r1', freeTextName: 'Guarnizione', quantity: 1),
    );
    await notifier.removeMateriale('m1');
    expect(await kept(), isTrue);
  });

  test('an instrument added and removed keeps it', () async {
    await db
        .into(db.strumenti)
        .insert(StrumentiCompanion.insert(id: 's2', name: 'Pinza', matricola: 'm2'));
    final notifier = StrumentiSelectionNotifier(repo: repo, reportId: 'r1');
    addTearDown(notifier.dispose);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await notifier.add('s2');
    await notifier.remove('s2');
    expect(await kept(), isTrue);
  });

  test('an acknowledged instrument keeps it', () async {
    await seedKit();
    await addInstrument(acknowledged: true);
    expect(await kept(), isTrue);
  });
}
