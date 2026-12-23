import 'package:agentmux_mobile/core/push/push_models.dart';
import 'package:agentmux_mobile/core/push/push_platform.dart';
import 'package:agentmux_mobile/core/push/push_service.dart';
import 'package:agentmux_mobile/core/viewer/device_key_store.dart';
import 'package:agentmux_mobile/core/viewer/paired_hosts_repository.dart';
import 'package:agentmux_mobile/features/notifications/history_screen.dart';
import 'package:agentmux_mobile/features/notifications/notifications_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../core/push/push_fakes.dart';
import '../../core/viewer/viewer_fakes.dart';

class _Rig {
  _Rig({bool supported = true}) : platform = FakePushPlatform(supported: supported);
  final FakePushPlatform platform;
  final api = FakePushApi();
  final store = InMemorySecureStore();
  final keys = FakeDeviceKeyStore();

  List<Override> get overrides => [
        pushPlatformProvider.overrideWithValue(platform),
        pushApiProvider.overrideWithValue(api),
        secureStoreProvider.overrideWithValue(store),
        deviceKeyStoreProvider.overrideWithValue(keys),
      ];

  Future<void> pump(WidgetTester tester, Widget home) async {
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => home),
      GoRoute(path: '/notifications', builder: (_, __) => const HistoryScreen()),
      GoRoute(path: '/settings', builder: (_, __) => const Scaffold(body: Text('settings page'))),
    ]);
    await tester.pumpWidget(ProviderScope(overrides: overrides, child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
  }
}

Widget _section() => const Scaffold(body: SingleChildScrollView(child: NotificationsSection()));

void main() {
  group('Notifications in Settings', () {
    testWidgets('shows nothing on a device that cannot receive pushes', (tester) async {
      final r = _Rig(supported: false);
      await r.pump(tester, _section());
      expect(find.text('NOTIFICATIONS'), findsNothing);
    });

    testWidgets('offers to turn them on, and turning on registers this phone', (tester) async {
      final r = _Rig();
      await r.pump(tester, _section());
      expect(find.text('NOTIFICATIONS'), findsOneWidget);
      expect(find.byKey(const ValueKey('push-enable')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('push-enable')));
      await tester.pumpAndSettle();
      expect(r.platform.permissionAsks, 1);
      expect(r.api.registrations, hasLength(1));
      expect(find.byKey(const ValueKey('push-device')), findsOneWidget);
      expect(find.byKey(const ValueKey('push-history')), findsOneWidget);
    });

    testWidgets('a refusal at the system prompt says where to allow them', (tester) async {
      final r = _Rig();
      r.platform.permission = PushPermission.denied;
      await r.pump(tester, _section());
      await tester.tap(find.byKey(const ValueKey('push-enable')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('push-denied')), findsOneWidget);
      expect(find.textContaining('system settings'), findsOneWidget);
      expect(r.api.registrations, isEmpty);
    });

    testWidgets('a build with no push configuration says so', (tester) async {
      final r = _Rig();
      r.platform.current = null;
      await r.pump(tester, _section());
      await tester.tap(find.byKey(const ValueKey('push-enable')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('push-unavailable')), findsOneWidget);
    });

    testWidgets('a phone turned on before with no token can ask again', (tester) async {
      final r = _Rig();
      seedVectorIdentity(r.store);
      r.platform.current = null;
      await r.pump(tester, _section());
      expect(find.byKey(const ValueKey('push-unavailable')), findsOneWidget);
      r.platform.current = const PushToken(platform: 'ios', token: 'aa11', apnsEnv: 'sandbox');
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(r.platform.permissionAsks, 1);
      expect(find.byKey(const ValueKey('push-device')), findsOneWidget);
    });

    testWidgets('a first turn-on with no connection can be tried again', (tester) async {
      final r = _Rig();
      r.platform.tokenFailure = const PushNoToken();
      await r.pump(tester, _section());
      await tester.tap(find.byKey(const ValueKey('push-enable')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('push-failed')), findsOneWidget);
      expect(find.textContaining('not available in this build'), findsNothing);
      r.platform.tokenFailure = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('push-device')), findsOneWidget);
    });

    Future<_Rig> turnedOn(WidgetTester tester) async {
      final r = _Rig();
      seedVectorIdentity(r.store);
      await r.pump(tester, _section());
      return r;
    }

    testWidgets('a phone turned on before shows the controls', (tester) async {
      await turnedOn(tester);
      expect(find.byKey(const ValueKey('push-device')), findsOneWidget);
      expect(find.byKey(const ValueKey('push-account')), findsOneWidget);
      expect(find.byKey(const ValueKey('push-quiet')), findsOneWidget);
      // The quiet-hours times and the urgent switch appear with quiet hours.
      expect(find.byKey(const ValueKey('push-urgent')), findsNothing);
    });

    testWidgets('this phone and all phones have their own switches', (tester) async {
      final r = await turnedOn(tester);
      await tester.tap(find.byKey(const ValueKey('push-device')));
      await tester.pumpAndSettle();
      expect(r.api.log, contains('device-enabled false'));
      await tester.tap(find.byKey(const ValueKey('push-account')));
      await tester.pumpAndSettle();
      expect(r.api.prefs.enabled, isFalse);
    });

    testWidgets('quiet hours start at 22:00 to 07:00 in this phone\'s zone, and urgent can break them', (tester) async {
      final r = await turnedOn(tester);
      await tester.tap(find.byKey(const ValueKey('push-quiet')));
      await tester.pumpAndSettle();
      expect(r.api.prefs.quiet, const QuietHours(start: '22:00', end: '07:00', tz: 'America/Los_Angeles'));
      expect(find.text('22:00 to 07:00 (America/Los_Angeles)'), findsOneWidget);
      expect(find.byKey(const ValueKey('push-quiet-start')), findsOneWidget);
      expect(find.byKey(const ValueKey('push-quiet-end')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('push-urgent')));
      await tester.pumpAndSettle();
      expect(r.api.prefs.urgentBreaksQuiet, isTrue);
      await tester.tap(find.byKey(const ValueKey('push-quiet')));
      await tester.pumpAndSettle();
      expect(r.api.prefs.quiet, isNull);
      expect(find.byKey(const ValueKey('push-urgent')), findsNothing);
    });

    testWidgets('a muted agent is listed and can be unmuted', (tester) async {
      final r = _Rig();
      seedVectorIdentity(r.store);
      r.api.prefs = const PushPrefs(mutedAgents: ['loap']);
      await r.pump(tester, _section());
      expect(find.text('loap is muted'), findsOneWidget);
      await tester.tap(find.text('Unmute'));
      await tester.pumpAndSettle();
      expect(r.api.prefs.mutedAgents, isEmpty);
      expect(find.text('loap is muted'), findsNothing);
    });

    testWidgets('stopping notifications removes this phone and offers to turn them on again', (tester) async {
      final r = await turnedOn(tester);
      await tester.ensureVisible(find.byKey(const ValueKey('push-stop')));
      await tester.tap(find.byKey(const ValueKey('push-stop')));
      await tester.pumpAndSettle();
      expect(r.api.log.any((l) => l.startsWith('delete-device')), isTrue);
      expect(r.store.values['push.key'], isNull);
      expect(find.byKey(const ValueKey('push-enable')), findsOneWidget);
    });

    testWidgets('the history row opens the history screen', (tester) async {
      final r = await turnedOn(tester);
      r.api.inbox = [inboxItem('a', 1000)];
      await tester.ensureVisible(find.byKey(const ValueKey('push-history')));
      await tester.tap(find.byKey(const ValueKey('push-history')));
      await tester.pumpAndSettle();
      expect(find.text('loap@narko'), findsOneWidget);
    });
  });

  group('the history screen', () {
    Future<_Rig> open(WidgetTester tester, List<InboxItem> items) async {
      final r = _Rig();
      seedVectorIdentity(r.store);
      r.api.inbox = items;
      await r.pump(tester, const HistoryScreen());
      return r;
    }

    testWidgets('says so when there is nothing yet', (tester) async {
      await open(tester, []);
      expect(find.byKey(const ValueKey('history-empty')), findsOneWidget);
    });

    testWidgets('shows who sent a note, from the service, and the opened words as plain text', (tester) async {
      await open(tester, [inboxItem('a', 1000)]);
      expect(find.byKey(const ValueKey('note-from-a')), findsOneWidget);
      expect(find.text('loap@narko'), findsOneWidget);
      expect(find.text('PR #9 is ready'), findsOneWidget);
      expect(find.text('Merge when you are.'), findsOneWidget);
      // Plain text: no tappable link text anywhere in a note.
      expect(find.byType(RichText).evaluate().where((e) => (e.widget as RichText).text.toPlainText().contains('http')), isEmpty);
    });

    testWidgets('labels a held note and a note that cannot be opened here', (tester) async {
      await open(tester, [
        inboxItem('a', 2000, state: PushItemState.held, reason: 'quiet_hours'),
        inboxItem('b', 1000, vector: false),
      ]);
      expect(find.textContaining('Held back: quiet hours'), findsOneWidget);
      expect(find.text('This note could not be opened on this phone.'), findsOneWidget);
    });

    testWidgets('pages older notes in', (tester) async {
      await open(tester, [inboxItem('a', 3000), inboxItem('b', 2000), inboxItem('c', 1000)]);
      expect(find.byKey(const ValueKey('note-c')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('history-more')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('note-c')), findsOneWidget);
      expect(find.byKey(const ValueKey('history-more')), findsNothing);
    });

    testWidgets('deletes one note from its menu', (tester) async {
      final r = await open(tester, [inboxItem('a', 2000), inboxItem('b', 1000)]);
      await tester.tap(find.byKey(const ValueKey('note-menu-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(r.api.log, contains('delete-item a'));
      expect(find.byKey(const ValueKey('note-a')), findsNothing);
      expect(find.byKey(const ValueKey('note-b')), findsOneWidget);
    });

    testWidgets('mutes the agent from a note, and does not offer it again', (tester) async {
      final r = await open(tester, [inboxItem('a', 2000)]);
      await tester.tap(find.byKey(const ValueKey('note-menu-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mute loap'));
      await tester.pumpAndSettle();
      expect(r.api.prefs.mutedAgents, ['loap']);
      await tester.tap(find.byKey(const ValueKey('note-menu-a')));
      await tester.pumpAndSettle();
      expect(find.text('Mute loap'), findsNothing);
    });

    testWidgets('clearing asks in a panel, not a dialog, and Cancel deletes nothing', (tester) async {
      final r = await open(tester, [inboxItem('a', 2000)]);
      await tester.tap(find.byKey(const ValueKey('history-clear')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byKey(const ValueKey('history-clear-confirm')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('history-clear-cancel')));
      await tester.pumpAndSettle();
      expect(r.api.log, isNot(contains('clear')));
      expect(find.byKey(const ValueKey('note-a')), findsOneWidget);
    });

    testWidgets('confirming clears the whole history', (tester) async {
      final r = await open(tester, [inboxItem('a', 2000), inboxItem('b', 1000)]);
      await tester.tap(find.byKey(const ValueKey('history-clear')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('history-clear-confirm')));
      await tester.pumpAndSettle();
      expect(r.api.log, contains('clear'));
      expect(find.byKey(const ValueKey('history-empty')), findsOneWidget);
    });
  });
}
