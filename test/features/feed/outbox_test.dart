import 'dart:async';
import 'dart:typed_data';

import 'package:agentmux_mobile/core/discovery/models/lan_instance.dart';
import 'package:agentmux_mobile/features/feed/agent_feed_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/viewer/viewer_fakes.dart';
import 'paired_screen_fakes.dart';

const _instance = LanInstance(
  hostname: 'host-a',
  version: '0.60.0',
  address: '198.51.100.20',
  port: 29700,
  authKey: 'k',
  channel: 'stable',
  installId: testInstallId,
);

const _snapshot = FakeResponse(
  200,
  keepOpen: true,
  chunks: [
    'event: snapshot\nid: 1:0\ndata: {"provider":"claude","gen":1,"from_line":0,"next_line":0,"lines":[]}\n\n',
  ],
);

/// A computer whose answer to a sent message is held until the test lets it go.
class _HeldSend extends FakeAdapter {
  _HeldSend() : super([_snapshot]) {
    hello = const FakeResponse(
      200,
      json: {'hostname': 'host-a', 'device_id': 'dev-1', 'send': 'allowed'},
    );
  }

  final sent = <Object?>[];
  Completer<void> held = Completer<void>();

  /// The answer once let go: the computer took it, else no answer at all.
  var takes = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.method != 'POST') {
      return super.fetch(options, requestStream, cancelFuture);
    }
    sent.add(options.data);
    await held.future;
    if (takes) {
      return ResponseBody.fromString(
        '{"message_id":"x","state":"delivered"}',
        202,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    throw DioException.receiveTimeout(
      timeout: const Duration(seconds: 20),
      requestOptions: options,
    );
  }
}

String _messageId(Object? body) => RegExp(
  r'message_id\W+([0-9a-f-]{36})',
).firstMatch('$body')!.group(1)!;

void main() {
  late PairedScreen s;
  late _HeldSend computer;
  late ValueNotifier<bool> onScreen;

  Future<void> open(WidgetTester tester) async {
    computer = _HeldSend();
    s = PairedScreen(computer);
    onScreen = ValueNotifier(true);
    await s.pump(
      tester,
      ValueListenableBuilder(
        valueListenable: onScreen,
        builder: (_, on, _) => on
            ? AgentFeedScreen(
                pairing: s.pairing,
                agent: const LanAgent(name: 'AgentA', kind: AgentKind.host),
                instance: _instance,
              )
            : const SizedBox(),
      ),
    );
    await tester.enterText(find.byType(TextField), 'deploy it');
    await tester.pump();
    await tester.tap(find.widgetWithIcon(IconButton, Icons.send));
    await s.settle(tester);
    expect(computer.sent, hasLength(1));
  }

  Future<void> show(WidgetTester tester, bool on) async {
    onScreen.value = on;
    await s.settle(tester);
  }

  testWidgets('a message that fails after the screen is left comes back to '
      'try again with the same id', (tester) async {
    await open(tester);
    await show(tester, false);
    computer.held.complete();
    await s.settle(tester);
    await show(tester, true);

    expect(find.text('deploy it'), findsOneWidget);
    expect(find.textContaining('it may have arrived'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '');

    computer.held = Completer<void>();
    await tester.tap(find.text('Try again'));
    await s.settle(tester);
    expect(computer.sent, hasLength(2));
    expect(_messageId(computer.sent[1]), _messageId(computer.sent[0]));
    await s.unmount(tester);
  });

  testWidgets('one the computer takes after the screen was left and opened '
      'again does not stay as sending', (tester) async {
    await open(tester);
    computer.takes = true;
    await show(tester, false);
    await show(tester, true);
    computer.held.complete();
    await s.settle(tester);
    expect(find.text('deploy it'), findsOneWidget);

    await tester.pump(const Duration(seconds: 31));
    await s.settle(tester);
    expect(find.text('deploy it'), findsNothing);
    await s.unmount(tester);
  });

  testWidgets('a failed message stays above the system buttons while there is '
      'no message box yet', (tester) async {
    tester.view.padding = const FakeViewPadding(bottom: 144);
    tester.view.viewPadding = const FakeViewPadding(bottom: 144);
    addTearDown(tester.view.reset);
    await open(tester);
    await show(tester, false);
    computer.held.complete();
    await s.settle(tester);
    // The computer has not said yet whether this phone may send.
    computer.hello = const FakeResponse(503, json: {});
    await show(tester, true);

    expect(find.byType(TextField), findsNothing);
    final screen = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final buttons = 144 / tester.view.devicePixelRatio;
    expect(
      tester.getRect(find.widgetWithText(TextButton, 'Try again')).bottom,
      lessThanOrEqualTo(screen - buttons),
    );
    await s.unmount(tester);
  });

  testWidgets('a message still on its way is shown when the screen is opened '
      'again, and then says how it went', (tester) async {
    await open(tester);
    await show(tester, false);
    await show(tester, true);
    expect(find.text('deploy it'), findsOneWidget);
    expect(find.textContaining('it may have arrived'), findsNothing);

    computer.held.complete();
    await s.settle(tester);
    expect(find.textContaining('it may have arrived'), findsOneWidget);
    await s.unmount(tester);
  });
}
