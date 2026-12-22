import 'package:agentmux_mobile/core/viewer/device_key_store.dart';
import 'package:agentmux_mobile/core/viewer/paired_host.dart';
import 'package:agentmux_mobile/core/viewer/paired_hosts_repository.dart';
import 'package:agentmux_mobile/core/viewer/pairing_service.dart';
import 'package:agentmux_mobile/core/viewer/viewer_client.dart';
import 'package:agentmux_mobile/features/feed/send_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/viewer/viewer_fakes.dart';

/// One screen of a paired computer over a scripted network.
class PairedScreen {
  PairedScreen(this.adapter);

  final FakeAdapter adapter;
  final store = InMemorySecureStore();
  final keys = FakeDeviceKeyStore();
  final drafts = <String, String>{};
  final paired = testPairedHost();
  PairingMatch get pairing =>
      PairingMatch(paired: paired, host: paired.host, port: paired.port);

  /// Lets the fake transport's futures and stream chunks run.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  Future<void> pump(WidgetTester tester, Widget screen) async {
    await PairedHostsRepository(store).save([paired]);
    await keys.create(deviceKeyAlias(paired.id));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secureStoreProvider.overrideWithValue(store),
          deviceKeyStoreProvider.overrideWithValue(keys),
          feedDraftsProvider.overrideWithValue(drafts),
          viewerClientFactoryProvider.overrideWithValue(
            ({required host, required port, required fingerprint, token}) =>
                ViewerClient(
                  host: host,
                  port: port,
                  fingerprint: fingerprint,
                  token: token,
                  adapter: adapter,
                ),
          ),
        ],
        child: MaterialApp(home: screen),
      ),
    );
    await settle(tester);
  }

  /// Discovery finds the computer at [host], and the app goes to the
  /// background and back, which reconnects.
  Future<void> move(WidgetTester tester, String host) async {
    final notifier = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    ).read(pairedHostsProvider.notifier);
    await notifier.updateEndpoint(paired.id, host, paired.port);
    final before = adapter.requests.length;
    Future<void> go(List<AppLifecycleState> states) async {
      states.forEach(tester.binding.handleAppLifecycleStateChanged);
      await settle(tester);
    }

    await go([
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    await go([
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    expect(adapter.requests.length, greaterThan(before), reason: 'reconnected');
  }

  /// Disposes the screen, which closes its stream and timers.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }
}
