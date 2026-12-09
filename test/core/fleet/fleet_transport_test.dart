import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agentmux_mobile/core/fleet/fleet_snapshot.dart';
import 'package:agentmux_mobile/core/fleet/fleet_transport.dart';
import 'package:agentmux_mobile/core/fleet/sse.dart';

/// Answers every request with [status] and the chunks of [body], then
/// leaves the stream open (as a live SSE connection does) unless [endAfterBody].
class _Adapter implements HttpClientAdapter {
  _Adapter(this.body,
      {this.status = 200,
      this.endAfterBody = false,
      this.contentType = 'application/json'});
  final List<String> body;
  final String contentType;
  final int status;
  final bool endAfterBody;
  StreamController<Uint8List>? controller;

  /// The headers of every request, newest last.
  final requests = <Map<String, dynamic>>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(Map.of(options.headers));
    final c = StreamController<Uint8List>();
    controller = c;
    for (final chunk in body) {
      c.add(Uint8List.fromList(utf8.encode(chunk)));
    }
    if (endAfterBody) unawaited(c.close());
    return ResponseBody(c.stream, status, headers: {
      Headers.contentTypeHeader: [contentType],
    });
  }

  @override
  void close({bool force = false}) {}
}

HttpFleetTransport _transport(_Adapter adapter,
    {String? Function()? viewerToken}) {
  final dio = Dio(BaseOptions(baseUrl: 'http://192.0.2.20:29704'))
    ..httpClientAdapter = adapter;
  return HttpFleetTransport('192.0.2.20', 29704, 'k',
      dio: dio, viewerToken: viewerToken);
}

const _notPaired =
    '{"success":false,"error":"not paired with this machine: unknown token",'
    '"reason":"not_paired"}';

const _event =
    'event: fleet\nid: e1:2\ndata: {"epoch":"e1","rev":2,"hostname":"studio-pc",'
    '"channel":"local-main","version":"0.59.7","agents":["Clamk"]}\n\n';

void main() {
  test('events: accepted, then the fleet snapshot', () async {
    final items = await _transport(_Adapter(['retry: 3000\n\n', _event], endAfterBody: true))
        .events()
        .toList();
    expect(items.first, isNull);
    final snap = items.whereType<FleetSnapshot>().single;
    expect(snap.eventId, 'e1:2');
    expect(snap.agents, ['Clamk']);
  });

  group('viewer token', () {
    test('both fleet routes send it as a bearer token', () async {
      final events = _Adapter(['retry: 3000\n\n', _event], endAfterBody: true);
      await _transport(events, viewerToken: () => 'amxv_abc').events().toList();
      expect(events.requests.single['Authorization'], 'Bearer amxv_abc');

      final poll = _Adapter(const ['{"epoch":"e1","rev":2,"agents":[]}'], endAfterBody: true);
      await _transport(poll, viewerToken: () => 'amxv_abc').poll();
      expect(poll.requests.single['Authorization'], 'Bearer amxv_abc');
    });

    test('a device that is not paired sends none', () async {
      final events = _Adapter(['retry: 3000\n\n'], endAfterBody: true);
      await _transport(events).events().toList();
      expect(events.requests.single.containsKey('Authorization'), isFalse);

      final poll = _Adapter(const ['{"epoch":"e1","rev":2,"agents":[]}'], endAfterBody: true);
      await _transport(poll, viewerToken: () => null).poll();
      expect(poll.requests.single.containsKey('Authorization'), isFalse);
    });

    test('is read on every request, so a new pairing is used at once',
        () async {
      var token = 'amxv_old';
      final poll = _Adapter(const ['{"epoch":"e1","rev":2,"agents":[]}'], endAfterBody: true);
      final t = _transport(poll, viewerToken: () => token);
      await t.poll();
      token = 'amxv_new';
      await t.poll();
      expect(poll.requests.map((r) => r['Authorization']),
          ['Bearer amxv_old', 'Bearer amxv_new']);
    });

    test('a 403 not_paired is FleetNotPaired on the poll and the stream',
        () async {
      await expectLater(
        _transport(_Adapter([_notPaired], status: 403, endAfterBody: true)).poll(),
        throwsA(isA<FleetNotPaired>().having((e) => e.said, 'said', isTrue)),
      );
      await expectLater(
        _transport(_Adapter([_notPaired], status: 403, endAfterBody: true))
            .events()
            .toList(),
        throwsA(isA<FleetNotPaired>()),
      );
    });

    test('only a body that says not_paired is proof of it', () async {
      await expectLater(
        _transport(_Adapter([_notPaired], status: 403, endAfterBody: true))
            .poll(),
        throwsA(isA<FleetNotPaired>().having((e) => e.said, 'said', isTrue)),
      );
      // No readable reason (a proxy, a portal, a cut-off answer): still told
      // to the person, but not proof.
      final unreadable = [
        _Adapter(const [], status: 403, endAfterBody: true),
        _Adapter(const ['<html>blocked</html>'],
            status: 403, endAfterBody: true, contentType: 'text/html'),
        _Adapter(const ['{"x":1}'], status: 403, endAfterBody: true),
      ];
      for (final adapter in unreadable) {
        await expectLater(
          _transport(adapter).poll(),
          throwsA(
              isA<FleetNotPaired>().having((e) => e.said, 'said', isFalse)),
        );
      }
    });

    test('a 403 for another reason, and a 401, stay plain errors', () async {
      await expectLater(
        _transport(_Adapter(const ['{"reason":"other"}'], status: 403, endAfterBody: true)).poll(),
        throwsA(isA<DioException>()),
      );
      await expectLater(
        _transport(_Adapter(const ['{"error":"bad key"}'], status: 401, endAfterBody: true)).poll(),
        throwsA(isA<DioException>()),
      );
    });
  });

  test('a 404 is FleetFeedUnsupported, so the session falls back', () async {
    await expectLater(
      _transport(_Adapter(const [], status: 404)).events().toList(),
      throwsA(isA<FleetFeedUnsupported>()),
    );
  });

  test('an over-long line ends the stream with an error instead of looking live',
      () async {
    final adapter = _Adapter(['data: ${'x' * (SseParser.maxLineLength + 10)}']);
    final items = <FleetSnapshot?>[];
    Object? error;
    final done = Completer<void>();
    _transport(adapter).events().listen(
          items.add,
          onError: (Object e) => error = e,
          onDone: done.complete,
        );
    await done.future.timeout(const Duration(seconds: 5));
    expect(error, isA<FormatException>());
    // Only the "accepted" signal; the poisoned chunk is not proof of life.
    expect(items, [null]);
    // And it stopped reading.
    expect(adapter.controller!.hasListener, isFalse);
  });
}
