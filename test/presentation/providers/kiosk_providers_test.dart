// Tests for KioskModeNotifier — the state machine behind kiosk mode's activate/deactivate/poll
// lifecycle (lib/presentation/providers/kiosk_providers.dart).
//
// KioskCredentialsStore, KioskApiClient and IKioskLockService are all mocked (mocktail); nothing
// here touches real secure storage, network, or platform channels.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/core/kiosk/kiosk_lock_service.dart';
import 'package:tasktap_mobile/data/kiosk/kiosk_api_client.dart';
import 'package:tasktap_mobile/data/kiosk/kiosk_credentials_store.dart';
import 'package:tasktap_mobile/presentation/providers/kiosk_providers.dart';

class MockStore extends Mock implements KioskCredentialsStore {}

class MockApi extends Mock implements KioskApiClient {}

class MockLock extends Mock implements IKioskLockService {}

void main() {
  late MockStore store;
  late MockApi api;
  late MockLock lock;

  setUp(() {
    store = MockStore();
    api = MockApi();
    lock = MockLock();
  });

  KioskModeNotifier build() => KioskModeNotifier(store, api, lock);

  group('_init (constructor)', () {
    test(
      'no stored credentials → inactive, never touches the lock service',
      () async {
        when(() => store.read()).thenAnswer((_) async => null);

        final notifier = build();
        await Future<void>.delayed(Duration.zero); // let _init's awaits settle

        expect(notifier.state.loading, isFalse);
        expect(notifier.state.active, isFalse);
        verifyNever(() => lock.start());
      },
    );

    test('stored credentials → re-locks immediately on cold start', () async {
      when(() => store.read()).thenAnswer(
        (_) async =>
            const KioskCredentials(rawKey: 'sp_x', deviceLabel: 'Totem A'),
      );
      when(() => lock.start()).thenAnswer((_) async => KioskLockOutcome.locked);

      final notifier = build();
      await Future<void>.delayed(Duration.zero);

      expect(notifier.state.active, isTrue);
      expect(notifier.state.deviceLabel, 'Totem A');
      expect(notifier.state.lockOutcome, KioskLockOutcome.locked);
      verify(() => lock.start()).called(1);
    });
  });

  // Cold-start hardening (App Store rejection: stuck on splash). `loading` gates the router's
  // redirect, so _init must ALWAYS settle it, whatever secure storage / the lock channel do.
  group('_init hardening — never leaves loading true', () {
    const creds = KioskCredentials(rawKey: 'sp_x', deviceLabel: 'Totem A');

    testWidgets('store.read throws -> loading false, inactive', (tester) async {
      when(() => store.read()).thenThrow(Exception('keychain unavailable'));

      final notifier = build();
      await tester.pump(Duration.zero);

      expect(notifier.state.loading, isFalse);
      expect(notifier.state.active, isFalse);
      verifyNever(() => lock.start());
    });

    testWidgets('store.read never completes -> settles inactive after 5s', (
      tester,
    ) async {
      when(() => store.read())
          .thenAnswer((_) => Completer<KioskCredentials?>().future);

      final notifier = build();
      await tester.pump(const Duration(seconds: 4));
      expect(notifier.state.loading, isTrue);

      await tester.pump(const Duration(seconds: 2));
      expect(notifier.state.loading, isFalse);
      expect(notifier.state.active, isFalse);
    });

    testWidgets(
      'credentials exist but lock.start throws -> active, outcome failed',
      (tester) async {
        when(() => store.read()).thenAnswer((_) async => creds);
        when(() => lock.start()).thenThrow(Exception('channel exploded'));

        final notifier = build();
        await tester.pump(Duration.zero);

        expect(notifier.state.loading, isFalse);
        expect(notifier.state.active, isTrue);
        expect(notifier.state.deviceLabel, 'Totem A');
        expect(notifier.state.lockOutcome, KioskLockOutcome.failed);
      },
    );

    testWidgets(
      'credentials exist but lock.start never completes -> active, failed after 5s',
      (tester) async {
        when(() => store.read()).thenAnswer((_) async => creds);
        when(() => lock.start())
            .thenAnswer((_) => Completer<KioskLockOutcome>().future);

        final notifier = build();
        await tester.pump(const Duration(seconds: 4));
        expect(notifier.state.loading, isTrue);

        await tester.pump(const Duration(seconds: 2));
        expect(notifier.state.loading, isFalse);
        expect(notifier.state.active, isTrue);
        expect(notifier.state.lockOutcome, KioskLockOutcome.failed);
      },
    );
  });

  group('activate', () {
    test(
      'validates against the backend, persists, locks, and flips active',
      () async {
        when(() => store.read()).thenAnswer((_) async => null);
        when(() => api.provision('sp_new')).thenAnswer(
          (_) async => KioskProvisioning(
            deviceId: 'abcdef01-1111-1111-1111-111111111111',
            signingKey: base64.encode(List<int>.filled(32, 1)),
            expiresInSeconds: 300,
            serverTimeUtc: DateTime.utc(2026, 11, 13, 12),
          ),
        );
        when(
          () => store.save(
            rawKey: any(named: 'rawKey'),
            deviceLabel: any(named: 'deviceLabel'),
            exitPin: any(named: 'exitPin'),
            deviceId: any(named: 'deviceId'),
            signingKey: any(named: 'signingKey'),
            serverTimeOffsetSeconds: any(named: 'serverTimeOffsetSeconds'),
            expiresInSeconds: any(named: 'expiresInSeconds'),
          ),
        ).thenAnswer((_) async {});
        when(() => lock.start())
            .thenAnswer((_) async => KioskLockOutcome.locked);

        final notifier = build();
        await Future<void>.delayed(Duration.zero);

        await notifier.activate(
          rawKey: 'sp_new',
          deviceLabel: 'Totem B',
          exitPin: '1234',
        );

        expect(notifier.state.active, isTrue);
        expect(notifier.state.deviceLabel, 'Totem B');
        verify(
          () => store.save(
            rawKey: 'sp_new',
            deviceLabel: 'Totem B',
            exitPin: '1234',
            deviceId: 'abcdef01-1111-1111-1111-111111111111',
            signingKey: any(named: 'signingKey'),
            serverTimeOffsetSeconds: any(named: 'serverTimeOffsetSeconds'),
            expiresInSeconds: 300,
          ),
        ).called(1);
        verify(() => lock.start()).called(1);
      },
    );

    test('an invalid/revoked key throws and persists/locks nothing', () async {
      when(() => store.read()).thenAnswer((_) async => null);
      when(() => api.provision('sp_bad')).thenThrow(
        const KioskApiException(KioskApiFailureReason.invalidOrRevoked),
      );

      final notifier = build();
      await Future<void>.delayed(Duration.zero);

      await expectLater(
        notifier.activate(rawKey: 'sp_bad', deviceLabel: '', exitPin: '1234'),
        throwsA(isA<KioskApiException>()),
      );

      expect(notifier.state.active, isFalse);
      verifyNever(
        () => store.save(
          rawKey: any(named: 'rawKey'),
          deviceLabel: any(named: 'deviceLabel'),
          exitPin: any(named: 'exitPin'),
        ),
      );
      verifyNever(() => lock.start());
    });
  });

  group('refreshQr', () {
    test('generates a v3 token locally when already provisioned', () async {
      // Cold start counts as stale, so a re-provision runs in the background; it fails here.
      when(() => api.provision('sp_x'))
          .thenThrow(const KioskApiException(KioskApiFailureReason.network));
      when(() => store.read()).thenAnswer(
        (_) async => KioskCredentials(
          rawKey: 'sp_x',
          deviceLabel: '',
          deviceId: 'abcdef01-1111-1111-1111-111111111111',
          signingKey: base64.encode(List<int>.filled(32, 1)),
          serverTimeOffsetSeconds: 0,
          expiresInSeconds: 300,
        ),
      );
      when(() => lock.start()).thenAnswer((_) async => KioskLockOutcome.locked);

      final notifier = build();
      await Future<void>.delayed(Duration.zero);

      final token = await notifier.refreshQr();

      expect(
        token.token,
        startsWith('v3:abcdef01-1111-1111-1111-111111111111:'),
      );
      expect(token.expiresInSeconds, 300);
    });

    test('provisions first, then generates when the key is missing', () async {
      when(() => store.read()).thenAnswer(
        (_) async => const KioskCredentials(rawKey: 'sp_x', deviceLabel: ''),
      );
      when(() => lock.start()).thenAnswer((_) async => KioskLockOutcome.locked);
      when(() => api.provision('sp_x')).thenAnswer(
        (_) async => KioskProvisioning(
          deviceId: 'abcdef01-1111-1111-1111-111111111111',
          signingKey: base64.encode(List<int>.filled(32, 1)),
          expiresInSeconds: 300,
          serverTimeUtc: DateTime.utc(2026, 11, 13, 12),
        ),
      );
      when(
        () => store.saveProvisioning(
          deviceId: any(named: 'deviceId'),
          signingKey: any(named: 'signingKey'),
          serverTimeOffsetSeconds: any(named: 'serverTimeOffsetSeconds'),
          expiresInSeconds: any(named: 'expiresInSeconds'),
        ),
      ).thenAnswer((_) async {});

      final notifier = build();
      await Future<void>.delayed(Duration.zero);

      final token = await notifier.refreshQr();

      expect(token.token, startsWith('v3:'));
      verify(
        () => store.saveProvisioning(
          deviceId: 'abcdef01-1111-1111-1111-111111111111',
          signingKey: any(named: 'signingKey'),
          serverTimeOffsetSeconds: any(named: 'serverTimeOffsetSeconds'),
          expiresInSeconds: 300,
        ),
      ).called(1);
    });

    test('invalidOrRevoked auto-deactivates: unlocks, clears storage, flips inactive', () async {
      when(() => store.read()).thenAnswer(
        (_) async => const KioskCredentials(rawKey: 'sp_x', deviceLabel: ''),
      );
      when(() => lock.start()).thenAnswer((_) async => KioskLockOutcome.locked);
      when(() => lock.stop()).thenAnswer((_) async {});
      when(() => store.clear()).thenAnswer((_) async {});
      when(() => api.provision('sp_x')).thenThrow(
        const KioskApiException(KioskApiFailureReason.invalidOrRevoked),
      );

      final notifier = build();
      await Future<void>.delayed(Duration.zero);

      await expectLater(
        notifier.refreshQr(),
        throwsA(isA<KioskApiException>()),
      );

      expect(notifier.state.active, isFalse);
      verify(() => lock.stop()).called(1);
      verify(() => store.clear()).called(1);
    });

    test(
      'a transient network failure does NOT deactivate — device stays pinned',
      () async {
        when(() => store.read()).thenAnswer(
          (_) async => const KioskCredentials(rawKey: 'sp_x', deviceLabel: ''),
        );
        when(() => lock.start())
            .thenAnswer((_) async => KioskLockOutcome.locked);
        when(() => api.provision('sp_x'))
            .thenThrow(const KioskApiException(KioskApiFailureReason.network));

        final notifier = build();
        await Future<void>.delayed(Duration.zero);

        await expectLater(
          notifier.refreshQr(),
          throwsA(isA<KioskApiException>()),
        );

        expect(notifier.state.active, isTrue);
        verifyNever(() => lock.stop());
        verifyNever(() => store.clear());
      },
    );
  });

  group('refreshQr — re-provisioning with a cached key', () {
    const newDeviceId = 'abcdef02-2222-2222-2222-222222222222';
    final oldSigningKey = base64.encode(List<int>.filled(32, 1));
    late KioskCredentials? stored;
    late DateTime now;

    KioskCredentials cached(String rawKey) => KioskCredentials(
      rawKey: rawKey,
      deviceLabel: '',
      deviceId: 'abcdef01-1111-1111-1111-111111111111',
      signingKey: oldSigningKey,
    );

    KioskProvisioning answer({String? signingKey}) => KioskProvisioning(
      deviceId: newDeviceId,
      signingKey: signingKey ?? base64.encode(List<int>.filled(32, 2)),
      expiresInSeconds: 300,
      serverTimeUtc: DateTime.now().toUtc(),
    );

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    Future<KioskModeNotifier> started() async {
      final notifier = KioskModeNotifier(store, api, lock, clock: () => now);
      await settle();
      return notifier;
    }

    void verifyNothingSaved() => verifyNever(
      () => store.saveProvisioning(
        deviceId: any(named: 'deviceId'),
        signingKey: any(named: 'signingKey'),
        serverTimeOffsetSeconds: any(named: 'serverTimeOffsetSeconds'),
        expiresInSeconds: any(named: 'expiresInSeconds'),
      ),
    );

    setUp(() {
      stored = cached('sp_x');
      now = DateTime(2026, 12, 1, 8);
      when(() => store.read()).thenAnswer((_) async => stored);
      when(() => store.clear()).thenAnswer((_) async => stored = null);
      when(
        () => store.saveProvisioning(
          deviceId: any(named: 'deviceId'),
          signingKey: any(named: 'signingKey'),
          serverTimeOffsetSeconds: any(named: 'serverTimeOffsetSeconds'),
          expiresInSeconds: any(named: 'expiresInSeconds'),
        ),
      ).thenAnswer((_) async {});
      when(() => lock.start()).thenAnswer((_) async => KioskLockOutcome.locked);
      when(() => lock.stop()).thenAnswer((_) async {});
    });

    test('a hanging provision never delays the QR and is not stacked', () async {
      when(() => api.provision('sp_x'))
          .thenAnswer((_) => Completer<KioskProvisioning>().future);
      final notifier = await started();

      expect((await notifier.refreshQr()).token, startsWith('v3:abcdef01'));
      expect((await notifier.refreshQr()).token, startsWith('v3:abcdef01'));

      verify(() => api.provision('sp_x')).called(1);
    });

    test('asks again only once the last success is 5 minutes old', () async {
      when(() => api.provision('sp_x')).thenAnswer((_) async => answer());
      final notifier = await started();

      await notifier.refreshQr();
      await settle();
      now = now.add(const Duration(minutes: 4));
      await notifier.refreshQr();
      await settle();
      verify(() => api.provision('sp_x')).called(1);
      verify(
        () => store.saveProvisioning(
          deviceId: newDeviceId,
          signingKey: any(named: 'signingKey'),
          serverTimeOffsetSeconds: any(named: 'serverTimeOffsetSeconds'),
          expiresInSeconds: 300,
        ),
      ).called(1);

      now = now.add(const Duration(minutes: 1));
      await notifier.refreshQr();
      await settle();
      verify(() => api.provision('sp_x')).called(1);
    });

    test('activation counts as a successful provisioning', () async {
      stored = null;
      when(() => api.provision('sp_x')).thenAnswer((_) async => answer());
      when(
        () => store.save(
          rawKey: any(named: 'rawKey'),
          deviceLabel: any(named: 'deviceLabel'),
          exitPin: any(named: 'exitPin'),
          deviceId: any(named: 'deviceId'),
          signingKey: any(named: 'signingKey'),
          serverTimeOffsetSeconds: any(named: 'serverTimeOffsetSeconds'),
          expiresInSeconds: any(named: 'expiresInSeconds'),
        ),
      ).thenAnswer((_) async => stored = cached('sp_x'));
      final notifier = await started();

      await notifier.activate(rawKey: 'sp_x', deviceLabel: '', exitPin: '1234');
      await notifier.refreshQr();
      await settle();

      verify(() => api.provision('sp_x')).called(1); // activation only
    });

    test('a revoked key deactivates from the background', () async {
      when(() => api.provision('sp_x')).thenAnswer(
        (_) async => throw const KioskApiException(
          KioskApiFailureReason.invalidOrRevoked,
        ),
      );
      final notifier = await started();

      expect((await notifier.refreshQr()).token, startsWith('v3:'));
      await settle();

      expect(notifier.state.active, isFalse);
      verify(() => store.clear()).called(1);
      verify(() => lock.stop()).called(1);
    });

    final transient = <String, Future<KioskProvisioning> Function()>{
      for (final reason in [
        KioskApiFailureReason.network,
        KioskApiFailureReason.notEntitled,
        KioskApiFailureReason.unknown,
      ])
        reason.name: () async => throw KioskApiException(reason),
      'a malformed body': () async => throw const FormatException('bad date'),
      'an empty signing key': () async => answer(signingKey: ''),
    };
    for (final entry in transient.entries) {
      test('${entry.key} keeps the cached key and stays active', () async {
        when(() => api.provision('sp_x')).thenAnswer((_) => entry.value());
        final notifier = await started();

        expect((await notifier.refreshQr()).token, startsWith('v3:abcdef01'));
        await settle();

        expect(notifier.state.active, isTrue);
        verifyNever(() => store.clear());
        verifyNothingSaved();
      });
    }

    for (final revoked in [true, false]) {
      final what = revoked ? 'revocation' : 'success';
      test('a late $what for a replaced API key changes nothing', () async {
        final pending = Completer<KioskProvisioning>();
        when(() => api.provision('sp_x')).thenAnswer((_) => pending.future);
        final notifier = await started();
        await notifier.refreshQr();

        stored = cached('sp_other');
        if (revoked) {
          pending.completeError(
            const KioskApiException(KioskApiFailureReason.invalidOrRevoked),
          );
        } else {
          pending.complete(answer());
        }
        await settle();

        expect(notifier.state.active, isTrue);
        verifyNever(() => store.clear());
        verifyNothingSaved();
      });
    }
  });

  group('deactivate', () {
    test('wrong PIN leaves kiosk mode active', () async {
      when(() => store.read()).thenAnswer(
        (_) async => const KioskCredentials(rawKey: 'sp_x', deviceLabel: ''),
      );
      when(() => lock.start()).thenAnswer((_) async => KioskLockOutcome.locked);
      when(() => store.verifyExitPin('0000')).thenAnswer((_) async => false);

      final notifier = build();
      await Future<void>.delayed(Duration.zero);

      final ok = await notifier.deactivate('0000');

      expect(ok, isFalse);
      expect(notifier.state.active, isTrue);
      verifyNever(() => lock.stop());
    });

    test('correct PIN unlocks, clears storage, flips inactive', () async {
      when(() => store.read()).thenAnswer(
        (_) async => const KioskCredentials(rawKey: 'sp_x', deviceLabel: ''),
      );
      when(() => lock.start()).thenAnswer((_) async => KioskLockOutcome.locked);
      when(() => store.verifyExitPin('1234')).thenAnswer((_) async => true);
      when(() => lock.stop()).thenAnswer((_) async {});
      when(() => store.clear()).thenAnswer((_) async {});

      final notifier = build();
      await Future<void>.delayed(Duration.zero);

      final ok = await notifier.deactivate('1234');

      expect(ok, isTrue);
      expect(notifier.state.active, isFalse);
      verify(() => lock.stop()).called(1);
      verify(() => store.clear()).called(1);
    });
  });
}
