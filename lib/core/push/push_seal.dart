import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// A sealed note as it arrives: `{v, epk, nonce, ct}`, each field base64url.
class SealedBlob {
  const SealedBlob({
    required this.epk,
    required this.nonce,
    required this.ct,
  });

  factory SealedBlob.fromJson(Map<String, dynamic> json) {
    if (json['v'] != 1) throw const PushSealException('unknown seal version');
    final epk = json['epk'];
    final nonce = json['nonce'];
    final ct = json['ct'];
    if (epk is! String || nonce is! String || ct is! String) {
      throw const PushSealException('a sealed note is missing a field');
    }
    return SealedBlob(epk: epk, nonce: nonce, ct: ct);
  }

  final String epk;
  final String nonce;
  final String ct;
}

/// The note could not be opened: wrong key, wrong phone, or changed in transit.
class PushSealException implements Exception {
  const PushSealException(this.message);
  final String message;

  @override
  String toString() => 'PushSealException($message)';
}

/// The key pair a phone makes for notes: [privateD] is the 32-byte private
/// scalar, [publicPoint] the 65-byte uncompressed point (`04 ‖ X ‖ Y`).
class PushKeyPair {
  const PushKeyPair(this.privateD, this.publicPoint);
  final Uint8List privateD;
  final Uint8List publicPoint;
}

/// Makes and opens notes sealed to this phone's key.
///
/// The format is ECIES on P-256: the sender's ephemeral key and this phone's
/// key give a shared secret; HKDF-SHA256 (no salt, info `amx-push-v1` followed
/// by the ephemeral public key and this phone's public key) turns it into an
/// AES-256-GCM key; the associated data is `amx-push-v1|<device id>|<kind>`,
/// so a note opens only for the phone and kind it was made for. The plaintext
/// is padded to a multiple of 256 bytes after a 2-byte length.
class PushSeal {
  const PushSeal._();

  static const info = 'amx-push-v1';
  static const padTo = 256;

  static final ECDomainParameters _curve = ECCurve_secp256r1();

  /// A new P-256 key pair from the system's secure random source.
  static PushKeyPair newKeyPair([Random? random]) {
    final rng = random ?? Random.secure();
    BigInt d;
    do {
      d = _bigFromBytes(Uint8List.fromList(List.generate(32, (_) => rng.nextInt(256))));
    } while (d == BigInt.zero || d >= _curve.n);
    return keyPairFromScalar(_bytes32(d));
  }

  /// The key pair of a known private scalar.
  static PushKeyPair keyPairFromScalar(Uint8List privateD) {
    final q = _curve.G * _bigFromBytes(privateD);
    return PushKeyPair(privateD, q!.getEncoded(false));
  }

  /// Opens [sealed] with this phone's [privateD] and [publicPoint].
  static Uint8List open({
    required Uint8List privateD,
    required Uint8List publicPoint,
    required SealedBlob sealed,
    required String deviceId,
    required String kind,
  }) {
    try {
      if (privateD.length != 32 || publicPoint.length != 65 || publicPoint[0] != 0x04) {
        throw const PushSealException('the phone key is the wrong shape');
      }
      final epk = _unb64(sealed.epk);
      final nonce = _unb64(sealed.nonce);
      final raw = _unb64(sealed.ct);
      if (epk.length != 65 || epk[0] != 0x04) {
        throw const PushSealException('the sender key is the wrong shape');
      }
      if (nonce.length != 12 || raw.length < 16 + padTo) {
        throw const PushSealException('the note is the wrong size');
      }
      final agreement = ECDHBasicAgreement()
        ..init(ECPrivateKey(_bigFromBytes(privateD), _curve));
      final shared = _bytes32(
        agreement.calculateAgreement(ECPublicKey(_curve.curve.decodePoint(epk), _curve)),
      );
      final key = _hkdf(shared, Uint8List.fromList([...utf8.encode(info), ...epk, ...publicPoint]));
      final gcm = GCMBlockCipher(AESEngine())
        ..init(
          false,
          AEADParameters(KeyParameter(key), 128, nonce, Uint8List.fromList(utf8.encode('$info|$deviceId|$kind'))),
        );
      return _unpad(gcm.process(raw));
    } on PushSealException {
      rethrow;
    } catch (_) {
      // Any failure to open looks the same: not for this phone, or changed.
      throw const PushSealException('the note could not be opened');
    }
  }

  /// HKDF-SHA256 with no salt, one 32-byte block.
  static Uint8List _hkdf(Uint8List ikm, Uint8List info) {
    Uint8List mac(Uint8List key, Uint8List data) {
      final h = HMac(SHA256Digest(), 64)..init(KeyParameter(key));
      return h.process(data);
    }

    final prk = mac(Uint8List(32), ikm);
    return mac(prk, Uint8List.fromList([...info, 1]));
  }

  static Uint8List _unb64(String s) {
    final padded = s.padRight((s.length + 3) ~/ 4 * 4, '=');
    return Uint8List.fromList(base64Url.decode(padded));
  }

  static BigInt _bigFromBytes(Uint8List b) {
    var v = BigInt.zero;
    for (final x in b) {
      v = (v << 8) | BigInt.from(x);
    }
    return v;
  }

  static Uint8List _bytes32(BigInt v) {
    final out = Uint8List(32);
    var x = v;
    for (var i = 31; i >= 0; i--) {
      out[i] = (x & BigInt.from(0xff)).toInt();
      x >>= 8;
    }
    return out;
  }

  static Uint8List _unpad(Uint8List padded) {
    if (padded.length < 2 || padded.length % padTo != 0) {
      throw const PushSealException('bad padding');
    }
    final n = (padded[0] << 8) | padded[1];
    if (2 + n > padded.length) throw const PushSealException('bad padding');
    return Uint8List.sublistView(padded, 2, 2 + n);
  }
}
