import 'dart:async';

import 'package:agentmux_mobile/features/agent_detail/agent_detail_screen.dart';
import 'package:agentmux_mobile/features/injection/injection_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/auth/auth_fakes.dart';
import '../agent_list/cloud_agent_fakes.dart';

const _inject = '/reactive/inject';

FakeAnswer _queued({bool? inAccount, int? keptFor = 1800}) => FakeAnswer(200, {
  'success': true,
  'injection_id': 'inj-1',
  'target_agent': 'loap',
  'priority': 'normal',
  'created_at': '2026-01-01T00:00:00Z',
  if (inAccount != null) 'target_in_account': inAccount,
  if (keptFor != null) 'delivery_ttl_seconds': keptFor,
});

void main() {
  late FakeCloud cloud;

  Future<void> pump(WidgetTester tester, FakeAnswer answer) async {
    cloud = FakeCloud(routes: {_inject: answer});
    await tester.pumpWidget(
      ProviderScope(
        overrides: cloud.overrides,
        child: const MaterialApp(home: AgentDetailScreen(agentId: 'loap')),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
  }

  Future<void> send(WidgetTester tester) async {
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
  }

  /// Lets the confirmation leave the screen.
  Future<void> wait(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  }

  List<Map<String, dynamic>> sent() => [
    for (final r in cloud.adapter.requests)
      if (r.uri.path == _inject) jsonBody(r),
  ];

  testWidgets('a second send to the same agent closes the sheet too', (
    tester,
  ) async {
    await pump(tester, _queued());
    for (final text in ['one', 'two']) {
      await open(tester);
      await type(tester, text);
      await send(tester);
      expect(find.byType(InjectionSheet), findsNothing, reason: text);
      expect(find.textContaining('Queued'), findsOneWidget, reason: text);
      await wait(tester);
    }
    expect(sent().map((b) => b['message']), ['one', 'two']);
  });

  testWidgets('a reopened sheet never sends text that is not on screen', (
    tester,
  ) async {
    await pump(tester, _queued());
    await open(tester);
    await type(tester, 'half a thought');
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    await open(tester);

    expect(find.text('half a thought'), findsNothing);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
  });

  for (final (name, answer, said) in [
    (
      'a queued message says how long it is kept',
      _queued(inAccount: true),
      'Queued. Kept 30 min for the agent to pick up.',
    ),
    (
      'a longer keeping time is said in hours',
      _queued(keptFor: 7200),
      'Queued. Kept 2 h for the agent to pick up.',
    ),
    (
      'a name not in the account is said so',
      _queued(inAccount: false),
      'No agent of that name in your account. Kept 30 min in case one signs in.',
    ),
    (
      'no keeping time, none claimed',
      _queued(keptFor: null),
      'Queued for the agent.',
    ),
  ]) {
    testWidgets(name, (tester) async {
      await pump(tester, answer);
      await open(tester);
      await type(tester, 'hello');
      await send(tester);

      expect(find.text(said), findsOneWidget);
      expect(find.text('Injection sent'), findsNothing);
      await wait(tester);
    });
  }

  testWidgets('a try after a lost answer carries the same key', (tester) async {
    await pump(tester, const FakeAnswer.offline());
    await open(tester);
    await type(tester, 'deploy it');
    await send(tester);
    await send(tester);
    cloud.adapter.routes[_inject] = _queued();
    await send(tester);
    await wait(tester);
    await open(tester);
    await type(tester, 'deploy it');
    await send(tester);
    await wait(tester);

    final keys = sent().map((b) => b['idempotency_key']).toList();
    expect(keys, hasLength(4));
    expect(keys[0], isA<String>().having((k) => k.length, 'length', 32));
    expect(keys[1], keys[0]);
    expect(keys[2], keys[0]);
    expect(keys[3], isNot(keys[0]), reason: 'a new message gets a new key');
  });

  testWidgets('changed text after a lost answer gets a new key', (tester) async {
    await pump(tester, const FakeAnswer.offline());
    await open(tester);
    await type(tester, 'deploy it');
    await send(tester);
    await type(tester, 'deploy it tonight');
    await send(tester);

    final keys = sent().map((b) => b['idempotency_key']).toList();
    expect(keys[0], isNotNull);
    expect(keys[1], isNot(keys[0]));
  });

  testWidgets('a send that fails after the sheet is closed says so, and keeps '
      'the text and its key', (tester) async {
    await pump(tester, const FakeAnswer.offline());
    await open(tester);
    await type(tester, 'deploy it');
    final answer = Completer<void>();
    cloud.adapter.held = answer.future;
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(InjectionSheet), findsNothing);

    cloud.adapter.held = null;
    answer.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining("Didn't send to loap"), findsOneWidget);
    await wait(tester);

    await open(tester);
    expect(find.text('deploy it'), findsOneWidget);
    cloud.adapter.routes[_inject] = _queued();
    await send(tester);
    await wait(tester);
    final keys = sent().map((b) => b['idempotency_key']).toList();
    expect(keys, hasLength(2));
    expect(keys[1], keys[0]);

    await open(tester);
    expect(find.text('deploy it'), findsNothing, reason: 'it has been sent');
  });

  testWidgets('a used-up allowance shows no figures of the app\'s own', (
    tester,
  ) async {
    await pump(
      tester,
      const FakeAnswer(402, {
        'error': 'quota_exceeded',
        'message': 'You have used your free messages for this month.',
      }),
    );
    await open(tester);
    await type(tester, 'hello');
    await send(tester);

    expect(find.byType(AlertDialog), findsNothing);
    expect(
      find.text('You have used your free messages for this month.'),
      findsOneWidget,
    );
  });
}
