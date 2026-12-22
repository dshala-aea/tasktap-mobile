// dart format width=100
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ddt_api_client.dart';

/// The last fetched open purchase orders, so the DDT capture screen can offer them offline.
///
/// SharedPreferences rather than a Drift table: it is a small disposable lookup, not worth a schema
/// migration, and sign-out clears the preferences together with the rest of the local data.
/// Best effort in both directions — a broken cache must never get in the way of a capture.
class DdtOrdiniApertiCache {
  DdtOrdiniApertiCache({Future<SharedPreferences> Function()? prefs})
    : _prefs = prefs ?? SharedPreferences.getInstance;

  final Future<SharedPreferences> Function() _prefs;

  static const String _key = 'ddt.ordini_aperti';

  Future<List<DdtOrdineApertoDto>> read() async {
    try {
      final raw = (await _prefs()).getString(_key);
      if (raw == null) return const [];
      return (jsonDecode(raw) as List<dynamic>)
          .whereType<Map<String, dynamic>>()
          .map(DdtOrdineApertoDto.fromJson)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<void> write(List<DdtOrdineApertoDto> ordini) async {
    try {
      await (await _prefs()).setString(_key, jsonEncode([for (final o in ordini) o.toJson()]));
    } catch (_) {
      // Next successful fetch tries again.
    }
  }
}

final ddtOrdiniApertiCacheProvider = Provider<DdtOrdiniApertiCache>(
  (ref) => DdtOrdiniApertiCache(),
);
