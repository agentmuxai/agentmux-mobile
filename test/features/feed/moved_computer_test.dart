import 'dart:typed_data';

import 'package:agentmux_mobile/core/discovery/models/lan_instance.dart';
import 'package:agentmux_mobile/features/discovery/qr_scan_screen.dart';
import 'package:agentmux_mobile/features/feed/agent_feed_screen.dart';
import 'package:agentmux_mobile/features/sysinfo/sysinfo_screen.dart';
import 'package:agentmux_mobile/features/terminal/terminal_screen.dart';
import 'package:agentmux_mobile/features/tower/tower_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/viewer/viewer_fakes.dart';
import 'paired_screen_fakes.dart';

const _moved = '198.51.100.99';
const _open = FakeResponse(200, keepOpen: true, chunks: <String>[]);
const _refused = FakeResponse(409, json: {'error': 'n', 'reason': 'not_running'});

const _instance = LanInstance(
  hostname: 'host-a',
  version: '0.60.0',
  address: '198.51.100.20',
  port: 29700,
  authKey: 'k',
  channel: 'stable',
  installId: testInstallId,
);

Widget _feed(PairedScreen s) => AgentFeedScreen(
  pairing: s.pairing,
  agent: const LanAgent(name: 'AgentA', kind: AgentKind.host),
  instance: _instance,
);

FakeAdapter _adapter(List<FakeResponse> script) => FakeAdapter(script)
  ..hello = const FakeResponse(
    200,
    json: {'hostname': 'host-a', 'device_id': 'dev-1', 'send': 'allowed'},
  );

void main() {
  for (final (name, screen) in <(String, Widget Function(PairedScreen))>[
    ('the feed', _feed),
    (
      'a terminal',
      (s) => TerminalScreen(pairing: s.pairing, blockId: 'b', label: 'build'),
    ),
    ('CPU and memory', (s) => SysinfoScreen(pairing: s.pairing)),
  ]) {
    testWidgets('$name reconnects where the computer now is', (tester) async {
      final s = PairedScreen(_adapter([_open]));
      await s.pump(tester, screen(s));
      expect(s.adapter.requests.single.uri.host, s.paired.host);

      await s.move(tester, _moved);

      expect(s.adapter.requests.last.uri.host, _moved);
      await s.unmount(tester);
    });
  }

  testWidgets('Tower asks where the computer now is', (tester) async {
    // Tower asks and is answered, unlike the screens above that hold a stream.
    const notShared = FakeResponse(403, json: {'error': 'n'});
    final s = PairedScreen(_adapter([notShared, notShared]));
    await s.pump(tester, TowerScreen(pairing: s.pairing));
    expect(s.adapter.requests.single.uri.host, s.paired.host);

    await s.move(tester, _moved);

    expect(s.adapter.requests.last.uri.host, _moved);
    await s.unmount(tester);
  });

  testWidgets('a message goes where the computer now is', (tester) async {
    final s = PairedScreen(_adapter([_open, _open, _refused]));
    await s.pump(tester, _feed(s));
    await s.move(tester, _moved);
    // The second stream is live again.
    s.adapter.open.last.add(
      Uint8List.fromList(
        'event: snapshot\nid: 1:0\ndata: {"provider":"claude","gen":1,"from_line":0,"next_line":0,"lines":[]}\n\n'
            .codeUnits,
      ),
    );
    await s.settle(tester);

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.widgetWithIcon(IconButton, Icons.send));
    await s.settle(tester);

    final post = s.adapter.requests.last;
    expect(post.method, 'POST');
    expect(post.uri.host, _moved);
    await s.unmount(tester);
  });

  const snapshot = FakeResponse(
    200,
    keepOpen: true,
    chunks: [
      'event: snapshot\nid: 1:0\ndata: {"provider":"claude","gen":1,"from_line":0,"next_line":0,"lines":[]}\n\n',
    ],
  );

  Future<void> failSend(WidgetTester tester, PairedScreen s) async {
    await tester.enterText(find.byType(TextField), 'deploy it');
    await tester.pump();
    await tester.tap(find.widgetWithIcon(IconButton, Icons.send));
    await s.settle(tester);
    expect(find.textContaining("Didn't send"), findsOneWidget);
  }

  testWidgets('leaving the screen keeps the failed message and the draft', (
    tester,
  ) async {
    final s = PairedScreen(_adapter([snapshot, _refused]));
    await s.pump(tester, _feed(s));
    await failSend(tester, s);
    await tester.enterText(find.byType(TextField), 'and then test');
    await tester.pump();

    await s.unmount(tester);

    expect(s.drafts['${s.paired.id}/AgentA'], 'and then test');
  });

  testWidgets('pairing again keeps the failed message', (
    tester,
  ) async {
    final s = PairedScreen(
      _adapter([
        snapshot,
        const FakeResponse(403, json: {'error': 'n', 'reason': 'pair_again'}),
        snapshot,
      ]),
    );
    await s.pump(tester, _feed(s));
    await failSend(tester, s);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send a message…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pair again'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    // The scanner answers with the computer, paired again.
    Navigator.of(tester.element(find.byType(QrScanScreen))).pop(s.paired);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await s.settle(tester);

    expect(find.text('deploy it'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    await s.unmount(tester);
  });
}
