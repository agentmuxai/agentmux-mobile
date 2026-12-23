import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:agentmux_mobile/core/auth/auth_repository.dart';
import 'package:agentmux_mobile/core/auth/token_storage.dart';
import 'package:dio/dio.dart';

/// Placeholders only: this is a public repo.
const testRelay = 'https://relay.example.test';
const testAuthDomain = 'auth.example.test';
const testClientId = 'test-mobile-client';

/// A JWT with [claims] as its payload and a dummy signature.
String fakeJwt(Map<String, Object?> claims) {
  String seg(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${seg({'alg': 'none'})}.${seg(claims)}.sig';
}

/// In-memory [TokenStorage]; [log] records `clear`.
class FakeTokenStorage implements TokenStorage {
  FakeTokenStorage([this.log]);
  final List<String>? log;
  final values = <String, String>{};

  @override
  Future<void> save({
    required String idToken,
    required String accessToken,
    required String refreshToken,
    required DateTime expiry,
    required String userSub,
  }) async {
    values
      ..['id'] = idToken
      ..['access'] = accessToken
      ..['refresh'] = refreshToken
      ..['expiry'] = expiry.millisecondsSinceEpoch.toString()
      ..['sub'] = userSub;
  }

  @override
  Future<String?> readIdToken() async => values['id'];
  @override
  Future<String?> readAccessToken() async => values['access'];
  @override
  Future<String?> readRefreshToken() async => values['refresh'];
  @override
  Future<String?> readUserSub() async => values['sub'];

  @override
  Future<DateTime?> readExpiry() async {
    final v = values['expiry'];
    return v == null ? null : DateTime.fromMillisecondsSinceEpoch(int.parse(v));
  }

  @override
  Future<bool> hasTokens() async =>
      values['id'] != null && values['refresh'] != null;

  @override
  Future<String?> readBillingTier() async =>
      values['id'] == null ? null : idTokenClaim(values['id']!, 'billing_tier');

  @override
  Future<String?> readEmail() async =>
      values['id'] == null ? null : idTokenClaim(values['id']!, 'email');

  @override
  Future<void> endSession() async {
    log?.add('end-session');
    final sub = values['sub'];
    values.clear();
    if (sub != null) values['sub'] = sub;
  }

  @override
  Future<void> clear() async {
    log?.add('clear');
    values.clear();
  }
}

class FakeRequest {
  FakeRequest(this.method, this.uri, this.body);
  final String method;
  final Uri uri;
  final String body;

  Map<String, String> get form => Uri.splitQueryString(body);
}

/// A canned answer; [offline] means the connection fails instead.
class FakeAnswer {
  const FakeAnswer(this.status, [this.body = const {}]) : offline = false;
  const FakeAnswer.offline() : status = 0, body = null, offline = true;
  final int status;
  final Object? body;
  final bool offline;
}

/// Answers by path; records every request (and `METHOD path` in [log]).
class RouteAdapter implements HttpClientAdapter {
  RouteAdapter(this.routes, [this.log]);
  final Map<String, FakeAnswer> routes;
  final List<String>? log;
  final requests = <FakeRequest>[];

  /// While set, a request is recorded and its answer waits for this.
  Future<void>? held;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final bytes = <int>[];
    if (requestStream != null) {
      await for (final chunk in requestStream) {
        bytes.addAll(chunk);
      }
    }
    requests.add(FakeRequest(options.method, options.uri, utf8.decode(bytes)));
    log?.add('${options.method} ${options.uri.path}');
    await held;
    final answer = routes[options.uri.path] ?? const FakeAnswer(404);
    if (answer.offline) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'offline',
      );
    }
    return ResponseBody.fromString(
      jsonEncode(answer.body),
      answer.status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Stands in for the system browser session.
class FakeBrowser {
  FakeBrowser([this.log]);
  final List<String>? log;
  final calls = <({Uri url, String scheme})>[];

  /// Answers a call with the callback URL; may throw.
  String Function(Uri url) answer =
      (url) =>
          'agentmuxmobile://auth/callback?code=abc'
          '&state=${url.queryParameters['state']}';

  Future<String> authenticate({
    required String url,
    required String callbackUrlScheme,
  }) async {
    final uri = Uri.parse(url);
    calls.add((url: uri, scheme: callbackUrlScheme));
    log?.add('browser ${uri.path}');
    return answer(uri);
  }
}

/// An [AuthRepository] for widget tests: no browser, no network.
class FakeAuthRepository implements AuthRepository {
  FakeAuthRepository({
    this.signedIn = false,
    this.email,
    this.available = true,
  });

  /// Fire with `ended.add(null)` to end the session by itself.
  final ended = StreamController<void>.broadcast();

  @override
  Stream<void> get sessionEnded => ended.stream;

  bool signedIn;
  String? email;
  bool? available;

  /// Whether the sign-in service offers Sign in with Apple.
  bool apple = false;
  final signIns = <SignInMethod>[];
  Completer<void>? pendingSignIn;
  Object? signInError;
  int signOuts = 0;

  @override
  Future<bool?> signInAvailable() async => available;

  @override
  Future<bool> appleSignInOffered() async => apple;

  @override
  Future<void> signIn({SignInMethod method = SignInMethod.email}) async {
    signIns.add(method);
    final pending = pendingSignIn;
    if (pending != null) await pending.future;
    final error = signInError;
    if (error != null) throw error;
    signedIn = true;
  }

  @override
  Future<void> signOut() async {
    signOuts++;
    signedIn = false;
  }

  int sessionsCleared = 0;

  @override
  Future<void> clearSession() async {
    sessionsCleared++;
    signedIn = false;
  }

  /// When set, [isAuthenticated] waits for it: the sign-in state is still loading.
  Completer<void>? holdAuthCheck;

  @override
  Future<bool> isAuthenticated() async {
    await holdAuthCheck?.future;
    return signedIn;
  }

  @override
  Future<String?> getAccountEmail() async => signedIn ? email : null;

  /// Thrown by [getValidAccessToken] when set.
  Object? tokenError;

  @override
  Future<String> getValidAccessToken() async {
    final error = tokenError;
    if (error != null) throw error;
    return 'access';
  }

  @override
  Future<String> refreshTokens() async => 'access';

  @override
  Future<String?> getUserSub() async => null;
}

/// A recorded request's JSON body.
Map<String, dynamic> jsonBody(FakeRequest request) =>
    jsonDecode(request.body) as Map<String, dynamic>;
