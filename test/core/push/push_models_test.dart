import 'dart:convert';
import 'dart:typed_data';

import 'package:agentmux_mobile/core/api/muxbus_client.dart';
import 'package:agentmux_mobile/core/push/push_models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../auth/auth_fakes.dart';
import 'push_fakes.dart';

void main() {
  group('preferences', () {
    test('read from the service and written back the same', () {
      final json = {
        'enabled': false,
        'urgent_breaks_quiet': true,
        'quiet': {'start': '22:30', 'end': '06:45', 'tz': 'Europe/Paris'},
        'muted_agents': ['a', 'b'],
        'ping_phone': false,
        'ping_wait_s': 20,
      };
      final p = PushPrefs.fromJson(json);
      expect(p.enabled, isFalse);
      expect(p.urgentBreaksQuiet, isTrue);
      expect(p.quiet, const QuietHours(start: '22:30', end: '06:45', tz: 'Europe/Paris'));
      expect(p.mutedAgents, ['a', 'b']);
      expect(p.toJson(), json);
    });

    test('a bare answer gives the defaults', () {
      final p = PushPrefs.fromJson(const {});
      expect(p, const PushPrefs());
      expect(p.enabled, isTrue);
      expect(p.quiet, isNull);
    });

    test('fields the app does not edit survive a read, a change and a write', () {
      final read = PushPrefs.fromJson({
        'enabled': true,
        'urgent_breaks_quiet': false,
        'quiet': null,
        'muted_agents': <String>[],
        'ping_phone': true,
        'ping_wait_s': 60,
        'future_field': 'kept',
      });
      final changed = read.copyWith(enabled: false, mutedAgents: ['a']);
      final body = changed.toJson();
      expect(body['ping_phone'], isTrue);
      expect(body['ping_wait_s'], 60);
      expect(body['future_field'], 'kept');
      expect(body['enabled'], isFalse);
      expect(body['muted_agents'], ['a']);
      expect(PushPrefs.fromJson(body), changed);
      expect(read == read.copyWith(), isTrue);
      expect(read == PushPrefs.fromJson({...read.toJson(), 'ping_wait_s': 61}), isFalse);
    });

    test('copyWith can clear the quiet hours', () {
      final p = const PushPrefs(quiet: QuietHours(start: '1:00', end: '2:00', tz: 'UTC')).copyWith(clearQuiet: true);
      expect(p.quiet, isNull);
      expect(p.toJson()['quiet'], isNull);
    });
  });

  group('registration', () {
    test('is the body the service reads, with keys as base64 and no Apple field on Android', () {
      final point = Uint8List.fromList([0x04, ...List.filled(64, 9)]);
      final ios = PushRegistration(
        deviceId: 'id1',
        platform: 'ios',
        token: 'ab',
        apnsEnv: 'production',
        pushPublic: point,
        signPublic: point,
        name: 'Phone',
        appVersion: '1.0.0',
      ).toJson();
      expect(ios, {
        'device_id': 'id1',
        'platform': 'ios',
        'token': 'ab',
        'apns_env': 'production',
        'push_pub': base64.encode(point),
        'sign_pub': base64.encode(point),
        'name': 'Phone',
        'app_version': '1.0.0',
      });
      final android = PushRegistration(
        deviceId: 'id1',
        platform: 'android',
        token: 'ab',
        apnsEnv: null,
        pushPublic: point,
        signPublic: point,
        name: 'Phone',
        appVersion: '1.0.0',
      ).toJson();
      expect(android.containsKey('apns_env'), isFalse);
    });
  });

  group('history rows and notes', () {
    test('a row reads its state and the sealed note', () {
      final item = InboxItem.fromJson({
        'id': 'x',
        'at': 1800000000000,
        'agent_id': 'loap',
        'from': 'loap@narko',
        'kind': 'info',
        'priority': 'normal',
        'state': 'held',
        'held_reason': 'quiet_hours',
        'blob': vectorBlob,
      });
      expect(item.state, PushItemState.held);
      expect(heldLabel(item), 'Held back: quiet hours');
      expect(item.from, 'loap@narko');
    });

    test('labels for each way a note can be held or fail', () {
      InboxItem with_(PushItemState s, [String? r]) => inboxItem('x', 1, state: s, reason: r);
      expect(heldLabel(with_(PushItemState.sent)), '');
      expect(heldLabel(with_(PushItemState.failed)), 'Not delivered');
      expect(heldLabel(with_(PushItemState.held, 'muted')), 'Held back: agent muted');
      expect(heldLabel(with_(PushItemState.held, 'off')), 'Held back: notifications off');
      expect(heldLabel(with_(PushItemState.held, 'device_off')), 'Held back: off on this phone');
      expect(heldLabel(with_(PushItemState.held, 'info_priority')), 'History only');
      expect(heldLabel(with_(PushItemState.held, 'other')), 'Held back');
    });

    test('a note keeps only plain title and body, cut to a sane length', () {
      final note = PushNote.fromPlaintext(Uint8List.fromList(utf8.encode(
        jsonEncode({'title': 'T' * 500, 'body': 'b', 'from': 'someone-else@host', 'extra': 1}),
      )));
      expect(note.title.length, 120);
      expect(note.body, 'b');
      expect(() => PushNote.fromPlaintext(Uint8List.fromList(utf8.encode('[1]'))), throwsFormatException);
    });
  });

  group('the relay client', () {
    Future<(MuxbusClient, RouteAdapter)> client(Map<String, FakeAnswer> routes) async {
      final auth = FakeAuthRepository(signedIn: true);
      final adapter = RouteAdapter(routes);
      return (MuxbusClient(auth, httpClientAdapter: adapter), adapter);
    }

    test('registers, switches and removes a phone with the paths and bodies the service expects', () async {
      final (c, adapter) = await client({
        '/push/devices': const FakeAnswer(200, {'device_id': 'id1', 'enabled': true}),
        '/push/devices/id1': const FakeAnswer(204),
      });
      await c.registerDevice(PushRegistration(
        deviceId: 'id1',
        platform: 'android',
        token: 't',
        apnsEnv: null,
        pushPublic: Uint8List(65),
        signPublic: Uint8List(65),
        name: 'n',
        appVersion: '1',
      ));
      await c.setDeviceEnabled('id1', false);
      await c.deleteDevice('id1');
      final r = adapter.requests;
      expect(r.map((e) => '${e.method} ${e.uri.path}'), [
        'POST /push/devices',
        'PATCH /push/devices/id1',
        'DELETE /push/devices/id1',
      ]);
      expect(jsonDecode(r[1].body), {'enabled': false});
    });

    test('reads and writes preferences', () async {
      final (c, adapter) = await client({
        '/push/prefs': FakeAnswer(200, const PushPrefs(mutedAgents: ['a']).toJson()),
      });
      expect((await c.getPrefs()).mutedAgents, ['a']);
      final saved = await c.putPrefs(const PushPrefs(enabled: false));
      expect(saved.mutedAgents, ['a']);
      expect(jsonDecode(adapter.requests.last.body)['enabled'], isFalse);
      expect(adapter.requests.last.method, 'PUT');
    });

    test('reads a history page with its cursor, leaves out a row it cannot read, and clears', () async {
      final (c, adapter) = await client({
        '/push/inbox': const FakeAnswer(200, {
          'items': [
            {
              'id': 'a',
              'at': 1,
              'agent_id': 'loap',
              'from': 'loap@narko',
              'kind': 'info',
              'priority': 'normal',
              'state': 'sent',
              'blob': vectorBlob,
            },
            {'id': 'broken'},
          ],
          'cursor': 'inbox#d#0000000000001#a',
          'removed': 3,
        }),
        '/push/inbox/a': const FakeAnswer(204),
      });
      final page = await c.getInbox('dev1', before: 'cur');
      expect(page.items.map((i) => i.id), ['a']);
      expect(page.cursor, 'inbox#d#0000000000001#a');
      final q = adapter.requests.first.uri.queryParameters;
      expect(q['device_id'], 'dev1');
      expect(q['before'], 'cur');
      expect(await c.clearInbox('dev1'), 3);
      await c.deleteInboxItem('dev1', 'a');
      expect(adapter.requests.last.uri.path, '/push/inbox/a');
      expect(adapter.requests.last.uri.queryParameters['device_id'], 'dev1');
    });

    test('lists phones without anything private', () async {
      final (c, _) = await client({
        '/push/devices': const FakeAnswer(200, {
          'devices': [
            {'device_id': 'd1', 'name': 'Pixel', 'platform': 'android', 'enabled': false},
          ],
        }),
      });
      final d = (await c.listDevices()).single;
      expect(d.name, 'Pixel');
      expect(d.enabled, isFalse);
    });
  });
}
