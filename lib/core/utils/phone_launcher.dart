import 'package:url_launcher/url_launcher.dart';

/// The first of [candidates] that can be dialled, reduced to digits and a leading `+`.
///
/// Office-typed fields hold things like `02 123 456 / 333 ...`: only the first number is taken.
String? dialableNumber(Iterable<String?> candidates) {
  for (final raw in candidates) {
    if (raw == null) continue;
    // A spaced dash or a line break separates two numbers; a letter ends the first one.
    final part = raw.trim().split(RegExp(r'[/;,\n]|\s[-–—]\s')).first;
    final first = RegExp(r'\+?\(?[0-9][0-9 ().\-]*').firstMatch(part)?.group(0) ?? '';
    final digits = first.replaceAll(RegExp(r'[^0-9]'), '');
    // 15 is the longest number the numbering plan allows: more means two were run together.
    if (digits.length < 3 || digits.length > 15) continue;
    return first.startsWith('+') ? '+$digits' : digits;
  }
  return null;
}

/// Opens the phone's dialler on [number]. The call itself is still the person's tap.
Future<bool> openDialer(String number) => launchUrl(Uri(scheme: 'tel', path: number));
