import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../viewer/secure_store.dart';
import 'push_seal.dart';

/// This install's identity for notifications: a random id and a P-256 key pair
/// that notes are sealed to. Kept in secure storage (the keychain on iOS, the
/// Keystore-backed store on Android). A later step moves the private half to a
/// keychain group the notification extension can read; the id and the format
/// stay as they are.
class PushIdentity {
  const PushIdentity({
    required this.deviceId,
    required this.privateD,
    required this.publicPoint,
  });

  final String deviceId;

  /// The 32-byte private scalar.
  final Uint8List privateD;

  /// The 65-byte uncompressed point, `04 ‖ X ‖ Y`.
  final Uint8List publicPoint;
}

class PushKeyStore {
  PushKeyStore(this._store, {Random? random}) : _random = random ?? Random.secure();

  static const _idKey = 'push.device_id';
  static const _keyKey = 'push.key';
  static const _onKey = 'push.enabled';
  static const _takeOverKey = 'push.take_over';

  final SecureStore _store;
  final Random _random;

  /// The id of this install, made the first time it is asked for and then kept
  /// (also across turning notifications off and on).
  Future<String> deviceId() async {
    final held = await _store.read(_idKey);
    if (held != null && held.isNotEmpty) return held;
    final id = _uuid4(_random);
    await _store.write(_idKey, id);
    return id;
  }

  /// The identity, with its key pair made on first use.
  Future<PushIdentity> identity() async {
    final id = await deviceId();
    final held = await _store.read(_keyKey);
    if (held != null) {
      final parsed = _parse(id, held);
      if (parsed != null) return parsed;
    }
    final pair = PushSeal.newKeyPair(_random);
    await _store.write(
      _keyKey,
      jsonEncode({'d': base64.encode(pair.privateD), 'p': base64.encode(pair.publicPoint)}),
    );
    return PushIdentity(deviceId: id, privateD: pair.privateD, publicPoint: pair.publicPoint);
  }

  /// The identity if one was made; never makes one.
  Future<PushIdentity?> existingIdentity() async {
    final held = await _store.read(_keyKey);
    if (held == null) return null;
    return _parse(await deviceId(), held);
  }

  /// Whether the person turned notifications on for this phone.
  Future<bool> isEnabled() async => await _store.read(_onKey) == '1';

  Future<void> setEnabled(bool on) =>
      on ? _store.write(_onKey, '1') : _store.delete(_onKey);

  /// Whether this phone still has to be taken over from an earlier account.
  Future<bool> isTakeOverPending() async => await _store.read(_takeOverKey) == '1';

  Future<void> setTakeOverPending(bool pending) =>
      pending ? _store.write(_takeOverKey, '1') : _store.delete(_takeOverKey);

  /// Deletes the key pair. The id stays: it names this install, not a key.
  Future<void> deleteKey() => _store.delete(_keyKey);

  PushIdentity? _parse(String id, String held) {
    try {
      final j = jsonDecode(held) as Map<String, dynamic>;
      final d = base64.decode(j['d'] as String);
      final p = base64.decode(j['p'] as String);
      if (d.length != 32 || p.length != 65 || p[0] != 0x04) return null;
      return PushIdentity(
        deviceId: id,
        privateD: Uint8List.fromList(d),
        publicPoint: Uint8List.fromList(p),
      );
    } catch (_) {
      return null;
    }
  }
}

String _uuid4(Random random) {
  final b = List<int>.generate(16, (_) => random.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  String hex(int from, int to) =>
      b.sublist(from, to).map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}
