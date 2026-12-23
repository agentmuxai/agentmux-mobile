import 'dart:async';
import 'dart:convert';

import 'package:agentmux_mobile/core/push/push_models.dart';
import 'package:agentmux_mobile/core/push/push_platform.dart';
import 'package:agentmux_mobile/core/push/push_service.dart';
import 'package:agentmux_mobile/core/viewer/device_key_store.dart';
import 'package:agentmux_mobile/core/viewer/paired_hosts_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../viewer/viewer_fakes.dart';
import 'push_fakes.dart';

class Rig {
  Rig({bool supported = true}) : platform = FakePushPlatform(supported: supported) {
    start();
  }

  /// The app started again on the same phone: what is stored stays, what was
  /// in memory is gone.
  void start() {
    _running?.dispose();
    container = _running = ProviderContainer(overrides: [
      pushPlatformProvider.overrideWithValue(platform),
      pushApiProvider.overrideWithValue(api),
      secureStoreProvider.overrideWithValue(store),
      deviceKeyStoreProvider.overrideWithValue(keys),
    ]);
  }

  final FakePushPlatform platform;
  final api = FakePushApi();
  final store = InMemorySecureStore();
  final keys = FakeDeviceKeyStore();
  late ProviderContainer container;
  ProviderContainer? _running;

  PushController get push => container.read(pushControllerProvider.notifier);
  PushState get state => container.read(pushControllerProvider);
  HistoryController get history => container.read(historyControllerProvider.notifier);
  HistoryState get historyState => container.read(historyControllerProvider);
}

void main() {
  test('a device that cannot receive pushes stays unsupported and does nothing', () async {
    final r = Rig(supported: false);
    expect(r.state.status, PushStatus.unsupported);
    await r.push.enable();
    await r.push.load();
    await r.push.forgetForSignOut();
    expect(r.api.log, isEmpty);
    expect(r.platform.permissionAsks, 0);
  });

  group('the reply key', () {
    String signPub(Rig r, int i) => r.api.registrations[i].toJson()['sign_pub'] as String;

    test('two fresh starts register the same sign_pub', () async {
      final r = Rig();
      await r.push.enable();
      r.start();
      await r.push.load();
      r.start();
      await r.push.load();
      expect(r.api.registrations, hasLength(3));
      expect(signPub(r, 1), signPub(r, 0));
      expect(signPub(r, 2), signPub(r, 0));
    });

    test('a new token is registered with the same sign_pub', () async {
      final r = Rig();
      await r.push.enable();
      r.platform.refreshes.add(const PushToken(platform: 'ios', token: 'bb22', apnsEnv: 'sandbox'));
      await pumpEventQueue();
      expect(r.api.registrations, hasLength(2));
      expect(signPub(r, 1), signPub(r, 0));
    });

    test('a phone whose key store lost the key makes and keeps a new one', () async {
      final r = Rig();
      await r.push.enable();
      r.keys.keys.clear();
      // Something in the way of the same bytes being made again.
      await r.keys.create('another');
      r.start();
      await r.push.load();
      r.start();
      await r.push.load();
      expect(signPub(r, 1), isNot(signPub(r, 0)));
      expect(signPub(r, 2), signPub(r, 1));
    });

    test('a key that cannot be used now is kept, and the same half sent', () async {
      final r = Rig();
      await r.push.enable();
      r.keys.signFailure = const DeviceKeyException('the phone is locked');
      r.start();
      await r.push.load();
      r.platform.refreshes.add(const PushToken(platform: 'ios', token: 'bb22', apnsEnv: 'sandbox'));
      await pumpEventQueue();
      expect(r.api.registrations, hasLength(3));
      expect(signPub(r, 1), signPub(r, 0));
      expect(signPub(r, 2), signPub(r, 0));
    });

    test('nothing kept and a key that cannot be used registers nothing', () async {
      final r = Rig();
      await r.push.enable();
      final made = r.keys.keys['push-reply'];
      r.store.values.remove('push.reply_pub');
      r.keys.signFailure = const DeviceKeyException('the phone is locked');
      r.start();
      await r.push.load();
      expect(r.api.registrations, hasLength(1));
      expect(r.keys.keys['push-reply'], made);
      expect(r.state.status, PushStatus.failed);
    });

    test('a key with no kept half is replaced once', () async {
      final r = Rig();
      await r.push.enable();
      r.store.values.remove('push.reply_pub');
      await r.keys.create('another');
      r.start();
      await r.push.load();
      r.start();
      await r.push.load();
      expect(signPub(r, 1), isNot(signPub(r, 0)));
      expect(signPub(r, 2), signPub(r, 1));
    });

    test('turning notifications off drops it', () async {
      final r = Rig();
      await r.push.enable();
      await r.push.disable();
      expect(r.store.values['push.reply_pub'], isNull);
      expect(r.keys.keys, isEmpty);
    });
  });

  group('turning notifications on', () {
    test('asks for permission, then registers this phone with its keys and its zone', () async {
      final r = Rig();
      await r.push.enable();
      expect(r.state.status, PushStatus.on);
      expect(r.platform.permissionAsks, 1);
      final reg = r.api.registrations.single;
      final json = reg.toJson();
      expect(json['platform'], 'ios');
      expect(json['token'], 'aa11');
      expect(json['apns_env'], 'sandbox');
      expect(json['name'], "Asaf's iPhone");
      expect(base64.decode(json['push_pub'] as String), hasLength(65));
      expect(base64.decode(json['sign_pub'] as String), hasLength(65));
      expect(json['device_id'], matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
      expect(r.state.timeZone, 'America/Los_Angeles');
      expect(r.store.values['push.enabled'], '1');
      expect(r.keys.keys.keys, ['push-reply']);
    });

    test('keeps the same id for the same install', () async {
      final r = Rig();
      await r.push.enable();
      await r.push.disable();
      await r.push.enable();
      expect(r.api.registrations, hasLength(2));
      expect(r.api.registrations[0].deviceId, r.api.registrations[1].deviceId);
      // A new key pair each time notifications are turned on.
      expect(r.api.registrations[0].pushPublic, isNot(r.api.registrations[1].pushPublic));
    });

    test('a refusal at the system prompt registers nothing', () async {
      final r = Rig();
      r.platform.permission = PushPermission.denied;
      await r.push.enable();
      expect(r.state.status, PushStatus.denied);
      expect(r.api.log, isEmpty);
      expect(r.store.values['push.enabled'], isNull);
    });

    test('a build with no push configuration says so and registers nothing', () async {
      final r = Rig();
      r.platform.current = null;
      await r.push.enable();
      expect(r.state.status, PushStatus.notConfigured);
      expect(r.api.log, isEmpty);
      r.platform.permission = PushPermission.unavailable;
      await r.push.enable();
      expect(r.state.status, PushStatus.notConfigured);
    });

    test('an Android token is registered without an Apple environment', () async {
      final r = Rig();
      r.platform.current = const PushToken(platform: 'android', token: 'fcm-token', apnsEnv: null);
      await r.push.enable();
      final json = r.api.registrations.single.toJson();
      expect(json['platform'], 'android');
      expect(json.containsKey('apns_env'), isFalse);
    });

    test('a service failure is shown and leaves the phone off', () async {
      final r = Rig();
      r.api.failRegisterWith = offline();
      await r.push.enable();
      expect(r.state.status, PushStatus.failed);
      expect(r.state.error, 'No connection');
      expect(r.store.values['push.enabled'], isNull);
    });

    test('registers again when the system replaces the token', () async {
      final r = Rig();
      await r.push.enable();
      r.platform.refreshes.add(const PushToken(platform: 'ios', token: 'bb22', apnsEnv: 'sandbox'));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(r.api.registrations.map((g) => g.token), ['aa11', 'bb22']);
    });
  });

  group('at launch', () {
    test('a phone turned on before registers again and reads the controls', () async {
      final r = Rig();
      seedVectorIdentity(r.store);
      r.api.prefs = const PushPrefs(mutedAgents: ['loap']);
      r.api.devices = const [
        PushDeviceInfo(deviceId: vectorDeviceId, name: 'x', platform: 'ios', enabled: false),
      ];
      await r.push.load();
      expect(r.state.status, PushStatus.on);
      expect(r.state.prefs.mutedAgents, ['loap']);
      expect(r.state.deviceEnabled, isFalse);
      expect(r.api.registrations.single.deviceId, vectorDeviceId);
    });

    test('opening Settings again does not register again or show a spinner', () async {
      final r = Rig();
      seedVectorIdentity(r.store);
      await r.push.load();
      expect(r.state.status, PushStatus.on);
      final statuses = <PushStatus>[];
      r.container.listen(pushControllerProvider, (_, s) => statuses.add(s.status));
      r.api.log.clear();
      await r.push.load();
      await r.push.load();
      expect(statuses.where((s) => s != PushStatus.on), isEmpty);
      expect(r.api.log, isNot(contains('register')));
      expect(r.api.registrations, hasLength(1));
      // It still reads the controls, so another phone's change shows up.
      expect(r.api.log, contains('get-prefs'));
      expect(r.state.status, PushStatus.on);
    });

    test('notifications blocked in system settings are said, not shown as on', () async {
      final r = Rig();
      seedVectorIdentity(r.store);
      r.platform.permission = PushPermission.denied;
      await r.push.load();
      expect(r.state.status, PushStatus.denied);
      expect(r.api.registrations, isEmpty);
      // Allowed again there, and Settings opened again.
      r.platform.permission = PushPermission.granted;
      await r.push.load();
      expect(r.state.status, PushStatus.on);
      // And blocked while the phone was on.
      r.platform.permission = PushPermission.denied;
      await r.push.load();
      expect(r.state.status, PushStatus.denied);
      expect(r.platform.permissionAsks, 0);
    });

    test('a phone never asked, though turned on before, offers the switch', () async {
      // A reinstall keeps what the keychain holds and not the permission.
      final r = Rig();
      seedVectorIdentity(r.store);
      r.platform.permission = PushPermission.notAsked;
      r.platform.current = null;
      await r.push.load();
      expect(r.state.status, PushStatus.off);
      expect(r.platform.permissionAsks, 0);
    });

    test('a load that is already running is not started twice', () async {
      final r = Rig();
      seedVectorIdentity(r.store);
      final first = r.push.load();
      await Future<void>.delayed(Duration.zero);
      await r.push.load();
      await first;
      expect(r.api.registrations, hasLength(1));
    });

    test('a phone that failed or was unconfigured tries again on load', () async {
      final r = Rig();
      seedVectorIdentity(r.store);
      r.platform.current = null;
      await r.push.load();
      expect(r.state.status, PushStatus.notConfigured);
      r.platform.current = const PushToken(platform: 'ios', token: 'aa11', apnsEnv: 'sandbox');
      await r.push.load();
      expect(r.state.status, PushStatus.on);
      expect(r.api.registrations, hasLength(1));
    });

    test('a phone never turned on stays off and asks nothing', () async {
      final r = Rig();
      await r.push.load();
      expect(r.state.status, PushStatus.off);
      expect(r.api.log, isEmpty);
    });
  });

  group('turning notifications off', () {
    test('the service forgets the phone before the key is deleted', () async {
      final r = Rig();
      await r.push.enable();
      final id = r.api.registrations.single.deviceId;
      expect(r.store.values['push.key'], isNotNull);
      r.api.holdDelete = null;
      await r.push.disable();
      expect(r.api.log.last, 'delete-device $id');
      expect(r.store.values['push.key'], isNull);
      expect(r.store.values['push.enabled'], isNull);
      expect(r.keys.deleted, ['push-reply']);
      expect(r.state.status, PushStatus.off);
    });

    test('when the service cannot be reached the phone stays on with its key', () async {
      final r = Rig();
      await r.push.enable();
      r.api.failWith = offline();
      await r.push.disable();
      expect(r.state.status, PushStatus.failed);
      expect(r.store.values['push.key'], isNotNull);
      expect(r.store.values['push.enabled'], '1');
    });

    test('sign-out asks the service first, then drops the key even when it cannot be reached', () async {
      final r = Rig();
      await r.push.enable();
      r.api.failWith = offline();
      await r.push.forgetForSignOut();
      expect(r.api.log.last, startsWith('delete-device '));
      expect(r.store.values['push.key'], isNull);
      expect(r.state.status, PushStatus.off);
    });

    test('a removal that sign-out could not make is made after the next sign-in', () async {
      final r = Rig();
      await r.push.enable();
      r.api.failWith = offline();
      await r.push.forgetForSignOut();
      expect(r.store.values['push.take_over'], '1');

      r.api.failWith = null;
      r.api.log.clear();
      r.start();
      await r.push.load();
      expect(r.api.log, ['register', startsWith('delete-device ')]);
      expect(r.store.values['push.take_over'], isNull);
      expect(r.store.values['push.key'], isNull);
      expect(r.state.status, PushStatus.off);
    });

    testWidgets('a removal that sign-out stopped waiting for is made again', (tester) async {
      final r = Rig();
      await r.push.enable();
      r.api.holdDelete = Completer<void>();
      var done = false;
      unawaited(r.push.forgetForSignOut().then((_) => done = true));
      await tester.pump(const Duration(seconds: 6));
      expect(done, isTrue);
      expect(r.store.values['push.take_over'], '1');
    });

    test('a sign-out the service heard leaves nothing to do', () async {
      final r = Rig();
      await r.push.enable();
      await r.push.forgetForSignOut();
      expect(r.store.values['push.take_over'], isNull);
      r.api.log.clear();
      r.start();
      await r.push.load();
      expect(r.api.log, isEmpty);
    });

    test('sign-out of a phone that never had notifications asks nothing', () async {
      final r = Rig();
      await r.push.forgetForSignOut();
      expect(r.api.log, isEmpty);
    });

    test('after the account was deleted the key goes and nothing is asked', () async {
      final r = Rig();
      await r.push.enable();
      r.api.log.clear();
      await r.push.forgetAfterAccountDeletion();
      expect(r.api.log, isEmpty);
      expect(r.store.values['push.key'], isNull);
    });
  });

  group('signing out while something is still on its way', () {
    /// Turned on, then started again with the answer to [hold] outstanding.
    Future<(Rig, Completer<void>, Future<void>)> loading({
      required bool register,
    }) async {
      final r = Rig();
      await r.push.enable();
      final held = Completer<void>();
      if (register) {
        r.api.holdRegister = held;
      } else {
        r.api.holdGetPrefs = held;
      }
      r.start();
      final load = r.push.load();
      await pumpEventQueue();
      return (r, held, load);
    }

    test('settings read late do not turn the switch on again', () async {
      final (r, held, load) = await loading(register: false);
      r.api.prefs = const PushPrefs(mutedAgents: ['theirs']);
      await r.push.forgetForSignOut();
      held.complete();
      await load;
      expect(r.state.status, PushStatus.off);
      expect(r.state.prefs.mutedAgents, isEmpty);
    });

    test('a registration that lands late is removed after the next sign-in', () async {
      final (r, held, load) = await loading(register: true);
      await r.push.forgetForSignOut();
      held.complete();
      await load;
      expect(r.state.status, PushStatus.off);
      expect(r.store.values['push.take_over'], '1');
      expect(r.store.values['push.enabled'], isNull);
      expect(r.store.values['push.key'], isNull);
    });

    test('turning on does not finish after a sign-out', () async {
      final r = Rig();
      final held = r.api.holdRegister = Completer<void>();
      final enable = r.push.enable();
      await pumpEventQueue();
      await r.push.forgetForSignOut();
      held.complete();
      await enable;
      expect(r.state.status, PushStatus.off);
      expect(r.store.values['push.enabled'], isNull);
      expect(r.store.values['push.take_over'], '1');
      expect(r.store.values['push.key'], isNull);
    });
  });

  group('what one person had is not used for the next', () {
    for (final supported in [true, false]) {
      final where = supported ? 'with notifications off' : 'on a device without pushes';
      test('settings read before a sign-out are not written after it, $where', () async {
        final r = Rig(supported: supported);
        r.api.prefs = const PushPrefs(mutedAgents: ['theirs']);
        await r.push.muteAgent('also-theirs');
        await r.push.forgetForSignOut();
        expect(r.state.prefs.mutedAgents, isEmpty);

        // The next person's settings can't be read yet.
        r.api.failGetPrefsWith = offline();
        r.api.puts.clear();
        await r.push.muteAgent('mine');
        expect(r.api.puts, isEmpty);
      });
    }

    test('a sign-out while turning on is being saved leaves the phone off', () async {
      final r = Rig();
      r.store.holdKey = 'push.enabled';
      final held = r.store.holdWrite = Completer<void>();
      final enable = r.push.enable();
      await pumpEventQueue();
      await r.push.forgetForSignOut();
      held.complete();
      await enable;
      expect(r.state.status, PushStatus.off);
      expect(r.store.values['push.enabled'], isNull);
      expect(r.store.values['push.key'], isNull);
      expect(r.store.values['push.take_over'], '1');
    });

    test('a new token that was on its way at sign-out registers nothing', () async {
      final r = Rig();
      await r.push.enable();
      final held = r.platform.holdFacts = Completer<void>();
      r.platform.refreshes.add(const PushToken(platform: 'ios', token: 'bb22', apnsEnv: 'sandbox'));
      await pumpEventQueue();
      await r.push.forgetForSignOut();
      r.api.log.clear();
      held.complete();
      await pumpEventQueue();
      expect(r.api.log, isEmpty);
    });

    test('a switch that fails after a sign-out shows nothing to the next person', () async {
      final r = Rig();
      await r.push.enable();
      final held = r.api.holdDeviceEnabled = Completer<void>();
      final change = r.push.setDeviceEnabled(false);
      await pumpEventQueue();
      await r.push.forgetForSignOut();
      held.completeError(offline());
      await change;
      expect(r.state.error, isNull);
      expect(r.state.status, PushStatus.off);
    });

    test('opening the settings during a sign-out registers nothing', () async {
      final r = Rig();
      await r.push.enable();
      r.api.log.clear();
      final held = r.api.holdDelete = Completer<void>();
      final signOut = r.push.forgetForSignOut();
      await pumpEventQueue();
      await r.push.load();
      held.complete();
      await signOut;
      expect(r.api.log, isNot(contains('register')));
      expect(r.state.status, PushStatus.off);
    });
  });

  group('another account on a phone left turned on', () {
    Future<Rig> turnedOn() async {
      final r = Rig();
      await r.push.enable();
      r.api.log.clear();
      return r;
    }

    final takeOver = ['register', startsWith('delete-device ')];

    Future<void> expectDoneAtNextStart(Rig r) async {
      r.api.log.clear();
      r.start();
      await r.push.load();
      expect(r.api.log, takeOver);
      expect(r.store.values['push.take_over'], isNull);
      expect(r.store.values['push.key'], isNull);
      expect(r.state.status, PushStatus.off);

      r.api.log.clear();
      r.start();
      await r.push.load();
      expect(r.api.log, isEmpty);
    }

    test('a removal that fails is tried again at the next start', () async {
      final r = await turnedOn();
      r.api.failWith = offline();
      await r.push.forgetForAnotherAccount();
      expect(r.api.log, takeOver);
      expect(r.store.values['push.key'], isNull);

      r.api.failWith = null;
      await expectDoneAtNextStart(r);
    });

    test('a registration that fails is tried again at the next start', () async {
      final r = await turnedOn();
      r.api.failRegisterWith = offline();
      await r.push.forgetForAnotherAccount();
      expect(r.api.log, ['register']);
      expect(r.store.values['push.key'], isNull);

      r.api.failRegisterWith = null;
      await expectDoneAtNextStart(r);
    });

    test('with no push token yet it is done when there is one', () async {
      final r = await turnedOn();
      final token = r.platform.current;
      r.platform.current = null;
      await r.push.forgetForAnotherAccount();
      expect(r.api.log, isEmpty);

      r.platform.current = token;
      await expectDoneAtNextStart(r);
    });

    test('turning notifications on ends it, and no later start removes the phone', () async {
      final r = await turnedOn();
      r.api.failWith = offline();
      await r.push.forgetForAnotherAccount();
      await r.push.enable();
      expect(r.state.status, PushStatus.on);
      expect(r.store.values['push.take_over'], isNull);

      r.api.failWith = null;
      r.api.log.clear();
      r.start();
      await r.push.load();
      expect(r.api.log, contains('register'));
      expect(r.api.log.where((l) => l.startsWith('delete-device')), isEmpty);
    });

    testWidgets('signing in does not wait long for the service', (tester) async {
      final r = await turnedOn();
      r.api.holdDelete = Completer<void>();
      var done = false;
      unawaited(r.push.forgetForAnotherAccount().then((_) => done = true));
      await tester.pump(const Duration(seconds: 4));
      expect(done, isFalse);
      await tester.pump(const Duration(seconds: 2));
      expect(done, isTrue);
      expect(r.store.values['push.take_over'], '1');

      // The call that was still out finishes the job when the answer comes.
      r.api.holdDelete!.complete();
      await tester.pump();
      expect(r.store.values['push.take_over'], isNull);
      expect(r.store.values['push.key'], isNull);
    });
  });

  group('the controls', () {
    test('a change is shown at once and kept when the service takes it', () async {
      final r = Rig();
      await r.push.enable();
      await r.push.setPrefs(r.state.prefs.copyWith(
        quiet: const QuietHours(start: '22:00', end: '07:00', tz: 'America/Los_Angeles'),
        urgentBreaksQuiet: true,
      ));
      expect(r.state.prefs.quiet?.start, '22:00');
      expect(r.api.prefs.urgentBreaksQuiet, isTrue);
    });

    test('a change the service refuses is put back and the reason shown', () async {
      final r = Rig();
      await r.push.enable();
      r.api.failWith = offline();
      await r.push.setPrefs(r.state.prefs.copyWith(enabled: false));
      expect(r.state.prefs.enabled, isTrue);
      expect(r.state.error, 'No connection');
    });

    test('this phone can be switched off and back, and rolls back on failure', () async {
      final r = Rig();
      await r.push.enable();
      await r.push.setDeviceEnabled(false);
      expect(r.state.deviceEnabled, isFalse);
      r.api.failWith = offline();
      await r.push.setDeviceEnabled(true);
      expect(r.state.deviceEnabled, isFalse);
    });

    test('nothing is written until the preferences were read; a successful retry unlocks writes', () async {
      final r = Rig();
      r.api.prefs = const PushPrefs(
        urgentBreaksQuiet: true,
        quiet: QuietHours(start: '23:00', end: '06:00', tz: 'Europe/Paris'),
        mutedAgents: ['zed'],
      );
      r.api.failGetPrefsWith = offline();
      await r.push.enable();
      // The phone is on, but what it shows is not the account's settings.
      expect(r.state.status, PushStatus.on);
      await r.push.setPrefs(r.state.prefs.copyWith(enabled: false));
      await r.push.muteAgent('alpha');
      await r.push.unmuteAgent('zed');
      expect(r.api.puts, isEmpty);
      expect(r.state.error, contains('Could not read your notification settings'));
      // Online again: a mute reads the real settings first and then goes through
      // on top of them; a settings change built from the stale screen only
      // reads (and the screen then shows the real settings).
      r.api.failGetPrefsWith = null;
      await r.push.setPrefs(r.state.prefs.copyWith(enabled: false));
      expect(r.api.puts, isEmpty);
      expect(r.state.prefs.mutedAgents, ['zed']);
      expect(r.state.prefs.quiet?.tz, 'Europe/Paris');
      await r.push.muteAgent('alpha');
      expect(r.api.puts.single['muted_agents'], ['alpha', 'zed']);
      expect(r.api.puts.single['urgent_breaks_quiet'], isTrue);
      expect((r.api.puts.single['quiet'] as Map)['start'], '23:00');
    });

    test('a change writes back the fields the app does not edit, untouched', () async {
      final r = Rig();
      r.api.prefs = PushPrefs.fromJson(const {
        'enabled': true,
        'other_flag': true,
        'other_number': 45,
        'a_later_field': {
          'x': [1, 2],
        },
      });
      await r.push.enable();
      await r.push.setPrefs(r.state.prefs.copyWith(enabled: false));
      final sent = r.api.puts.single;
      expect(sent['enabled'], isFalse);
      expect(sent['other_flag'], isTrue);
      expect(sent['other_number'], 45);
      expect(sent['a_later_field'], {
        'x': [1, 2],
      });
    });

    test('muting an agent adds it once, in order, and unmuting takes it out', () async {
      final r = Rig();
      await r.push.enable();
      await r.push.muteAgent('Zed');
      await r.push.muteAgent('alpha');
      await r.push.muteAgent('ZED');
      expect(r.state.prefs.mutedAgents, ['alpha', 'zed']);
      await r.push.unmuteAgent('zed');
      expect(r.state.prefs.mutedAgents, ['alpha']);
    });
  });

  group('the history', () {
    Rig seeded() {
      final r = Rig();
      seedVectorIdentity(r.store);
      r.api.inbox = [
        inboxItem('a', 5000),
        inboxItem('b', 4000, state: PushItemState.held, reason: 'muted'),
        inboxItem('c', 3000, vector: false),
      ];
      return r;
    }

    group('is emptied', () {
      Future<Rig> loaded() async {
        final r = Rig();
        seedVectorIdentity(r.store);
        r.api.inbox = [inboxItem('a', 5000), inboxItem('b', 4000)];
        await r.history.refresh();
        expect(r.historyState.entries, hasLength(2));
        return r;
      }

      test('when notifications are stopped on this phone', () async {
        final r = await loaded();
        await r.push.disable();
        expect(r.historyState.entries, isEmpty);
        expect(r.historyState.hasMore, isFalse);
      });

      test('at sign-out', () async {
        final r = await loaded();
        await r.push.forgetForSignOut();
        expect(r.historyState.entries, isEmpty);
      });

      test('at sign-out of a phone whose notifications were never turned on', () async {
        final r = await loaded();
        r.store.values.remove('push.enabled');
        await r.push.forgetForSignOut();
        expect(r.historyState.entries, isEmpty);
      });

      test('after the account was deleted', () async {
        final r = await loaded();
        await r.push.forgetAfterAccountDeletion();
        expect(r.historyState.entries, isEmpty);
      });

      test('and a page still being read when it happens does not fill it again', () async {
        final r = Rig();
        seedVectorIdentity(r.store);
        r.api.inbox = [inboxItem('a', 5000), inboxItem('b', 4000)];
        final reading = r.history.refresh();
        await Future<void>.delayed(Duration.zero);
        await r.push.forgetForSignOut();
        await reading;
        expect(r.historyState.entries, isEmpty);
        expect(r.historyState.loading, isFalse);
      });
    });

    test('what is shown stays while the newest page is read again', () async {
      final r = seeded();
      await r.history.refresh();
      final shown = r.historyState.entries.map((e) => e.item.id).toList();
      r.api.holdInbox = Completer<void>();
      final reading = r.history.refresh();
      expect(r.historyState.entries.map((e) => e.item.id), shown);
      expect(r.historyState.loading, isTrue);
      r.api.holdInbox!.complete();
      await reading;
      expect(r.historyState.loading, isFalse);
    });

    test('a note deleted while a page is being read stays gone', () async {
      final r = seeded();
      await r.history.refresh();
      r.api.holdInbox = Completer<void>();
      final reading = r.history.refresh();
      await Future<void>.delayed(Duration.zero);
      await r.history.delete('a');
      r.api.holdInbox!.complete();
      await reading;
      expect(r.historyState.entries.map((e) => e.item.id), ['b']);
      expect(r.historyState.loading, isFalse);
    });

    test('clearing while a page is being read leaves the history empty', () async {
      final r = seeded();
      await r.history.refresh();
      r.api.holdInbox = Completer<void>();
      final reading = r.history.refresh();
      await Future<void>.delayed(Duration.zero);
      await r.history.clear();
      r.api.holdInbox!.complete();
      await reading;
      expect(r.historyState.entries, isEmpty);
      expect(r.historyState.loading, isFalse);
    });

    test('opens notes on this phone, newest first, a page at a time', () async {
      final r = seeded();
      await r.history.refresh();
      expect(r.historyState.entries.map((e) => e.item.id), ['a', 'b']);
      expect(r.historyState.entries.first.note?.title, 'PR #9 is ready');
      expect(r.historyState.entries.first.note?.body, 'Merge when you are.');
      expect(r.historyState.hasMore, isTrue);
      await r.history.more();
      expect(r.historyState.entries.map((e) => e.item.id), ['a', 'b', 'c']);
      expect(r.historyState.hasMore, isFalse);
    });

    test('a note that does not open is kept, shown as unreadable', () async {
      final r = seeded();
      await r.history.refresh();
      await r.history.more();
      expect(r.historyState.entries.last.note, isNull);
    });

    test('with no key on this phone nothing opens', () async {
      final r = seeded();
      r.store.values.remove('push.key');
      await r.history.refresh();
      expect(r.historyState.entries.every((e) => e.note == null), isTrue);
    });

    test('deleting one note and clearing all go to the service', () async {
      final r = seeded();
      await r.history.refresh();
      await r.history.delete('a');
      expect(r.api.log, contains('delete-item a'));
      expect(r.historyState.entries.map((e) => e.item.id), ['b']);
      await r.history.clear();
      expect(r.api.log.last, 'clear');
      expect(r.historyState.entries, isEmpty);
    });

    test('a failure is shown and the list is kept', () async {
      final r = seeded();
      await r.history.refresh();
      r.api.failWith = offline();
      await r.history.delete('a');
      expect(r.historyState.error, 'No connection');
      expect(r.historyState.entries, hasLength(2));
    });
  });
}
