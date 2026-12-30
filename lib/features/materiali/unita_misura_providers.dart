import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/catalog_constants.dart';
import '../../data/sync/sync_service.dart';

/// The company's unit codes from the offline mirror, in the server's order. The standard codes
/// while the mirror is empty: before the first sync, or against a server without company units.
final unitaMisuraProvider = StreamProvider.autoDispose<List<String>>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.unitaMisuraLocali)..orderBy([(u) => OrderingTerm.asc(u.ordine)]);
  return query.watch().map(
    (rows) => rows.isEmpty ? kUnitOfMeasureOptions : [for (final r in rows) r.codice],
  );
});
