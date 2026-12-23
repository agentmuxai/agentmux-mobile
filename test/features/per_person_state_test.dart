import 'dart:async';

import 'package:agentmux_mobile/core/api/api_provider.dart';
import 'package:agentmux_mobile/core/api/muxbus_client.dart';
import 'package:agentmux_mobile/core/auth/auth_provider.dart';
import 'package:agentmux_mobile/core/push/push_service.dart';
import 'package:agentmux_mobile/core/viewer/device_key_store.dart';
import 'package:agentmux_mobile/core/viewer/paired_hosts_repository.dart';
import 'package:agentmux_mobile/features/agent_detail/agent_detail_screen.dart';
import 'package:agentmux_mobile/features/agent_list/agent_list_screen.dart';
import 'package:agentmux_mobile/features/injection/injection_sheet.dart';
import 'package:agentmux_mobile/features/usage/usage_screen.dart';
import 'package:agentmux_mobile/shared/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../core/auth/auth_fakes.dart';
import '../core/push/push_fakes.dart';
import '../core/viewer/viewer_fakes.dart';

/// What the service holds for each of the two people.
Map<String, FakeAnswer> serviceOf(String person) => {
  '/api/agents': FakeAnswer(200, {
    'agents': [
      {'id': 'agent-of-$person', 'last_seen': '2026-10-09T12:00:00Z'},
    ],
  }),
  '/api/messages': FakeAnswer(200, {
    'messages': [
      {
        'id': 'm-$person',
        'from': 'AgentX',
        'to': 'Camper',
        'message': 'message-of-$person',
        'timestamp': '2026-10-09T12:00:00Z',
      },
    ],
  }),
  '/usage/current': const FakeAnswer(200, {}),
  '/billing/tier': FakeAnswer(200, {
    'billing_tier': person == 'a' ? 'metered' : 'free',
  }),
};

/// Signed in, with a token that never arrives.
class _NoToken extends FakeAuthRepository {
  _NoToken() : super(signedIn: true);

  @override
  Future<String> getValidAccessToken() => Completer<String>().future;
}

void main() {
  late FakeAuthRepository auth;
  late RouteAdapter adapter;
  late ProviderContainer container;

  setUp(() {
    auth = FakeAuthRepository(signedIn: true);
    adapter = RouteAdapter(serviceOf('a'));
    final secure = InMemorySecureStore();
    seedVectorIdentity(secure);
    container = ProviderContainer(
      overrides: [
        // The socket takes this one, and never gets a token to connect with.
        authRepositoryProvider.overrideWithValue(_NoToken()),
        muxbusClientProvider.overrideWithValue(
          MuxbusClient(auth, httpClientAdapter: adapter),
        ),
        pushPlatformProvider.overrideWithValue(FakePushPlatform()),
        pushApiProvider.overrideWithValue(FakePushApi()),
        secureStoreProvider.overrideWithValue(secure),
        deviceKeyStoreProvider.overrideWithValue(FakeDeviceKeyStore()),
      ],
    );
  });

  tearDown(() => container.dispose());

  Future<void> show(WidgetTester tester, Widget screen) => tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(theme: AppTheme.dark, home: screen),
    ),
  );

  /// Person A signs out (the screen leaves, as the router has it) and person B
  /// signs in during the same run.
  Future<void> becomeSomeoneElse(WidgetTester tester) async {
    await show(tester, const SizedBox());
    await container.read(authProvider.notifier).signOut();
    await tester.pumpAndSettle();
    adapter.routes
      ..clear()
      ..addAll(serviceOf('b'));
    await container.read(authProvider.notifier).signIn();
    await tester.pumpAndSettle();
  }

  /// Every frame of [screen] from the first: nothing of A's in any of them.
  Future<void> expectOnlyB(
    WidgetTester tester,
    Widget screen, {
    required Finder ofA,
    required Finder ofB,
  }) async {
    await show(tester, screen);
    for (var frame = 0; frame < 10; frame++) {
      expect(ofA, findsNothing, reason: 'frame $frame');
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    expect(ofA, findsNothing);
    expect(ofB, findsOneWidget);
  }

  testWidgets('the agent list is the signed-in person\'s', (tester) async {
    await show(tester, const AgentListScreen());
    await tester.pumpAndSettle();
    expect(find.text('agent-of-a'), findsOneWidget);

    await becomeSomeoneElse(tester);

    await expectOnlyB(
      tester,
      const AgentListScreen(),
      ofA: find.text('agent-of-a'),
      ofB: find.text('agent-of-b'),
    );
  });

  testWidgets('so is it after a session that ended by itself', (tester) async {
    await show(tester, const AgentListScreen());
    await tester.pumpAndSettle();

    await show(tester, const SizedBox());
    auth.ended.add(null);
    // The notifier listens to the repository the app was given.
    final app = container.read(authRepositoryProvider) as FakeAuthRepository;
    app.ended.add(null);
    await tester.pumpAndSettle();
    adapter.routes
      ..clear()
      ..addAll(serviceOf('b'));
    await container.read(authProvider.notifier).signIn();
    await tester.pumpAndSettle();

    await expectOnlyB(
      tester,
      const AgentListScreen(),
      ofA: find.text('agent-of-a'),
      ofB: find.text('agent-of-b'),
    );
  });

  testWidgets('so is the usage', (tester) async {
    await show(tester, const UsageScreen());
    await tester.pumpAndSettle();
    expect(find.text('MuxBus · Metered'), findsOneWidget);

    await becomeSomeoneElse(tester);

    await expectOnlyB(
      tester,
      const UsageScreen(),
      ofA: find.text('MuxBus · Metered'),
      ofB: find.text('MuxBus · Free tier'),
    );
  });

  testWidgets('so are an agent\'s messages', (tester) async {
    const screen = AgentDetailScreen(agentId: 'Camper');
    await show(tester, screen);
    await tester.pumpAndSettle();
    expect(find.text('message-of-a'), findsOneWidget);

    await becomeSomeoneElse(tester);

    await expectOnlyB(
      tester,
      screen,
      ofA: find.text('message-of-a'),
      ofB: find.text('message-of-b'),
    );
  });

  testWidgets('and words typed but not sent', (tester) async {
    const sheet = Scaffold(body: InjectionSheet(targetAgent: 'Camper'));
    await show(tester, sheet);
    await tester.enterText(find.byType(TextField), 'words of a');
    await tester.pumpAndSettle();

    await becomeSomeoneElse(tester);
    await show(tester, sheet);
    await tester.pumpAndSettle();

    // The draft is gone: there is nothing to send, so pressing does nothing.
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
  });

  testWidgets('the live connection is opened again for the next person', (
    tester,
  ) async {
    await show(tester, const SizedBox());
    await container.read(authProvider.future);
    final before = container.read(muxbusSocketProvider);

    await becomeSomeoneElse(tester);

    expect(container.read(muxbusSocketProvider), isNot(same(before)));
  });
}
