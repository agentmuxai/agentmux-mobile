import 'dart:async';
import 'dart:typed_data';

import 'package:agentmux_mobile/core/auth/auth_repository.dart';
import 'package:agentmux_mobile/core/auth/muxbus_auth_config.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'auth_fakes.dart';

/// Holds the answer to a refresh until [release] is completed.
class HeldRefresh extends RouteAdapter {
  HeldRefresh(super.routes);
  final asked = Completer<void>();
  final release = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final answer = await super.fetch(options, requestStream, cancelFuture);
    final refresh =
        options.uri.path == '/oauth2/token' &&
        requests.last.form['grant_type'] == 'refresh_token';
    if (refresh) {
      asked.complete();
      await release.future;
    }
    return answer;
  }
}

/// Holds the next [save] until [release] is completed.
class SlowSave extends FakeTokenStorage {
  final saving = Completer<void>();
  Completer<void>? release;

  @override
  Future<void> save({
    required String idToken,
    required String accessToken,
    required String refreshToken,
    required DateTime expiry,
    required String userSub,
  }) async {
    final held = release;
    if (held != null) {
      saving.complete();
      await held.future;
    }
    await super.save(
      idToken: idToken,
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiry: expiry,
      userSub: userSub,
    );
  }
}

Map<String, Object?> session(String person) => {
  'id_token': fakeJwt({'sub': person, 'email': '$person@example.test'}),
  'access_token': 'access-$person',
  'refresh_token': 'refresh-$person',
  'expires_in': 900,
};

Future<void> signedInAs(FakeTokenStorage storage, String person) => storage.save(
  idToken: fakeJwt({'sub': person}),
  accessToken: 'access-$person',
  refreshToken: 'refresh-$person',
  expiry: DateTime.now().subtract(const Duration(minutes: 1)),
  userSub: person,
);

(AuthRepository, HeldRefresh) rig(FakeTokenStorage storage, String answers) {
  final adapter = HeldRefresh({
    '/.well-known/agentmux-cloud.json': const FakeAnswer(200, {
      'cognito': {
        'domain': 'https://$testAuthDomain',
        'mobileClientId': testClientId,
      },
    }),
    '/oauth2/token': FakeAnswer(200, session(answers)),
  });
  final dio = Dio()..httpClientAdapter = adapter;
  return (
    AuthRepository(
      storage,
      dio: dio,
      authenticate: FakeBrowser().authenticate,
      config: MuxbusAuthConfigSource(dio: dio, apiBase: testRelay),
    ),
    adapter,
  );
}

void main() {
  test('a refresh answered after sign-out stores nothing', () async {
    final storage = FakeTokenStorage();
    await signedInAs(storage, 'first');
    final (repo, adapter) = rig(storage, 'first');

    final late = repo.refreshTokens();
    final refused = expectLater(late, throwsA(isA<AuthException>()));
    await adapter.asked.future;
    await repo.signOut();
    adapter.release.complete();

    await refused;
    expect(storage.values, isEmpty);
  });

  test('a refresh answered after the session was cleared stores nothing', () async {
    final storage = FakeTokenStorage();
    await signedInAs(storage, 'first');
    final (repo, adapter) = rig(storage, 'first');

    final late = repo.refreshTokens();
    final refused = expectLater(late, throwsA(isA<AuthException>()));
    await adapter.asked.future;
    await repo.clearSession();
    adapter.release.complete();

    await refused;
    expect(storage.values, isEmpty);
  });

  test('a refresh answered after another sign-in leaves that session', () async {
    final storage = FakeTokenStorage();
    await signedInAs(storage, 'first');
    // The held answer is the first person's.
    final (repo, adapter) = rig(storage, 'first');

    final late = repo.refreshTokens();
    final refused = expectLater(late, throwsA(isA<AuthException>()));
    await adapter.asked.future;
    await repo.signOut();
    await signedInAs(storage, 'second');
    adapter.release.complete();

    await refused;
    expect(storage.values['refresh'], 'refresh-second');
    expect(storage.values['sub'], 'second');
  });

  test('a sign-out while a refresh answer is being stored leaves nothing', () async {
    final storage = SlowSave();
    await signedInAs(storage, 'first');
    final (repo, adapter) = rig(storage, 'first');
    storage.release = Completer<void>();
    adapter.release.complete();

    final refreshing = repo.refreshTokens();
    await storage.saving.future;
    final signingOut = repo.signOut();
    await pumpEventQueue();
    storage.release!.complete();

    await refreshing.then<void>((_) {}, onError: (_) {});
    await signingOut;
    expect(storage.values, isEmpty);
  });
}
