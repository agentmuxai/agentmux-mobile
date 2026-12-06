import 'dart:convert';
import 'dart:typed_data';

import 'package:agentmux_mobile/core/push/push_seal.dart';
import 'package:flutter_test/flutter_test.dart';

// A note sealed with fixed test keys (not secrets: the private halves are 1
// and 2), so a change to the format shows up here.
const _privateHex =
    '0000000000000000000000000000000000000000000000000000000000000001';
const _publicB64 =
    'BGsX0fLhLEJH+Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT+NC4v4af5uO5+tKfA+eFivOM1drMV7Oy7ZAaDe/UfU=';
const _deviceId = '11111111-aaaa-bbbb-cccc-222222222222';
const _plain =
    '{"v":1,"kind":"info","from":"loap@narko","title":"PR #9 is ready","body":"Merge when you are.","sent_at":1800000000000}';
const _epk =
    'BHzyexiNA09-ilI4AwS1GsPAiWnid_IbNaYLSPxHZpl4B3dVENuO0EApPZrGn3Qw27p9reY86YIpngS3nSJ4c9E';
const _nonce = 'AAECAwQFBgcICQoL';
const _ct =
    'AZSCr8_2S3P9s4pX06HOTnq5Hl1ODTIF8Dy-UdOrPnW3UHcI3uqe9Chb4vYGwT08xMb4_gTWu2fxIgIb1VHVB8LaZygidxsDPZ5rb59OlKs1hi6exagwNoCHqXFBtXvQ32qRUhbZyX0h_aBntSrZ7SOmpG1_s80HGIJuxio6qzbWjkqK7zvXk5XOU0CZ03Mj_i5skIKIGJJPjkFPWRJDwZbCLE18x8ggadtO_KP3KSy3UVvRiX2X0EItOtCqcq0WHs3a_s-7OdqwnsnZpDyE3ZIqXceuGxuof_eHwoW3d4-p7iQOivnfGTqLdBgtFaJwr3GvhYbnAGhM8xeIk1p6Ozak89ZOUBarcik42QigNVk';

Uint8List _hex(String h) => Uint8List.fromList([
      for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16),
    ]);

const _sealed = SealedBlob(epk: _epk, nonce: _nonce, ct: _ct);

Uint8List _open({
  SealedBlob sealed = _sealed,
  String deviceId = _deviceId,
  String kind = 'info',
  String? privateHex,
}) =>
    PushSeal.open(
      privateD: _hex(privateHex ?? _privateHex),
      publicPoint: base64.decode(_publicB64),
      sealed: sealed,
      deviceId: deviceId,
      kind: kind,
    );

void main() {
  test('opens the shared test vector to its plaintext', () {
    expect(utf8.decode(_open()), _plain);
  });

  test('does not open for another device or another kind', () {
    expect(() => _open(deviceId: 'other-device'), throwsA(isA<PushSealException>()));
    expect(() => _open(kind: 'ask'), throwsA(isA<PushSealException>()));
  });

  test('does not open with another key, or after a byte changed', () {
    expect(
      () => _open(privateHex: '0000000000000000000000000000000000000000000000000000000000000003'),
      throwsA(isA<PushSealException>()),
    );
    final raw = base64Url.decode(_ct.padRight((_ct.length + 3) ~/ 4 * 4, '='));
    raw[0] ^= 1;
    final changed = SealedBlob(
      epk: _epk,
      nonce: _nonce,
      ct: base64Url.encode(raw).replaceAll('=', ''),
    );
    expect(() => _open(sealed: changed), throwsA(isA<PushSealException>()));
  });

  test('refuses a note of the wrong shape before using any key', () {
    expect(
      () => _open(sealed: const SealedBlob(epk: 'AAAA', nonce: _nonce, ct: _ct)),
      throwsA(isA<PushSealException>()),
    );
    expect(
      () => _open(sealed: const SealedBlob(epk: _epk, nonce: 'AAAA', ct: _ct)),
      throwsA(isA<PushSealException>()),
    );
  });

  test('reads a blob from JSON and refuses an unknown version', () {
    expect(
      SealedBlob.fromJson({'v': 1, 'epk': _epk, 'nonce': _nonce, 'ct': _ct}).nonce,
      _nonce,
    );
    expect(
      () => SealedBlob.fromJson({'v': 2, 'epk': _epk, 'nonce': _nonce, 'ct': _ct}),
      throwsA(isA<PushSealException>()),
    );
    expect(() => SealedBlob.fromJson({'v': 1, 'epk': _epk}), throwsA(isA<PushSealException>()));
  });

  test('makes a key pair whose public point matches its scalar', () {
    final pair = PushSeal.newKeyPair();
    expect(pair.privateD.length, 32);
    expect(pair.publicPoint.length, 65);
    expect(pair.publicPoint[0], 0x04);
    expect(PushSeal.keyPairFromScalar(pair.privateD).publicPoint, pair.publicPoint);
    // Scalar 1 gives the curve's generator: the vector's recipient point.
    expect(
      base64.encode(PushSeal.keyPairFromScalar(_hex(_privateHex)).publicPoint),
      _publicB64,
    );
    expect(PushSeal.newKeyPair().publicPoint, isNot(pair.publicPoint));
  });
}
