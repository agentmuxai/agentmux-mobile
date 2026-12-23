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

void main() {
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
}
