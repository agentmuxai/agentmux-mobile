import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../logging/app_logger.dart';
import 'device_key_store.dart';
import 'paired_host.dart';
import 'paired_hosts_repository.dart';
import 'platform_device_key_store.dart';
import 'scanned_code.dart';
import 'viewer_client.dart';

typedef ViewerClientFactory = ViewerClient Function({
  required String host,
  required int port,
  required String fingerprint,
  String? token,
});

/// How the app reaches a viewer listener; overridden in tests with a fake
/// transport.
final viewerClientFactoryProvider = Provider<ViewerClientFactory>(
  (_) => ({required host, required port, required fingerprint, token}) =>
      ViewerClient(host: host, port: port, fingerprint: fingerprint, token: token),
);

final pairingServiceProvider = Provider<PairingService>(
  (ref) => PairingService(
    clientFor: ref.watch(viewerClientFactoryProvider),
    keys: ref.watch(deviceKeyStoreProvider),
    store: (host) => ref.read(pairedHostsProvider.notifier).add(host),
    paired: () async {
      await ref.read(pairedHostsProvider.notifier).ready;
      return ref.read(pairedHostsProvider);
    },
    model: platformDeviceModel,
  ),
);

/// The most characters the computer takes in a device's name.
const _maxDeviceName = 64;

/// The name the computer lists this device under ("Paired devices"): with the
/// phone's [model] when the system tells it, so two phones aren't listed alike.
String defaultDeviceName([String? model]) {
  final platform = Platform.isIOS ? 'iOS' : (Platform.isAndroid ? 'Android' : null);
  final known = model?.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), '').trim() ?? '';
  final what = known.isEmpty ? platform : known;
  if (what == null) return 'AgentMux';
  final name = 'AgentMux ($what)';
  if (name.runes.length <= _maxDeviceName) return name;
  return '${String.fromCharCodes(name.runes.take(_maxDeviceName - 1))})';
}

/// The token from this device's latest earlier pairing with the computer and
/// channel [code] names, if it has one. The match includes the certificate the
/// connection is pinned to, so only the computer that issued it is sent it.
String? _earlierToken(List<PairedHost> paired, PairCode code) {
  PairedHost? latest;
  for (final h in paired) {
    if (h.fingerprint != code.fingerprint || h.channel != code.channel) continue;
    if (latest == null || h.pairedAt.isAfter(latest.pairedAt)) latest = h;
  }
  return latest?.token;
}

Future<List<PairedHost>> _nonePaired() async => const [];

Future<String?> _noModel() async => null;

/// Pairs this device with the computer a scanned [PairCode] names
/// (`SPEC_AGENT_STATUS_AND_LIVE_PANE_FEED_2026_10_07.md` 13.2, 13.4): posts
/// the one-time code over TLS pinned to the code's fingerprint, then stores
/// the viewer token it gets back. It makes this device's key for the pairing
/// first and sends its public half, which is what lets the computer check a
/// message sent from this phone (`SPEC_SEND_FROM_THE_PHONE_2026_10_13.md`
/// 5.2.1). A device with no key store, or a computer too old to take the
/// key, still pairs, for watching. Pairing again hands the computer the token
/// from the last time, so it removes that entry rather than listing both.
class PairingService {
  PairingService({
    required this.clientFor,
    required this.store,
    this.keys = const NoDeviceKeyStore(),
    this.paired = _nonePaired,
    this.model = _noModel,
    Random? random,
  }) : _random = random ?? Random.secure();

  final ViewerClientFactory clientFor;
  final DeviceKeyStore keys;
  final Future<void> Function(PairedHost) store;

  /// The computers already paired with, and the phone's model.
  final Future<List<PairedHost>> Function() paired;
  final Future<String?> Function() model;
  final Random _random;

  /// Throws [PairingException] when the computer refuses or cannot be
  /// reached; nothing is stored then. [PairingFailure.notSaved] is the
  /// exception: the pairing is made and comes with it.
  Future<PairedHost> pair(PairCode code, {String? deviceName}) async {
    final id = _newId();
    final alias = deviceKeyAlias(id);
    String? deviceKey;
    try {
      deviceKey = base64.encode(await keys.create(alias));
    } on Object catch (e) {
      // Pairs for watching only: no key, no sending.
      AppLogger.log('No device key: ${e.runtimeType}', name: 'Pairing');
    }
    final name = deviceName ?? defaultDeviceName(await model());
    final replaces = _earlierToken(await paired(), code);
    PairResult result;
    try {
      try {
        result = await _post(code, name, deviceKey, replaces);
      } on PairingException catch (e) {
        if (e.failure != PairingFailure.deviceKeyRefused) rethrow;
        // An older computer takes only a 32-byte key and says so before it
        // uses the code: the same request without one pairs for watching.
        deviceKey = null;
        await _forget(alias);
        result = await _post(code, name, null, replaces);
      }
    } on Object {
      await _forget(alias);
      rethrow;
    }
    final host = PairedHost(
      id: id,
      token: result.token,
      fingerprint: code.fingerprint,
      host: code.host,
      port: code.port,
      hostname: result.hostname ?? code.hostname ?? code.host,
      channel: result.channel ?? code.channel,
      installId: result.installId,
      deviceId: result.deviceId,
      pairedAt: clock.now(),
    );
    try {
      await store(host);
    } on PairingsUnreadable {
      await _forget(alias);
      throw const PairingException(PairingFailure.savedUnreadable);
    } on PairingNotSaved {
      throw PairingException(PairingFailure.notSaved, paired: host);
    }
    // States and names only, never the token or the code.
    AppLogger.log('Paired with ${host.hostname}', name: 'Pairing');
    return host;
  }

  Future<PairResult> _post(PairCode code, String deviceName, String? deviceKey, String? replaces) async {
    final client = clientFor(
      host: code.host,
      port: code.port,
      fingerprint: code.fingerprint,
    );
    try {
      return await client.pair(
        code: code.code,
        deviceName: deviceName,
        deviceKey: deviceKey,
        replacesToken: replaces,
      );
    } finally {
      client.close();
    }
  }

  /// Best effort: a key that stays does no harm, it is never used.
  Future<void> _forget(String alias) async {
    try {
      await keys.delete(alias);
    } on Object catch (e) {
      AppLogger.log('Could not remove a device key: ${e.runtimeType}', name: 'Pairing');
    }
  }

  String _newId() => [
        for (var i = 0; i < 8; i++)
          _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ].join();
}
