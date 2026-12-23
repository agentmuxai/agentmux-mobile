import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The phone's push token for this build.
class PushToken {
  const PushToken({required this.platform, required this.token, required this.apnsEnv});

  /// `ios` or `android`.
  final String platform;
  final String token;

  /// `sandbox` or `production` on iOS; null on Android.
  final String? apnsEnv;
}

/// No token now (no connection, or the push service has not answered). A
/// build with no push configuration has none at all instead.
class PushNoToken implements Exception {
  const PushNoToken();
}

/// What the operating system says about showing notifications.
enum PushPermission { granted, denied, notAsked, unavailable }

/// Facts about this phone the service needs, in the person's words and zone.
class PushDeviceFacts {
  const PushDeviceFacts({required this.name, required this.timeZone});
  final String name;

  /// An IANA zone name such as `America/Los_Angeles`.
  final String timeZone;
}

/// The operating system's side of notifications, behind an interface so tests
/// need no phone. On iOS this is Apple's service; on Android it is Firebase
/// Cloud Messaging, and only when the build was given a Firebase config.
abstract class PushPlatform {
  /// Whether this kind of device can receive pushes at all.
  bool get supported;

  /// Asks the person for permission to show notifications (the system prompt
  /// the first time) and starts registering with the push service.
  Future<PushPermission> requestPermission();

  /// What the system says now, without asking the person anything.
  Future<PushPermission> permissionNow();

  /// The token, waiting a short while for the system to make one. Null when
  /// this build has no push configuration; throws [PushNoToken] when there is
  /// none to be had just now.
  Future<PushToken?> token();

  /// A new token, after the system replaced the old one.
  Stream<PushToken> get tokenRefreshes;

  /// The person tapped a notification (or the app was opened by one).
  Stream<void> get opened;

  /// Whether the app was launched by a tap on a notification, once.
  Future<bool> takeLaunchOpen();

  Future<PushDeviceFacts> deviceFacts();
}

/// The real thing, through the app's own channel (`PushChannel.kt` and
/// `PushBridge` in `AppDelegate.swift`).
class MethodChannelPushPlatform implements PushPlatform {
  /// [supported] is for tests, which run on neither kind of phone.
  MethodChannelPushPlatform([MethodChannel? channel, bool? supported])
      : _channel = channel ?? const MethodChannel(channelName),
        _supported = supported {
    _channel.setMethodCallHandler(_onCall);
  }

  static const channelName = 'com.agentmux.agentmux_mobile/push';

  final MethodChannel _channel;
  final bool? _supported;
  final _refreshes = StreamController<PushToken>.broadcast();
  final _opens = StreamController<void>.broadcast();
  PushToken? _latest;

  @override
  bool get supported => _supported ?? (Platform.isAndroid || Platform.isIOS);

  PushToken _make(String token) => PushToken(
        platform: Platform.isIOS ? 'ios' : 'android',
        token: token,
        // A release build is installed from TestFlight or the App Store and
        // gets production tokens; a debug or profile build gets sandbox ones.
        apnsEnv: Platform.isIOS ? (kReleaseMode ? 'production' : 'sandbox') : null,
      );

  Future<dynamic> _onCall(MethodCall call) async {
    switch (call.method) {
      case 'token':
        final t = call.arguments;
        if (t is String && t.isNotEmpty) {
          final token = _make(t);
          _latest = token;
          _refreshes.add(token);
        }
        return null;
      case 'opened':
        _opens.add(null);
        return null;
    }
    return null;
  }

  @override
  Future<PushPermission> requestPermission() async {
    if (!supported) return PushPermission.unavailable;
    try {
      final granted = await _channel.invokeMethod<bool>('requestPermission');
      return granted == true ? PushPermission.granted : PushPermission.denied;
    } on MissingPluginException {
      return PushPermission.unavailable;
    } on PlatformException {
      return PushPermission.unavailable;
    }
  }

  @override
  Future<PushPermission> permissionNow() async {
    if (!supported) return PushPermission.unavailable;
    try {
      return switch (await _channel.invokeMethod<String>('permission')) {
        'granted' => PushPermission.granted,
        'denied' => PushPermission.denied,
        'notAsked' => PushPermission.notAsked,
        _ => PushPermission.unavailable,
      };
    } on MissingPluginException {
      return PushPermission.unavailable;
    } on PlatformException {
      return PushPermission.unavailable;
    }
  }

  @override
  Future<PushToken?> token() async {
    if (!supported) return null;
    if (_latest != null) return _latest;
    try {
      final t = await _channel.invokeMethod<String>('token');
      if (t != null && t.isNotEmpty) return _latest = _make(t);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('push: no token (${e.code})');
      if (e.code == 'no_token') throw const PushNoToken();
      // Android: the build has no Firebase configuration. Nothing to register.
      return null;
    }
    // iOS hands the token over a moment after the permission: wait for it.
    try {
      return await _refreshes.stream.first.timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw const PushNoToken();
    }
  }

  @override
  Stream<PushToken> get tokenRefreshes => _refreshes.stream;

  @override
  Stream<void> get opened => _opens.stream;

  @override
  Future<bool> takeLaunchOpen() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('takeLaunchOpen') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<PushDeviceFacts> deviceFacts() async {
    try {
      final m = await _channel.invokeMapMethod<String, String>('info');
      return PushDeviceFacts(
        name: (m?['name'] ?? '').trim().isEmpty ? 'This phone' : m!['name']!,
        timeZone: (m?['tz'] ?? '').isEmpty ? 'UTC' : m!['tz']!,
      );
    } on MissingPluginException {
      return const PushDeviceFacts(name: 'This phone', timeZone: 'UTC');
    } on PlatformException {
      return const PushDeviceFacts(name: 'This phone', timeZone: 'UTC');
    }
  }
}
