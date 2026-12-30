import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/constants/catalog_constants.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/features/materiali/unita_misura_providers.dart';

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  test('the nine before the first sync, the company codes in order after', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(overrides: [appDatabaseProvider.overrideWithValue(db)]);
    addTearDown(container.dispose);
    final seen = <List<String>>[];
    container.listen(unitaMisuraProvider, (_, next) {
      if (next.value case final codes?) seen.add(codes);
    }, fireImmediately: true);

    await pumpEventQueue();
    expect(seen.last, kUnitOfMeasureOptions);

    await db.batch(
      (b) => b.insertAll(db.unitaMisuraLocali, [
        UnitaMisuraLocaliCompanion.insert(codice: 'Tanica', descrizione: 'Tanica', ordine: 1),
        UnitaMisuraLocaliCompanion.insert(codice: 'pz', descrizione: 'Pezzi', ordine: 0),
      ]),
    );
    await pumpEventQueue();
    expect(seen.last, ['pz', 'Tanica']);
  });

  test('codes compare by letters and digits, superscripts read as digits', () {
    expect(unitaChiave('Pz.'), unitaChiave('pz'));
    expect(unitaChiave(' m² '), 'm2');
    expect(unitaChiave('m³'), 'm3');
    expect(unitaChiave('m2'), isNot(unitaChiave('mt')));
    expect(unitaChiave('%'), '%');
  });

  test('a stored spelling takes its code\'s place, so it is neither lost nor doubled', () {
    expect(materialeSelectOptions(['pz', 'kg'], 'PZ.'), ['PZ.', 'kg']);
    expect(materialeSelectOptions(['pz', 'm2'], 'm²'), ['pz', 'm²']);
    expect(materialeSelectOptions(['pz', 'kg'], 'kg'), ['pz', 'kg']);
    expect(materialeSelectOptions(['pz'], 'rotolo'), ['pz', 'rotolo']);
    expect(materialeSelectOptions(['pz'], null), ['pz']);
  });
}
