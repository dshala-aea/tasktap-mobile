import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../core/kiosk/kiosk_lock_service.dart';
import '../../core/startup/startup_report.dart';
import '../../data/kiosk/kiosk_api_client.dart';
import '../../data/kiosk/kiosk_credentials_store.dart';
import '../../data/kiosk/kiosk_token_generator.dart';

// ── Dependency providers ────────────────────────────────────────────────────

final kioskCredentialsStoreProvider = Provider<KioskCredentialsStore>((ref) {
  return KioskCredentialsStore();
});

final kioskApiClientProvider = Provider<KioskApiClient>((ref) {
  return KioskApiClient();
});

final kioskLockServiceProvider = Provider<IKioskLockService>((ref) {
  return const PlatformKioskLockService();
});

// ── Kiosk mode state ─────────────────────────────────────────────────────────

/// What the whole app needs to know about this device's kiosk status. Read by the router's
/// `redirect` callback to force every route to `/kiosk` once active (see `app_router.dart`), and
/// by `KioskDisplayScreen`/`KioskActivationScreen` for their own UI.
class KioskModeState {
  const KioskModeState({
    this.loading = true,
    this.active = false,
    this.deviceLabel,
    this.lockOutcome,
  });

  /// True only during the very first read of secure storage at app start — the router treats
  /// "loading" like `authStateProvider`'s own `AsyncLoading` does: stay put, don't redirect yet.
  final bool loading;

  final bool active;
  final String? deviceLabel;

  /// Result of the last `IKioskLockService.start()` call, so the display screen can show the
  /// iOS "this tablet is NOT actually locked down" notice when relevant. Null before kiosk mode
  /// has attempted to lock at all.
  final KioskLockOutcome? lockOutcome;

  KioskModeState copyWith({
    bool? loading,
    bool? active,
    String? deviceLabel,
    KioskLockOutcome? lockOutcome,
  }) {
    return KioskModeState(
      loading: loading ?? this.loading,
      active: active ?? this.active,
      deviceLabel: deviceLabel ?? this.deviceLabel,
      lockOutcome: lockOutcome ?? this.lockOutcome,
    );
  }
}

/// Owns the device's kiosk activation lifecycle: read state at boot, activate (validate +
/// persist + lock), deactivate (PIN check + unlock + wipe), and react to the backend revoking
/// this device out from under it.
class KioskModeNotifier extends StateNotifier<KioskModeState> {
  KioskModeNotifier(
    this._store,
    this._api,
    this._lock, {
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       super(const KioskModeState()) {
    _init();
  }

  /// How long a successful provisioning is trusted before the next QR refresh asks again. The
  /// server rotates the signing key together with the API key, so a cached key can go stale.
  static const _provisioningMaxAge = Duration(minutes: 5);

  final DateTime Function() _clock;

  /// Last successful provisioning. In memory only: after a restart it is null, which reads as
  /// stale.
  DateTime? _lastProvisionedAt;

  /// Single-flight slot for [_provision], tied to the API key it was started with.
  ({String rawKey, Future<KioskProvisioning> result})? _provisioning;

  final KioskCredentialsStore _store;
  final KioskApiClient _api;
  final IKioskLockService _lock;

  /// Upper bound on each cold-start await (secure-storage read, lock-channel call). `loading`
  /// gates the router's redirect, so an await that throws or never returns would pin the app on
  /// its first screen forever (App Store rejection of build 1.0 (50)).
  static const _startupTimeout = Duration(seconds: 5);

  void _report(String what, Object error, StackTrace stackTrace) =>
      reportStartupFailure(what, error, stackTrace);

  Future<void> _init() async {
    final KioskCredentials? creds;
    try {
      creds = await _store.read().timeout(_startupTimeout);
    } catch (e, st) {
      // Unreadable storage is treated as "not a kiosk" (nothing is deleted, so a later retry or
      // restart can still find the credentials). The normal login flow takes over.
      _report('Kiosk credentials read failed (continuing as non-kiosk)', e, st);
      if (mounted) state = const KioskModeState(loading: false, active: false);
      return;
    }
    if (!mounted) return;
    if (creds == null) {
      state = const KioskModeState(loading: false, active: false);
      return;
    }
    // A device that was already active before the app restarted (kiosk tablets stay powered on
    // for weeks, but crashes/OS updates happen) re-locks itself immediately rather than sitting
    // unpinned on whatever screen it happened to land on.
    //
    // If the lock call throws or hangs, the device STAYS an active kiosk (credentials exist) but
    // reports `failed` — the same outcome the display screen already uses to warn that the
    // tablet is NOT actually locked down — instead of silently looking locked.
    KioskLockOutcome outcome;
    try {
      outcome = await _lock.start().timeout(_startupTimeout);
    } catch (e, st) {
      _report('Kiosk lock start failed (device stays active, unlocked)', e, st);
      outcome = KioskLockOutcome.failed;
    }
    if (!mounted) return;
    state = KioskModeState(
      loading: false,
      active: true,
      deviceLabel: creds.deviceLabel,
      lockOutcome: outcome,
    );
  }

  /// Validates [rawKey] against the backend (any successful `GET kiosk/qr` proves it is a live,
  /// entitled kiosk credential), then persists it, locks the device, and flips the app into
  /// kiosk mode. Throws [KioskApiException] on a bad key or a network problem — the activation
  /// screen surfaces that message and nothing is persisted/locked on failure.
  Future<void> activate({
    required String rawKey,
    required String deviceLabel,
    required String exitPin,
  }) async {
    final provisioning = await _api.provision(
      rawKey,
    ); // throws KioskApiException on invalid/revoked/network/etc.
    await _store.save(
      rawKey: rawKey,
      deviceLabel: deviceLabel,
      exitPin: exitPin,
      deviceId: provisioning.deviceId,
      signingKey: provisioning.signingKey,
      serverTimeOffsetSeconds: _serverOffsetSeconds(provisioning.serverTimeUtc),
      expiresInSeconds: provisioning.expiresInSeconds,
    );
    _lastProvisionedAt = _clock();
    final outcome = await _lock.start();
    state = KioskModeState(
      loading: false,
      active: true,
      deviceLabel: deviceLabel,
      lockOutcome: outcome,
    );
  }

  /// Generates the next rotating QR token for display, re-provisioning the signing key when it
  /// is missing or older than [_provisioningMaxAge]. With a cached key that happens in the
  /// background, so an offline or slow network never delays the QR. On
  /// [KioskApiFailureReason.invalidOrRevoked] — the admin revoked this device from the web —
  /// automatically deactivates kiosk mode on the device itself rather than leaving it pinned to
  /// a dead credential forever.
  Future<KioskQrToken> refreshQr() async {
    var creds = await _store.read();
    if (creds == null) {
      throw const KioskApiException(KioskApiFailureReason.invalidOrRevoked);
    }

    if (creds.deviceId == null || creds.signingKey == null) {
      // Nothing to draw a QR with: wait for the key, and let the failure reach the screen.
      final provisioning = await _provision(creds.rawKey);
      creds = creds.copyWith(
        deviceId: provisioning.deviceId,
        signingKey: provisioning.signingKey,
        serverTimeOffsetSeconds: _serverOffsetSeconds(
          provisioning.serverTimeUtc,
        ),
        expiresInSeconds: provisioning.expiresInSeconds,
      );
    } else if (_provisioningIsStale) {
      // Every failure is swallowed: the cached key stays in use and the next refresh retries.
      // A revoked key has already deactivated the device inside [_provisionNow].
      unawaited(
        _provision(creds.rawKey).then<void>(
          (_) {},
          onError: (Object e, StackTrace st) {
            if (e is! KioskApiException) {
              _report('Kiosk re-provisioning failed (keeping cached key)', e, st);
            }
          },
        ),
      );
    }

    final issuedAt = DateTime.now().toUtc().add(
      Duration(seconds: creds.serverTimeOffsetSeconds),
    );
    return KioskQrToken(
      token: KioskTokenGenerator.generate(
        deviceId: creds.deviceId!,
        signingKeyBase64: creds.signingKey!,
        issuedAt: issuedAt,
      ),
      expiresInSeconds: creds.expiresInSeconds,
    );
  }

  bool get _provisioningIsStale {
    final last = _lastProvisionedAt;
    if (last == null) return true;
    final age = _clock().difference(last);
    // Negative: the tablet clock moved back, so the age cannot be trusted.
    return age.isNegative || age >= _provisioningMaxAge;
  }

  Future<KioskProvisioning> _provision(String rawKey) {
    final running = _provisioning;
    if (running != null && running.rawKey == rawKey) return running.result;
    final result = _provisionNow(rawKey);
    _provisioning = (rawKey: rawKey, result: result);
    void release() {
      if (identical(_provisioning?.result, result)) _provisioning = null;
    }

    result.then<void>((_) => release(), onError: (Object _) => release());
    return result;
  }

  /// Fetches and persists the signing key. An answer that arrives after this device was
  /// deactivated or re-activated with another key changes nothing.
  Future<KioskProvisioning> _provisionNow(String rawKey) async {
    Future<bool> stillCurrent() async =>
        (await _store.read())?.rawKey == rawKey && mounted;

    try {
      final provisioning = await _api.provision(rawKey);
      if (provisioning.deviceId.isEmpty || provisioning.signingKey.isEmpty) {
        // A malformed answer must not overwrite a good cached key.
        throw const KioskApiException(KioskApiFailureReason.unknown);
      }
      if (await stillCurrent()) {
        await _store.saveProvisioning(
          deviceId: provisioning.deviceId,
          signingKey: provisioning.signingKey,
          serverTimeOffsetSeconds: _serverOffsetSeconds(
            provisioning.serverTimeUtc,
          ),
          expiresInSeconds: provisioning.expiresInSeconds,
        );
        _lastProvisionedAt = _clock();
      }
      return provisioning;
    } on KioskApiException catch (e) {
      if (e.reason == KioskApiFailureReason.invalidOrRevoked &&
          await stillCurrent()) {
        await _forceDeactivate();
      }
      rethrow;
    }
  }

  static int _serverOffsetSeconds(DateTime serverTimeUtc) =>
      serverTimeUtc.difference(DateTime.now().toUtc()).inSeconds;

  /// Human-initiated exit: only proceeds when [pin] matches the PIN chosen at activation.
  /// Returns false (state unchanged) on a wrong PIN.
  Future<bool> deactivate(String pin) async {
    final ok = await _store.verifyExitPin(pin);
    if (!ok) return false;
    await _forceDeactivate();
    return true;
  }

  Future<void> _forceDeactivate() async {
    await _lock.stop();
    await _store.clear();
    state = const KioskModeState(loading: false, active: false);
  }
}

final kioskModeProvider =
    StateNotifierProvider<KioskModeNotifier, KioskModeState>((ref) {
      return KioskModeNotifier(
        ref.watch(kioskCredentialsStoreProvider),
        ref.watch(kioskApiClientProvider),
        ref.watch(kioskLockServiceProvider),
      );
    });
