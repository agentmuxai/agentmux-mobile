import 'dart:async';

import 'package:agentmux_mobile/core/api/muxbus_socket.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../auth/auth_fakes.dart';

class _Sink extends Fake implements WebSocketSink {
  _Sink(this.incoming);
  final StreamController<dynamic> incoming;
  var closed = false;

  @override
  void add(dynamic data) {}

  /// Closing ends the stream, as a real socket's does.
  @override
  Future<dynamic> close([int? closeCode, String? closeReason]) async {
    closed = true;
    unawaited(incoming.close());
  }
}

class _Channel extends Fake implements WebSocketChannel {
  final incoming = StreamController<dynamic>();

  @override
  late final _Sink sink = _Sink(incoming);

  @override
  Stream<dynamic> get stream => incoming.stream;

  @override
  Future<void> get ready => Future.value();
}

/// A token that arrives when the test says, or not at all.
class _Auth extends FakeAuthRepository {
  _Auth() : super(signedIn: true);
  Completer<String>? held;
  var asked = 0;
  var hold = false;

  @override
  Future<String> getValidAccessToken() {
    asked++;
    if (hold) return (held = Completer<String>()).future;
    return super.getValidAccessToken();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Auth auth;
  late List<_Channel> channels;

  setUp(() {
    auth = _Auth();
    channels = [];
  });

  MuxbusSocket socket() => MuxbusSocket(
        auth,
        connect: (uri, headers) {
          final channel = _Channel();
          channels.add(channel);
          return channel;
        },
      );

  int open() => channels.where((c) => !c.sink.closed && !c.incoming.isClosed).length;

  test('a paused app does not reconnect', () {
    fakeAsync((async) {
      final s = socket()..init();
      async.flushMicrotasks();
      expect(channels, hasLength(1));

      s.didChangeAppLifecycleState(AppLifecycleState.paused);
      async.elapse(const Duration(minutes: 2));

      expect(channels, hasLength(1));
      s.dispose();
    });
  });

  test('leaving and coming back while the token is read opens one socket', () {
    fakeAsync((async) {
      auth.hold = true;
      final s = socket()..init();
      async.flushMicrotasks();
      final first = auth.held!;
      s.didChangeAppLifecycleState(AppLifecycleState.paused);
      s.didChangeAppLifecycleState(AppLifecycleState.resumed);
      async.flushMicrotasks();

      first.complete('access');
      auth.held!.complete('access');
      async.flushMicrotasks();

      expect(channels, hasLength(1));
      s.dispose();
    });
  });

  test('a token read that fails is tried again while the app is open', () {
    fakeAsync((async) {
      auth.tokenError = StateError('offline');
      final s = socket()..init();
      async.flushMicrotasks();
      expect(channels, isEmpty);

      auth.tokenError = null;
      async.elapse(const Duration(seconds: 5));

      expect(channels, hasLength(1));
      s.dispose();
    });
  });

  test('tries that keep failing get further apart, up to a minute', () {
    fakeAsync((async) {
      auth.tokenError = StateError('offline');
      final s = socket()..init();
      async.elapse(const Duration(minutes: 5));

      // At 0, 5, 15, 35, 75 and then each minute: 75, 135, 195, 255.
      expect(auth.asked, 8);
      s.dispose();
    });
  });

  test('a dropped connection is opened again, once', () {
    fakeAsync((async) {
      final s = socket()..init();
      async.flushMicrotasks();

      channels.single.incoming.close();
      async.elapse(const Duration(seconds: 30));

      expect(channels, hasLength(2));
      expect(open(), 1);
      s.dispose();
      async.flushMicrotasks();
      expect(open(), 0);
    });
  });
}
