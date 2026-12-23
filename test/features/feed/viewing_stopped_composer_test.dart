import 'package:agentmux_mobile/core/discovery/models/lan_instance.dart';
import 'package:agentmux_mobile/features/feed/agent_feed_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/viewer/viewer_fakes.dart';
import 'paired_screen_fakes.dart';

void main() {
  testWidgets('the message box does not say reconnecting while viewing is stopped', (tester) async {
    final adapter = FakeAdapter([
      const FakeResponse(403, json: {'error': 'n', 'reason': 'stopped_by_host'}),
    ])
      ..hello = const FakeResponse(
        200,
        json: {'hostname': 'host-a', 'device_id': 'dev-1', 'send': 'allowed'},
      );
    final s = PairedScreen(adapter);
    await s.pump(
      tester,
      AgentFeedScreen(
        pairing: s.pairing,
        agent: const LanAgent(name: 'AgentA', kind: AgentKind.host),
        instance: const LanInstance(
          hostname: 'host-a',
          version: '0.60.0',
          address: '198.51.100.20',
          port: 29700,
          authKey: 'k',
          channel: 'stable',
          installId: testInstallId,
        ),
      ),
    );

    expect(find.text('Viewing was stopped on the computer'), findsOneWidget);
    final box = tester.widget<TextField>(find.byType(TextField));
    expect(box.decoration!.hintText, 'Viewing is stopped');
    await s.unmount(tester);
  });
}
