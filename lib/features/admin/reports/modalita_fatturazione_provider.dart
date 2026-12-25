// dart format width=100
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../presentation/providers/auth_providers.dart';
import '../admin_api_client.dart';

/// The tenant's invoicing mode: the last known answer first, then the server's.
///
/// A 404 means an API without the endpoint yet, so [ModalitaFatturazione.precedente]. Any other
/// failure keeps the last known mode, else Precedente. No value yet means the cache is still being
/// read. Cached per signed-in user: the device can be shared between tenants.
final modalitaFatturazioneProvider = StreamProvider.autoDispose<ModalitaFatturazione>((
  ref,
) async* {
  final userId = ref.watch(authStateProvider.select((auth) => auth.value?.id));
  final api = ref.watch(adminApiClientProvider);
  final key = userId == null ? null : 'fatturazione_modalita_$userId';

  SharedPreferences? prefs;
  ModalitaFatturazione? cached;
  try {
    prefs = await SharedPreferences.getInstance();
    if (key != null) cached = ModalitaFatturazione.tryParse(prefs.getString(key));
  } catch (_) {}
  yield cached ?? ModalitaFatturazione.precedente;

  ModalitaFatturazione fresh;
  try {
    fresh = await api.modalitaFatturazione();
  } on DioException catch (e) {
    if (e.response?.statusCode != 404) return;
    fresh = ModalitaFatturazione.precedente;
  } catch (_) {
    return;
  }
  // Stored before the yield: leaving the screen cancels the stream at the yield.
  try {
    if (key != null) await prefs?.setString(key, fresh.wire);
  } catch (_) {}
  yield fresh;
});
