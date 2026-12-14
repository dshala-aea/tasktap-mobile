// dart format width=100
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../presentation/providers/auth_providers.dart' show authStateProvider;

/// Whether the tenant permits geolocation (Epic 15 GDPR control), learned from `/auth/me`
/// (`gpsEnabled`) and kept per session so a cold start with no network does not start capturing
/// coordinates the server will refuse.
///
/// Opposite default from the punch-pipeline flag: absent or unreadable means TRUE, because that is
/// the behaviour of every server that predates the switch.
class GpsEnabledFlag {
  GpsEnabledFlag({Future<SharedPreferences> Function()? prefs})
    : _prefs = prefs ?? SharedPreferences.getInstance;

  final Future<SharedPreferences> Function() _prefs;

  static String keyFor(String sessionId) => 'tasktap.gpsEnabled.$sessionId';

  Future<bool> read(String? sessionId) async {
    if (sessionId == null) return true;
    try {
      return (await _prefs()).getBool(keyFor(sessionId)) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> write(String sessionId, bool enabled) async {
    try {
      await (await _prefs()).setBool(keyFor(sessionId), enabled);
    } catch (_) {
      // A lost preference only means the next cold start asks /me again.
    }
  }
}

final gpsEnabledFlagProvider = Provider<GpsEnabledFlag>((ref) => GpsEnabledFlag());

/// The signed-in session's GPS permission; true until the server says otherwise.
final gpsEnabledProvider = FutureProvider.autoDispose<bool>((ref) async {
  final user = ref.watch(authStateProvider).value;
  return ref.watch(gpsEnabledFlagProvider).read(user?.id);
});

/// Sync read at capture time (punch pipeline, sync), never cached across a sign-out.
final gpsEnabledReaderProvider = Provider<Future<bool> Function()>((ref) {
  return () async {
    final user = ref.read(authStateProvider).value;
    return ref.read(gpsEnabledFlagProvider).read(user?.id);
  };
});

/// Sync read for widget call sites: true until the server's answer (or a loading state) says otherwise.
bool gpsAllowedNow(WidgetRef ref) => ref.read(gpsEnabledProvider).value ?? true;
