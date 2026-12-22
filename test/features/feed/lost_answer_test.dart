import 'dart:math';
import 'dart:typed_data';

import 'package:agentmux_mobile/core/viewer/device_key_store.dart';
import 'package:agentmux_mobile/core/viewer/paired_host.dart';
import 'package:agentmux_mobile/core/viewer/viewer_client.dart';
import 'package:agentmux_mobile/features/feed/send_controller.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/viewer/viewer_fakes.dart';

/// The request goes out; no answer comes back.
class _AnswerLost implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => throw DioException.receiveTimeout(
    timeout: const Duration(seconds: 20),
    requestOptions: options,
  );

  @override
  void close({bool force = false}) {}
}

/// The computer is not there to send to.
class _NoConnection implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => throw DioException.connectionError(
    requestOptions: options,
    reason: 'refused',
  );

  @override
  void close({bool force = false}) {}
}

Future<SendController> _send(HttpClientAdapter adapter) async {
  final keys = FakeDeviceKeyStore();
  await keys.create(deviceKeyAlias('p1'));
  final send = SendController(
    clientFor:
        ({required host, required port, required fingerprint, token}) =>
            ViewerClient(
              host: host,
              port: port,
              fingerprint: fingerprint,
              token: token,
              adapter: adapter,
            ),
    pairing: PairingMatch(
      paired: testPairedHost(),
      host: '198.51.100.20',
      port: 29800,
    ),
    agent: 'AgentA',
    keys: keys,
    random: Random(1),
  );
  addTearDown(send.dispose);
  send.send('deploy it');
  await pumpEventQueue();
  return send;
}

void main() {
  test('a lost answer says the message may have arrived', () async {
    final send = await _send(_AnswerLost());
    expect(
      sendFailureText(send.messages.single),
      'No answer from the computer: it may have arrived.',
    );
  });

  test('no connection at all says it did not send', () async {
    final send = await _send(_NoConnection());
    expect(
      sendFailureText(send.messages.single),
      "Didn't send: can't reach the computer.",
    );
  });

  test('a message that failed here and is in the feed is dropped', () async {
    final send = await _send(_AnswerLost());
    expect(send.messages.single.state, SentState.failed);
    final id = send.messages.single.id;

    send.shown((other) => other == id);

    expect(send.messages, isEmpty);
  });
}
