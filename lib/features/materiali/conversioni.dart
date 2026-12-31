// dart format width=100
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/catalog_constants.dart';
import '../../data/local/app_database.dart';
import '../../data/sync/sync_service.dart';
import 'materiale_qty_field.dart' show formatMaterialeQty;

/// Whether a row whose unit is set now says `convertiUnita`: a catalogue article with a unit.
bool convertiUnitaDi(String? materialeId, String? unita) =>
    materialeId != null && (unita?.trim().isNotEmpty ?? false);

/// What one article converts by, from the local mirror.
class ConversioniArticolo {
  const ConversioniArticolo({this.unitaBase, this.secondarie = const []});

  static const nessuna = ConversioniArticolo();

  /// The article's own unit; null when the catalogue mirror has none for it.
  final String? unitaBase;
  final List<ConversioniLocaliData> secondarie;

  /// How many of the article's unit make one [unita]. Null for the article's own unit and for one
  /// this phone knows no conversion of.
  double? fattore(String? unita) {
    final base = unitaBase;
    if (base == null || base.trim().isEmpty || unita == null || unita.trim().isEmpty) return null;
    final chiave = unitaChiave(unita);
    if (chiave == unitaChiave(base)) return null;
    return secondarie.where((c) => unitaChiave(c.unita) == chiave).firstOrNull?.fattore;
  }

  /// "200 pz" for 2 of [unita] at [fattore]: what the server would move. Null when there is nothing
  /// to show, including a result it would not keep (zero at three decimals, or too large).
  String? inUnitaBase(double quantita, double? fattore) {
    final base = unitaBase;
    if (fattore == null || base == null || base.trim().isEmpty) return null;
    final q = (quantita * fattore * 1000).round() / 1000;
    if (q == 0 || q > 9999999.999) return null;
    return '${formatMaterialeQty(q)} $base';
  }
}

final conversioniArticoloProvider = StreamProvider.autoDispose.family<ConversioniArticolo, String>((
  ref,
  materialeId,
) {
  final db = ref.watch(appDatabaseProvider);
  final query =
      db.select(db.materiali).join([
          leftOuterJoin(
            db.conversioniLocali,
            db.conversioniLocali.materialeId.equalsExp(db.materiali.id),
          ),
        ])
        ..where(db.materiali.id.equals(materialeId))
        ..orderBy([OrderingTerm.asc(db.conversioniLocali.unita)]);
  return query.watch().map(
    (rows) => rows.isEmpty
        ? ConversioniArticolo.nessuna
        : ConversioniArticolo(
            unitaBase: rows.first.readTable(db.materiali).unitOfMeasure,
            secondarie: [for (final r in rows) ?r.readTableOrNull(db.conversioniLocali)],
          ),
  );
});
