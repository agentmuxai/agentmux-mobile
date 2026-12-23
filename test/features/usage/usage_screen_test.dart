import 'package:agentmux_mobile/core/api/api_provider.dart';
import 'package:agentmux_mobile/core/api/cloud_refusal.dart';
import 'package:agentmux_mobile/core/api/muxbus_client.dart';
import 'package:agentmux_mobile/core/auth/auth_provider.dart';
import 'package:agentmux_mobile/features/usage/usage_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/auth/auth_fakes.dart';
import '../agent_list/cloud_agent_fakes.dart';

const _usage = {
  'period': '2026-01',
  'resources': {
    'jekt_messages': {
      'count': 12,
      'free_limit': 2000,
      'billable': 0,
      'unit_price_usd': 0.001,
    },
    'emails': {
      'count': 3,
      'free_limit': 200,
      'billable': 0,
      'unit_price_usd': 0.001,
    },
  },
  'estimated_bill_usd': 0,
  'next_reset': '2026-02-01T00:00:00Z',
};

FakeAnswer _messages(int count) => FakeAnswer(200, {
      'resources': {
        'jekt_messages': {'count': count, 'free_limit': 2000},
      },
    });

void main() {
  Future<void> show(WidgetTester tester, ProviderContainer container, Widget screen) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: MaterialApp(home: screen)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pump(WidgetTester tester, String tier) async {
    final cloud = FakeCloud(
      routes: {
        '/usage/current': const FakeAnswer(200, _usage),
        '/billing/tier': FakeAnswer(200, {'billing_tier': tier}),
      },
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: cloud.overrides,
        child: const MaterialApp(home: UsageScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows the counts and limits the service answered', (
    tester,
  ) async {
    await pump(tester, 'free');

    expect(find.text('Messages'), findsOneWidget);
    expect(find.text('12 / 2000'), findsOneWidget);
    expect(find.text('3 / 200'), findsOneWidget);
    expect(find.text('resources'), findsNothing);
  });

  testWidgets('a metered account is told the answered price', (tester) async {
    await pump(tester, 'metered');

    expect(find.text(r'Pay-as-you-go · $0.001 per message above the free allowance'), findsOneWidget);
  });

  testWidgets('an owner account is told it is not billed', (tester) async {
    await pump(tester, 'owner');

    expect(find.text('This account is not billed'), findsOneWidget);
    expect(find.textContaining('Pay-as-you-go'), findsNothing);
    expect(find.textContaining('Metered'), findsNothing);
  });

  /// Usage over a cloud whose message count the test changes.
  Future<(FakeCloud, ProviderContainer)> open(WidgetTester tester) async {
    final cloud = FakeCloud(
      routes: {
        '/usage/current': _messages(10),
        '/billing/tier': const FakeAnswer(200, {'billing_tier': 'free'}),
      },
    );
    // The client reports refusals as the app's does.
    final container = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(cloud.auth),
      muxbusClientProvider.overrideWith(
        (ref) => MuxbusClient(
          cloud.auth,
          httpClientAdapter: cloud.adapter,
          onRefusal: (refusal) => ref.read(cloudRefusalProvider.notifier).state = refusal,
        ),
      ),
    ]);
    addTearDown(container.dispose);
    await show(tester, container, const UsageScreen());
    expect(find.text('10 / 2000'), findsOneWidget);
    cloud.adapter.routes['/usage/current'] = _messages(20);
    return (cloud, container);
  }

  /// No spinner shows while figures already on screen are read again, so
  /// nothing else keeps frames coming until the answer is in.
  Future<void> reread(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  testWidgets('opened again, the figures are read again', (tester) async {
    final (_, container) = await open(tester);

    await show(tester, container, const SizedBox());
    await show(tester, container, const UsageScreen());

    expect(find.text('20 / 2000'), findsOneWidget);
  });

  testWidgets('the app coming back reads them again', (tester) async {
    await open(tester);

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
    await reread(tester);

    expect(find.text('20 / 2000'), findsOneWidget);
  });

  testWidgets('a refused read of the figures is not tried again by it', (tester) async {
    final (cloud, container) = await open(tester);
    // The reading is refused too: the client reports that refusal as well.
    cloud.adapter.routes['/usage/current'] = const FakeAnswer(429, {'error': 'slow-down', 'message': 'slow down'});
    int reads() => cloud.adapter.requests.where((r) => r.uri.path == '/usage/current').length;
    final before = reads();

    container.read(cloudRefusalProvider.notifier).state =
        const CloudRefusal(kind: CloudRefusalKind.allowance, message: 'used up');
    for (var i = 0; i < 5; i++) {
      await reread(tester);
    }

    expect(reads(), before + 1);
  });

  testWidgets('a refusal reads them again', (tester) async {
    final (_, container) = await open(tester);

    container.read(cloudRefusalProvider.notifier).state =
        const CloudRefusal(kind: CloudRefusalKind.allowance, message: 'used up');
    await reread(tester);

    expect(find.text('20 / 2000'), findsOneWidget);
  });
}
