import 'package:agentmux_mobile/core/push/push_platform.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// What the native side's answers about a token mean.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(MethodChannelPushPlatform.channelName);

  MethodChannelPushPlatform phone(Object? Function() token) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => token());
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    return MethodChannelPushPlatform(channel, true);
  }

  test('a build with no push configuration has no token, for good', () async {
    final p = phone(() => throw PlatformException(code: 'not_configured'));
    expect(await p.token(), isNull);
  });

  test('a token that could not be had now is not a missing configuration', () {
    final p = phone(() => throw PlatformException(code: 'no_token'));
    expect(p.token(), throwsA(isA<PushNoToken>()));
  });

  test('neither is one that never arrives', () {
    fakeAsync((async) {
      final p = phone(() => null);
      Object? failure;
      p.token().catchError((Object e) {
        failure = e;
        return null;
      });
      async.elapse(const Duration(seconds: 16));
      expect(failure, isA<PushNoToken>());
    });
  });
}
