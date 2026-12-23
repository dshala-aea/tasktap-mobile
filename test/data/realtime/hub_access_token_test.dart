import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/data/realtime/realtime_connection.dart';
import 'package:tasktap_mobile/domain/auth/auth_failure.dart';
import 'package:tasktap_mobile/domain/auth/auth_user.dart';
import 'package:tasktap_mobile/domain/auth/i_auth_repository.dart';

class MockAuthRepository extends Mock implements IAuthRepository {}

void main() {
  final now = DateTime.utc(2026, 12, 1, 8);
  late MockAuthRepository repo;

  AuthUser user(String token, {required Duration expiresIn, String refresh = 'r'}) => AuthUser(
    id: 'u1',
    email: 'u@example.com',
    accessToken: token,
    refreshToken: refresh,
    expiresAt: now.add(expiresIn),
  );

  Future<String> token({bool online = true}) =>
      freshHubAccessToken(repo, isOnline: () => online, clock: () => now);

  void signedIn(AuthUser? current) => when(() => repo.currentUser).thenReturn(current);

  setUp(() => repo = MockAuthRepository());

  test('a token with time left is used as is', () async {
    signedIn(user('old', expiresIn: const Duration(minutes: 5)));

    expect(await token(), 'old');
    verifyNever(() => repo.refreshSession());
  });

  test('an expiring token is refreshed first', () async {
    signedIn(user('old', expiresIn: const Duration(seconds: 30)));
    when(() => repo.refreshSession()).thenAnswer(
      (_) async => (user: user('new', expiresIn: const Duration(hours: 1)), failure: null),
    );

    expect(await token(), 'new');
    verify(() => repo.refreshSession()).called(1);
  });

  test('a refused or throwing refresh keeps the cached token and never signs out', () async {
    signedIn(user('old', expiresIn: -const Duration(minutes: 1)));
    when(
      () => repo.refreshSession(),
    ).thenAnswer((_) async => (user: null, failure: const SessionExpired()));
    expect(await token(), 'old');

    when(() => repo.refreshSession()).thenThrow(Exception('keychain'));
    expect(await token(), 'old');
    verifyNever(() => repo.signOut());
  });

  test('offline or without a refresh token nothing is attempted', () async {
    signedIn(user('old', expiresIn: -const Duration(minutes: 1)));
    expect(await token(online: false), 'old');

    signedIn(user('old', expiresIn: -const Duration(minutes: 1), refresh: ''));
    expect(await token(), 'old');

    signedIn(null);
    expect(await token(), '');
    verifyNever(() => repo.refreshSession());
  });

  test('the handshake uses the refreshing provider, not the snapshot', () async {
    final connection = RealtimeConnection(
      accessTokenProvider: () => 'snapshot',
      handshakeTokenProvider: () async => 'fresh',
    );
    addTearDown(connection.dispose);

    expect(await connection.handshakeToken(), 'fresh');
  });
}
