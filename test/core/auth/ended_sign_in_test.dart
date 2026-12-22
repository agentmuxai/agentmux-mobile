import 'package:agentmux_mobile/core/auth/auth_provider.dart';
import 'package:agentmux_mobile/core/auth/auth_repository.dart';
import 'package:agentmux_mobile/core/auth/muxbus_auth_config.dart';
import 'package:agentmux_mobile/core/push/push_service.dart';
import 'package:agentmux_mobile/core/viewer/device_key_store.dart';
import 'package:agentmux_mobile/core/viewer/paired_hosts_repository.dart';
import 'package:agentmux_mobile/features/discovery/muxbus_account_bar.dart';
import 'package:agentmux_mobile/features/login/login_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../push/push_fakes.dart';
import '../viewer/viewer_fakes.dart';
import 'auth_fakes.dart';

/// A session whose access token has run out, so the next call refreshes it.
Future<void> expiredSession(FakeTokenStorage storage) => storage.save(
  idToken: fakeJwt({'sub': 'user-1', 'email': 'person@example.test'}),
  accessToken: 'access-1',
  refreshToken: 'refresh-1',
  expiry: DateTime.now().subtract(const Duration(minutes: 1)),
  userSub: 'user-1',
);

Map<String, FakeAnswer> routes(FakeAnswer token) => {
  '/.well-known/agentmux-cloud.json': const FakeAnswer(200, {
    'cognito': {
      'domain': 'https://$testAuthDomain',
      'mobileClientId': testClientId,
    },
  }),
  '/oauth2/token': token,
};

AuthRepository repository(
  FakeTokenStorage storage,
  FakeAnswer token, {
  RouteAdapter? adapter,
}) {
  final dio = Dio()..httpClientAdapter = adapter ?? RouteAdapter(routes(token));
  return AuthRepository(
    storage,
    dio: dio,
    authenticate: FakeBrowser().authenticate,
    config: MuxbusAuthConfigSource(dio: dio, apiBase: testRelay),
  );
}

void main() {
  test('a refresh refused with invalid_grant ends the session', () async {
    final storage = FakeTokenStorage();
    await expiredSession(storage);
    final repo = repository(
      storage,
      const FakeAnswer(400, {'error': 'invalid_grant'}),
    );

    await expectLater(repo.getValidAccessToken(), throwsA(anything));

    expect(await repo.isAuthenticated(), isFalse);
  });

  for (final (name, answer) in [
    ('no network', const FakeAnswer.offline()),
    ('a server error', const FakeAnswer(500)),
    ('another refusal', const FakeAnswer(400, {'error': 'invalid_client'})),
  ]) {
    test('$name keeps the session', () async {
      final storage = FakeTokenStorage();
      await expiredSession(storage);
      final repo = repository(storage, answer);

      await expectLater(repo.getValidAccessToken(), throwsA(anything));

      expect(await repo.isAuthenticated(), isTrue);
      expect(await storage.readRefreshToken(), 'refresh-1');
    });
  }

  const refused = FakeAnswer(400, {'error': 'invalid_grant'});

  test('the end is reported once, and only whose it was is kept', () async {
    final storage = FakeTokenStorage();
    await expiredSession(storage);
    final repo = repository(storage, refused);
    var ended = 0;
    repo.sessionEnded.listen((_) => ended++);

    await expectLater(
      repo.getValidAccessToken(),
      throwsA(isA<AuthSessionEnded>()),
    );
    await expectLater(repo.getValidAccessToken(), throwsA(isA<AuthException>()));
    await pumpEventQueue();

    expect(ended, 1);
    expect(storage.values, {'sub': 'user-1'});
  });

  test('a refusal that lands during a sign-out ends nothing by itself', () async {
    final storage = FakeTokenStorage();
    await expiredSession(storage);
    final repo = repository(storage, refused);
    var ended = 0;
    repo.sessionEnded.listen((_) => ended++);

    final signingOut = repo.signOut();
    await expectLater(repo.refreshTokens(), throwsA(isA<AuthException>()));
    await signingOut;
    await pumpEventQueue();

    expect(ended, 0);
    expect(storage.values, isEmpty);
  });

  group('in the app', () {
    late FakeTokenStorage storage;
    late RouteAdapter adapter;
    late InMemorySecureStore secure;
    late FakePushApi pushApi;
    late ProviderContainer container;

    FakeAnswer signedInAs(String sub) => FakeAnswer(200, {
      'id_token': fakeJwt({'sub': sub}),
      'access_token': 'access-2',
      'refresh_token': 'refresh-2',
      'expires_in': 900,
    });

    Future<void> endTheSession() async {
      storage = FakeTokenStorage();
      await expiredSession(storage);
      adapter = RouteAdapter(routes(refused));
      secure = InMemorySecureStore();
      seedVectorIdentity(secure);
      pushApi = FakePushApi();
      final repo = repository(storage, refused, adapter: adapter);
      container = ProviderContainer(
        overrides: [
          authRepositoryProvider.overrideWithValue(repo),
          pushPlatformProvider.overrideWithValue(FakePushPlatform()),
          pushApiProvider.overrideWithValue(pushApi),
          secureStoreProvider.overrideWithValue(secure),
          deviceKeyStoreProvider.overrideWithValue(FakeDeviceKeyStore()),
        ],
      );
      addTearDown(container.dispose);
      expect(
        await container.read(authProvider.future),
        AuthStatus.authenticated,
      );
      await expectLater(repo.getValidAccessToken(), throwsA(anything));
      await pumpEventQueue();
    }

    Future<void> signInAs(String sub) async {
      adapter.routes['/oauth2/token'] = signedInAs(sub);
      await container.read(authProvider.notifier).signIn();
    }

    test('the app becomes signed out and says the sign-in ended', () async {
      await endTheSession();

      expect(
        container.read(authProvider).valueOrNull,
        AuthStatus.unauthenticated,
      );
      expect(container.read(signInEndedProvider), isTrue);
      // The phone stays turned on for the next sign-in.
      expect(secure.values['push.enabled'], '1');
    });

    test('the same account signing in again keeps notifications', () async {
      await endTheSession();
      await signInAs('user-1');

      expect(container.read(signInEndedProvider), isFalse);
      expect(secure.values['push.enabled'], '1');
      expect(secure.values['push.key'], isNotNull);
      expect(pushApi.log, isEmpty);
    });

    test('another account does not inherit them', () async {
      await endTheSession();
      await signInAs('user-2');

      expect(secure.values['push.enabled'], isNot('1'));
      expect(secure.values['push.key'], isNull);
    });

    test('another account takes the phone from the last one, and stays off', () async {
      await endTheSession();
      await signInAs('user-2');

      // Registering gives the push token to this account; removing that leaves it to nobody.
      expect(pushApi.log, hasLength(2));
      expect(pushApi.log.first, 'register');
      expect(pushApi.log.last, 'delete-device ${pushApi.registrations.single.deviceId}');
    });

    test('another account still signs in when the service cannot take the phone', () async {
      await endTheSession();
      pushApi.failRegisterWith = offline();
      await signInAs('user-2');

      expect(
        container.read(authProvider).valueOrNull,
        AuthStatus.authenticated,
      );
      expect(secure.values['push.key'], isNull);
    });
  });

  for (final (name, screen, text) in <(String, Widget, String)>[
    ('the account button', const MuxbusAccountBar(), muxbusSignInEndedLabel),
    ('the sign-in page', const LoginScreen(), signInEndedText),
  ]) {
    testWidgets('$name says the sign-in ended', (tester) async {
      final auth = FakeAuthRepository(signedIn: true);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authRepositoryProvider.overrideWithValue(auth),
            pushPlatformProvider.overrideWithValue(
              FakePushPlatform(supported: false),
            ),
          ],
          child: MaterialApp(home: Scaffold(body: screen)),
        ),
      );
      await tester.pumpAndSettle();
      // Something watches the sign-in state, as the app does.
      ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
      ).listen(authProvider, (_, __) {});
      await tester.pumpAndSettle();
      expect(find.text(text), findsNothing);

      auth
        ..signedIn = false
        ..ended.add(null);
      await tester.pumpAndSettle();

      expect(find.text(text), findsOneWidget);
    });
  }
}
