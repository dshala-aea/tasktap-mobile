import 'package:flutter/services.dart';

/// Lets a number be typed with the Italian comma or a dot. It filters characters only: whether the
/// text is a number is [parseDecimal]'s call, so a mistake is reported instead of swallowed.
final decimalInputFormatter = FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'));

final _decimal = RegExp(r'^-?(\d+([.,]\d*)?|[.,]\d+)$');

/// Reads a number written with `,` or `.` as the decimal separator. Null for anything else: two
/// separators are refused rather than guessed, since a dot is never read as a thousands mark.
double? parseDecimal(String text) {
  final trimmed = text.trim();
  if (!_decimal.hasMatch(trimmed)) return null;
  return double.tryParse(trimmed.replaceAll(',', '.'));
}

/// True for text that was typed but is not a number. An empty field is not invalid.
bool isInvalidDecimal(String? text) =>
    text != null && text.trim().isNotEmpty && parseDecimal(text) == null;

/// Form-field validator for an optional decimal field.
String? optionalDecimalValidator(String? text) =>
    isInvalidDecimal(text) ? 'Inserisci un numero, es. 12,50' : null;
