import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'platform_device_key_store.dart';

/// This device's key for one paired computer, made and kept by the platform's
/// key store (Android Keystore, iOS Secure Enclave or keychain): ECDSA on
/// P-256, never exportable. The computer holds the public half, from
/// pairing, and checks what the phone sends with it
/// (`SPEC_SEND_FROM_THE_PHONE_2026_10_13.md` 5.2.1). One key per pairing,
/// named by [alias]; unpairing deletes it.
abstract class DeviceKeyStore {
  /// Makes the key [alias] (replacing one that exists) and returns its public
  /// half as the 65-byte uncompressed point, `0x04 ‖ X ‖ Y`.
  Future<Uint8List> create(String alias);

  /// SHA-256 with ECDSA over [data], as a DER (ASN.1) signature. Throws
  /// [DeviceKeyNotFound] when there is no key [alias], and
  /// [DeviceKeyException] for any other failure (the phone is locked, say).
  Future<Uint8List> sign(String alias, Uint8List data);

  /// Removes the key [alias]; no error when there is none.
  Future<void> delete(String alias);
}

/// The key store failed or has no such key.
class DeviceKeyException implements Exception {
  const DeviceKeyException(this.message);
  final String message;

  @override
  String toString() => 'DeviceKeyException($message)';
}

/// The key store says it holds no key of that name: not merely that the key
/// cannot be used now.
class DeviceKeyNotFound extends DeviceKeyException {
  const DeviceKeyNotFound() : super('no such key');
}

/// For a platform with no key store here: pairing then goes ahead without a
/// key, for watching only.
class NoDeviceKeyStore implements DeviceKeyStore {
  const NoDeviceKeyStore();

  @override
  Future<Uint8List> create(String alias) =>
      Future.error(const DeviceKeyException('no key store on this device'));

  @override
  Future<Uint8List> sign(String alias, Uint8List data) =>
      Future.error(const DeviceKeyException('no key store on this device'));

  @override
  Future<void> delete(String alias) async {}
}

/// The key store pairing and sending use: the platform's on a phone, none
/// elsewhere (a desktop test run). Overridden in tests.
final deviceKeyStoreProvider = Provider<DeviceKeyStore>(
  (_) => Platform.isAndroid || Platform.isIOS
      ? PlatformDeviceKeyStore()
      : const NoDeviceKeyStore(),
);

/// The key store's name for a pairing's key.
String deviceKeyAlias(String pairId) => 'amxv-$pairId';
