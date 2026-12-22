import 'package:agentmux_mobile/core/discovery/host_tree.dart';
import 'package:agentmux_mobile/core/discovery/models/lan_instance.dart';
import 'package:agentmux_mobile/core/viewer/paired_match.dart';
import 'package:flutter_test/flutter_test.dart';

import '../viewer/viewer_fakes.dart';

/// Two computers with one hostname, platform and channel name. Their install
/// ids are what tells them apart.

const _firstId = 'firstinstallidfirstinstall';
const _secondId = 'secondinstallidsecondinsta';
const _firstAt = '198.51.100.10';
const _secondAt = '198.51.100.11';

FleetEntry _computer(String id, String address, List<LanAgent> agents) =>
    FleetEntry(
      instance: LanInstance(
        hostname: 'host-a',
        version: '0.60.0',
        address: address,
        port: 29700,
        authKey: 'k',
        channel: 'stable',
        os: 'windows',
        installId: id,
        agents: agents,
      ),
    );

List<HostNode> _trees({bool reversed = false}) {
  final entries = [
    _computer(_firstId, _firstAt, const [
      LanAgent(name: 'One'),
      LanAgent(name: 'OneDev', channel: 'dev'),
    ]),
    _computer(_secondId, _secondAt, const [
      LanAgent(name: 'Two'),
      LanAgent(name: 'TwoDev', channel: 'dev'),
    ]),
  ];
  return buildHostTrees(reversed ? entries.reversed.toList() : entries);
}

Map<String, List<String>> _agentsByAddress(List<HostNode> hosts, String name) => {
  for (final c in hosts.single.channels.where((c) => c.name == name))
    c.via.address: [for (final a in c.agents) a.name],
};

void main() {
  test('each is its own channel, with its own agents', () {
    expect(_agentsByAddress(_trees(), 'stable'), {
      _firstAt: ['One'],
      _secondAt: ['Two'],
    });
  });

  test('what each reports for another channel stays with it', () {
    expect(_agentsByAddress(_trees(), 'dev'), {
      _firstAt: ['OneDev'],
      _secondAt: ['TwoDev'],
    });
  });

  test('the channel keys do not depend on which was found first', () {
    Map<String, String> keys(List<HostNode> hosts) => {
      for (final c in hosts.single.channels) '${c.via.address} ${c.name}': c.key,
    };
    expect(keys(_trees(reversed: true)), keys(_trees()));
  });

  for (final (name, installId) in [
    ('that names its install', _secondId),
    ('that names no install', null),
  ]) {
    test('a pairing $name goes to that computer only', () {
      final pairing = testPairedHost(
        hostname: 'host-a',
        host: _secondAt,
        installId: installId,
      );
      final hosts = applyPairings(_trees(), [pairing]);
      expect(
        [
          for (final c in hosts.single.channels)
            if (c.pairing != null) (c.name, c.via.address),
        ],
        [('stable', _secondAt)],
      );
    });
  }

  test('a session reads through a pairing with no install id only at its address', () {
    final pairing = testPairedHost(hostname: 'host-a', host: _secondAt, installId: null);
    readThrough(String address) => pairedHostFor(
      installId: _firstId,
      hostname: 'host-a',
      channel: 'stable',
      paired: [pairing],
      nameIsShared: true,
      address: address,
    );
    expect(readThrough(_firstAt), isNull);
    expect(readThrough(_secondAt), same(pairing));
  });
}
