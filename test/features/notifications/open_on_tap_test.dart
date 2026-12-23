import 'dart:async';

import 'package:agentmux_mobile/app.dart';
import 'package:agentmux_mobile/core/auth/auth_provider.dart';
import 'package:agentmux_mobile/core/push/push_service.dart';
import 'package:agentmux_mobile/core/viewer/device_key_store.dart';
import 'package:agentmux_mobile/core/viewer/paired_hosts_repository.dart';
import 'package:agentmux_mobile/features/notifications/history_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_fakes.dart';
import '../../core/push/push_fakes.dart';
import '../../core/viewer/viewer_fakes.dart';
import '../welcome/welcome_fakes.dart';

// A tap on a notification, or a launch by one, ends on the history once the
// person is known to be signed in, wherever the sign-in state was when it came.
class _App {
  _App({bool signedIn = true}) : auth = FakeAuthRepository(signedIn: signedIn);

  final FakeAuthRepository auth;
  final platform = FakePushPlatform();
  final api = FakePushApi();
  final store = InMemorySecureStore();
  final keys = FakeDeviceKeyStore();

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          welcomeAlreadySeen,
          authRepositoryProvider.overrideWithValue(auth),
          pushPlatformProvider.overrideWithValue(platform),
          pushApiProvider.overrideWithValue(api),
          secureStoreProvider.overrideWithValue(store),
          deviceKeyStoreProvider.overrideWithValue(keys),
        ],
        child: const AgentMuxApp(),
      ),
    );
  }
}

Future<void> _settle(WidgetTester tester) async {
  // The discovery screen behind it keeps timers running: step the clock
  // instead of waiting for it to go quiet.
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
}

void main() {
  testWidgets('a launch by a notification while sign-in is still loading ends on the history', (tester) async {
    final app = _App()
      ..auth.holdAuthCheck = Completer<void>()
      ..platform.launchOpen = true;
    await app.pump(tester);
    await _settle(tester);
    expect(find.byType(HistoryScreen), findsNothing);
    app.auth.holdAuthCheck!.complete();
    await _settle(tester);
    expect(find.byType(HistoryScreen), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('a tap while the app is running goes to the history when signed in', (tester) async {
    final app = _App();
    await app.pump(tester);
    await _settle(tester);
    expect(find.byType(HistoryScreen), findsNothing);
    app.platform.taps.add(null);
    await _settle(tester);
    expect(find.byType(HistoryScreen), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('signed out, the tap is held and the history opens after the person signs in', (tester) async {
    final app = _App(signedIn: false)..platform.launchOpen = true;
    await app.pump(tester);
    await _settle(tester);
    expect(find.byType(HistoryScreen), findsNothing);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    await container.read(authProvider.notifier).signIn();
    await _settle(tester);
    expect(find.byType(HistoryScreen), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('a tap that arrives twice (the launch flag and the call) opens the history once', (tester) async {
    final app = _App()..platform.launchOpen = true;
    await app.pump(tester);
    await _settle(tester);
    expect(find.byType(HistoryScreen), findsOneWidget);
    // The person goes elsewhere; the same tap arriving again does not pull them back.
    GoRouter.of(tester.element(find.byType(HistoryScreen))).go('/settings');
    await _settle(tester);
    expect(find.byType(HistoryScreen), findsNothing);
    app.platform.taps.add(null);
    await _settle(tester);
    expect(find.byType(HistoryScreen), findsNothing);
    // A later tap is a new one.
    await tester.pump(const Duration(seconds: 4));
    app.platform.taps.add(null);
    await _settle(tester);
    expect(find.byType(HistoryScreen), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('a second tap, or coming back to the app, reads the notes again', (tester) async {
    final app = _App()..api.inbox = [inboxItem('a', 1000)];
    await app.pump(tester);
    await _settle(tester);
    app.platform.taps.add(null);
    await _settle(tester);
    int shown() => ProviderScope.containerOf(tester.element(find.byType(HistoryScreen)))
        .read(historyControllerProvider)
        .entries
        .length;
    expect(shown(), 1);

    app.api.inbox = [inboxItem('b', 2000), inboxItem('a', 1000)];
    await tester.pump(const Duration(seconds: 4));
    app.platform.taps.add(null);
    await _settle(tester);
    expect(shown(), 2);

    app.api.inbox = [inboxItem('a', 1000)];
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await _settle(tester);
    expect(shown(), 1);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('with no tap the app does not go to the history', (tester) async {
    final app = _App();
    await app.pump(tester);
    await _settle(tester);
    expect(find.byType(HistoryScreen), findsNothing);
    await tester.pump(const Duration(seconds: 6));
  });
}
