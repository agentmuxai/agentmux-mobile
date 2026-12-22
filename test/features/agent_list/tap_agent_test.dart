import 'package:agentmux_mobile/app.dart';
import 'package:agentmux_mobile/core/push/push_service.dart';
import 'package:agentmux_mobile/core/viewer/device_key_store.dart';
import 'package:agentmux_mobile/core/viewer/paired_hosts_repository.dart';
import 'package:agentmux_mobile/features/agent_detail/agent_detail_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_fakes.dart';
import '../../core/push/push_fakes.dart';
import '../../core/viewer/viewer_fakes.dart';
import '../welcome/welcome_fakes.dart';
import 'cloud_agent_fakes.dart';

void main() {
  for (final id in ['loap', 'build box/2']) {
    testWidgets('tapping "$id" in the Agents tab opens its screen', (
      tester,
    ) async {
      final cloud = FakeCloud(
        routes: {
          '/api/agents': FakeAnswer(200, {
            'agents': [
              {'id': id, 'last_seen': '2026-01-01T00:00:00Z'},
            ],
          }),
        },
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...cloud.overrides,
            welcomeAlreadySeen,
            pushPlatformProvider.overrideWithValue(
              FakePushPlatform(supported: false),
            ),
            secureStoreProvider.overrideWithValue(InMemorySecureStore()),
            deviceKeyStoreProvider.overrideWithValue(FakeDeviceKeyStore()),
          ],
          child: const AgentMuxApp(),
        ),
      );
      // The start screen keeps timers running: step the clock.
      Future<void> settle() async {
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 300));
        }
      }

      await settle();
      GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/agents');
      await settle();

      await tester.tap(find.text(id));
      await settle();

      expect(find.byType(AgentDetailScreen), findsOneWidget);
      expect(
        tester.widget<AgentDetailScreen>(find.byType(AgentDetailScreen)).agentId,
        id,
      );
      await tester.pump(const Duration(seconds: 6));
    });
  }
}
