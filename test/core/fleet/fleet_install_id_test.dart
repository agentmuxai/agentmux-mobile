import 'package:agentmux_mobile/core/fleet/fleet_store.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime(2026, 10, 3, 12);

Sighting _sight(String? installId, {String address = '198.51.100.20'}) =>
    Sighting(
      hostname: 'host-a',
      address: address,
      port: 29700,
      authKey: 'k',
      version: '0.60.0',
      channel: 'stable',
      source: EndpointSource.lan,
      installId: installId,
    );

int _records(List<Sighting> sightings) {
  var store = const FleetStore();
  var n = 0;
  for (final s in sightings) {
    (store, _, _) = store.sight(s, _now, newId: () => 'r${n++}');
  }
  return store.records.length;
}

void main() {
  test('one name and channel, two install ids: two computers', () {
    expect(
      _records([_sight('one'), _sight('two', address: '198.51.100.21')]),
      2,
    );
  });

  test('one install id is one record', () {
    expect(_records([_sight('one'), _sight('one')]), 1);
  });

  test('an install id on one side only still matches by name', () {
    expect(_records([_sight('one'), _sight(null)]), 1);
    expect(_records([_sight(null), _sight('one')]), 1);
  });
}
