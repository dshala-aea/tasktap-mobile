// dart format width=100
/// Small string vocabularies for the Materiale catalog.
///
/// A materiale's `unitOfMeasure` is picked from the company's own list (`unitaMisuraProvider`);
/// [kUnitOfMeasureOptions] is the fallback while the phone has none. A `barcodeType` is a closed
/// set, shared with `frontend/src/features/articoli/constants.ts`.
///
/// Both are plain strings on the wire, not validated server-side — a value outside the list must
/// still round-trip through the form untouched, see [materialeSelectOptions].
library;

/// Standard Italian-trade unit-of-measure codes.
const List<String> kUnitOfMeasureOptions = ['pz', 'kg', 'lt', 'mt', 'ml', 'm2', 'm3', 'h', 'box'];

/// The comparable form of a unit written as text, as the server compares it: only letters and
/// digits count, and ²³ read as 23. A text made of symbols alone ("%") keeps them.
String unitaChiave(String testo) {
  // Superscripts are not decimal digits: dropped, a square metre would read as a metre.
  final t = testo.toLowerCase().replaceAll('²', '2').replaceAll('³', '3');
  final chiave = t.replaceAll(RegExp(r'[^\p{L}\p{Nd}]', unicode: true), '');
  if (chiave.isNotEmpty) return chiave;
  final simboli = t.replaceAll(RegExp(r'[\s.]'), '');
  return simboli.isNotEmpty ? simboli : t.trim();
}

/// Standard barcode symbologies. Informational only — BarcodeType is never validated
/// server-side.
const List<String> kBarcodeTypeOptions = [
  'EAN13',
  'EAN8',
  'UPC',
  'CODE128',
  'CODE39',
  'QR',
  'DataMatrix',
];

/// Options for a dropdown that keep the current value exactly as stored. A value written
/// differently from a listed code ("PZ" for "pz") takes that code's place, so it is neither
/// rewritten nor listed twice; one outside the list is appended.
List<String> materialeSelectOptions(List<String> canonical, String? currentValue) {
  if (currentValue == null || currentValue.isEmpty || canonical.contains(currentValue)) {
    return canonical;
  }
  final chiave = unitaChiave(currentValue);
  final i = canonical.indexWhere((o) => unitaChiave(o) == chiave);
  if (i < 0) return [...canonical, currentValue];
  return [...canonical]..[i] = currentValue;
}
