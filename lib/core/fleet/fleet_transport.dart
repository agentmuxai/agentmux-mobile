import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../discovery/local_api_client.dart';
import '../discovery/models/lan_instance.dart';
import 'fleet_snapshot.dart';
import 'sse.dart';

/// The desktop does not serve this route (an older srv): the session should
/// fall back to the next mode rather than retry.
class FleetFeedUnsupported implements Exception {
  const FleetFeedUnsupported(this.route);
  final String route;

  @override
  String toString() => 'FleetFeedUnsupported($route)';
}

/// Outcome of one conditional `GET /agentmux/fleet`.
sealed class FleetPoll {
  const FleetPoll();
}

class FleetFetched extends FleetPoll {
  const FleetFetched(this.snapshot);
  final FleetSnapshot snapshot;
}

class FleetNotModified extends FleetPoll {
  const FleetNotModified();
}

/// What the pre-fleet-feed routes report (`/agentmux/discovery`, falling back
/// to `/agentmux/reactive/agent-names` for a `lan_key`).
typedef LegacyFleetInfo = ({
  String hostname,
  String version,
  String? channel,
  List<LanAgent> agents,
});

/// The fleet route refused this device: it is not paired with the computer
/// (HTTP 403, reason `not_paired`). The device has to pair again.
class FleetNotPaired implements Exception {
  const FleetNotPaired(this.route, {this.said = false});
  final String route;

  /// The body said so (`reason: not_paired`). False when the 403 had no
  /// readable reason (a proxy, a portal, a cut-off answer): worth telling
  /// the person, not worth marking a pairing refused.
  final bool said;

  @override
  String toString() => 'FleetNotPaired($route)';
}

/// How a session talks to one channel. An interface so the session's
/// timing and fallback logic can be tested against a scripted fake.
abstract class FleetTransport {
  /// Opens the push stream. Emits `null` once the server accepted the stream
  /// and again for every heartbeat or other non-event bytes (proof of life),
  /// and a snapshot for every `fleet` event. Errors with
  /// [FleetFeedUnsupported] for an older srv, a [TimeoutException] after
  /// [idleTimeout] of silence, or the underlying network error.
  Stream<FleetSnapshot?> events({String? lastEventId});

  /// One conditional fetch; [etag] is the previous `epoch:rev`.
  Future<FleetPoll> poll({String? etag});

  /// The legacy routes, for an srv that predates the fleet feed, or for a
  /// full-key (QR/manual) connection, where `/agentmux/discovery` also
  /// reports the other channels on that machine.
  Future<LegacyFleetInfo> legacy();
}

/// [FleetTransport] over HTTP to `http://address:port` with `X-AuthKey`, and,
/// when this device is paired with the computer, its viewer token as
/// `Authorization: Bearer` (the fleet routes need both once the computer's
/// grace for unpaired phones ends).
class HttpFleetTransport implements FleetTransport {
  HttpFleetTransport(this.address, this.port, this.authKey,
      {Dio? dio, this.viewerToken})
      : _dio = dio ??
            Dio(BaseOptions(
              baseUrl: 'http://$address:$port',
              connectTimeout: const Duration(seconds: 5),
              receiveTimeout: const Duration(seconds: 10),
              headers: {'X-AuthKey': authKey},
            ));

  final String address;
  final int port;
  final String authKey;

  /// The viewer token of this device's pairing with the computer, read on
  /// every request, so a pairing made or redone while a session runs is used
  /// at once. Null (or a null answer) sends none.
  final String? Function()? viewerToken;
  final Dio _dio;

  Map<String, String> _tokenHeader() {
    final token = viewerToken?.call();
    if (token == null || token.isEmpty) return const {};
    return {'Authorization': 'Bearer $token'};
  }

  /// One client for the session's lifetime: a new one per poll would leave a
  /// connection pool behind every few seconds.
  late final LocalApiClient _legacy =
      LocalApiClient.fromParts(address, port, authKey);

  /// Two missed 15 s heartbeats (spec section 6).
  static const idleTimeout = Duration(seconds: 30);

  static bool _unsupported(int? status) =>
      status == 404 || status == 405 || status == 501;

  @override
  Stream<FleetSnapshot?> events({String? lastEventId}) {
    final cancel = CancelToken();
    StreamSubscription<List<int>>? bytesSub;
    late final StreamController<FleetSnapshot?> out;
    out = StreamController<FleetSnapshot?>(
      onListen: () async {
        try {
          final res = await _dio.get<ResponseBody>(
            '/agentmux/fleet/events',
            cancelToken: cancel,
            options: Options(
              responseType: ResponseType.stream,
              // The stream is long-lived; idleness is policed below instead.
              receiveTimeout: idleTimeout + const Duration(seconds: 15),
              headers: {
                'Accept': 'text/event-stream',
                if (lastEventId != null) 'Last-Event-ID': lastEventId,
                ..._tokenHeader(),
              },
            ),
          );
          final body = res.data;
          if (body == null) throw const FleetFeedUnsupported('fleet/events');
          out.add(null);
          // Ends the stream with [e] so the session reconnects. Also stops
          // reading: after a parse failure the parser's buffer is poisoned.
          void fail(Object e, StackTrace st) {
            if (out.isClosed) return;
            cancel.cancel();
            unawaited(bytesSub?.cancel());
            out.addError(e, st);
            unawaited(out.close());
          }

          final parser = SseParser();
          final decoder = const Utf8Decoder(allowMalformed: true)
              .startChunkedConversion(_SinkFn((text) {
            if (out.isClosed) return;
            final List<SseEvent> events;
            try {
              events = parser.add(text);
            } on FormatException catch (e, st) {
              // An over-long line from a misbehaving peer: a lost stream, not
              // proof of life (muxreview P2 on #34).
              fail(e, st);
              return;
            }
            out.add(null);
            for (final e in events) {
              if (e.event != 'fleet') continue;
              final snap = FleetSnapshot.tryParse(_tryJson(e.data));
              if (snap != null) out.add(snap);
            }
          }));
          bytesSub = body.stream.timeout(idleTimeout).listen(
                decoder.add,
                onError: fail,
                onDone: () {
                  if (!out.isClosed) unawaited(out.close());
                },
                cancelOnError: true,
              );
        } on DioException catch (e, st) {
          if (_unsupported(e.response?.statusCode)) {
            out.addError(const FleetFeedUnsupported('fleet/events'), st);
          } else if (await _refusal(e) case final said?) {
            out.addError(FleetNotPaired('fleet/events', said: said), st);
          } else {
            out.addError(e, st);
          }
          await out.close();
        } catch (e, st) {
          out.addError(e, st);
          await out.close();
        }
      },
      onCancel: () async {
        cancel.cancel();
        await bytesSub?.cancel();
      },
    );
    return out.stream;
  }

  @override
  Future<FleetPoll> poll({String? etag}) async {
    try {
      final res = await _dio.get<Object>(
        '/agentmux/fleet',
        options: Options(
          headers: {
            if (etag != null) 'If-None-Match': '"$etag"',
            ..._tokenHeader(),
          },
          validateStatus: (s) => s != null && (s < 300 || s == 304),
        ),
      );
      if (res.statusCode == 304) return const FleetNotModified();
      final snap = FleetSnapshot.tryParse(res.data);
      if (snap == null) throw const FormatException('not a fleet body');
      return FleetFetched(snap);
    } on DioException catch (e) {
      if (_unsupported(e.response?.statusCode)) {
        throw const FleetFeedUnsupported('fleet');
      }
      if (await _refusal(e) case final said?) {
        throw FleetNotPaired('fleet', said: said);
      }
      rethrow;
    }
  }

  /// Whether [e] is a refusal for not being paired: null when it is not one,
  /// true when the body says `not_paired`, false for a 403 that says nothing
  /// readable. These two routes answer 403 for nothing else (a wrong LAN key
  /// is 401), so the latter still tells the person to pair rather than
  /// showing a silent empty list; only a body that says so is proof.
  Future<bool?> _refusal(DioException e) async {
    final res = e.response;
    if (res == null || res.statusCode != 403) return null;
    final data = res.data;
    Object? body = data;
    if (data is ResponseBody) {
      try {
        final bytes = <int>[];
        await for (final chunk
            in data.stream.timeout(const Duration(seconds: 2))) {
          bytes.addAll(chunk);
          if (bytes.length > 4096) break;
        }
        body = _tryJson(utf8.decode(bytes, allowMalformed: true));
      } catch (_) {
        return false;
      }
    } else if (data is String) {
      body = _tryJson(data);
    }
    if (body is Map && body['reason'] is String) {
      return body['reason'] == 'not_paired' ? true : null;
    }
    return false;
  }

  @override
  Future<LegacyFleetInfo> legacy() => _legacy.fetchDiscoveryInfo();

  static Object? _tryJson(String data) {
    try {
      return jsonDecode(data);
    } catch (_) {
      return null;
    }
  }
}

class _SinkFn implements Sink<String> {
  _SinkFn(this._onData);
  final void Function(String) _onData;

  @override
  void add(String data) => _onData(data);

  @override
  void close() {}
}
