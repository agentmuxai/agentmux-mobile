import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../auth/auth_repository.dart';
import '../logging/app_logger.dart';

const _wsBase = String.fromEnvironment(
  'MUXBUS_WS_BASE',
  defaultValue: 'wss://muxbus-ws.agentmux.ai',
);

enum MuxbusEventType { injectAvailable, unknown }

class MuxbusEvent {
  const MuxbusEvent(this.type);
  final MuxbusEventType type;
}

/// Opens the socket; tests give their own.
typedef MuxbusConnect = WebSocketChannel Function(Uri uri, Map<String, dynamic> headers);

// Singleton WebSocket connection; connects on foreground, disconnects on background.
// Broadcasts MuxbusEvent to all listeners.
class MuxbusSocket with WidgetsBindingObserver {
  MuxbusSocket(this._auth, {MuxbusConnect? connect}) : _open = connect ?? _ioConnect;

  final AuthRepository _auth;
  final MuxbusConnect _open;

  static WebSocketChannel _ioConnect(Uri uri, Map<String, dynamic> headers) =>
      IOWebSocketChannel.connect(uri, headers: headers);

  WebSocketChannel? _channel;
  final _controller = StreamController<MuxbusEvent>.broadcast();
  Timer? _pingTimer;
  Timer? _retry;
  bool _disposed = false;
  bool _foreground = true;

  /// Counts the attempts and the disconnects. An attempt that finds it moved
  /// on while it read the token leaves the socket to the newer one.
  int _generation = 0;

  /// Tries in a row that opened nothing, for the wait before the next.
  int _failures = 0;

  Stream<MuxbusEvent> get events => _controller.stream;

  void init() {
    WidgetsBinding.instance.addObserver(this);
    _foreground = WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused;
    _connect();
  }

  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _disconnect();
    _controller.close();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      _failures = 0;
      _connect();
    } else if (state == AppLifecycleState.paused) {
      _foreground = false;
      _disconnect();
    }
  }

  Future<void> _connect() async {
    if (_disposed || !_foreground || _channel != null) return;
    final generation = ++_generation;
    _retry?.cancel();
    try {
      final token = await _auth.getValidAccessToken();
      if (generation != _generation) return;
      // No path suffix -- the ApiMapping for muxbus-ws.agentmux.ai has no
      // apiMappingKey, so the client connects at the domain root (matches
      // the desktop client, fixed for the same reason in agentmux#1955; see
      // muxbus-websocket.ts's own comment on this). A stray "/ws" here
      // silently failed every handshake (DOC-001, 2026-07-29 documentation
      // analyst).
      final uri = Uri.parse(_wsBase);
      // The token must go in the Authorization header -- ws-connect.ts's
      // $connect handler reads event.headers["authorization"], not the
      // Sec-WebSocket-Protocol header WebSocketChannel.connect's `protocols`
      // param would have set. IOWebSocketChannel (dart:io-backed, fine here
      // since this app has no web target) is what actually supports custom
      // handshake headers; the cross-platform WebSocketChannel.connect
      // factory does not.
      final channel = _open(uri, {'Authorization': 'Bearer $token'});
      _channel = channel;

      channel.stream.listen(
        _onMessage,
        onDone: () => _onDisconnect(channel),
        onError: (Object e, StackTrace stackTrace) {
          AppLogger.log(
            'Muxbus socket stream error',
            name: 'MuxbusSocket',
            error: e,
            stackTrace: stackTrace,
          );
          _onDisconnect(channel);
        },
        cancelOnError: true,
      );
      // A failed handshake also reaches the stream, which handles it.
      unawaited(channel.ready.then<void>((_) => _failures = 0, onError: (Object _) {}));

      _pingTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        _channel?.sink.add(json.encode({'type': 'ping'}));
      });
    } catch (e, stackTrace) {
      AppLogger.log(
        'Muxbus socket connect failed, will retry',
        name: 'MuxbusSocket',
        error: e,
        stackTrace: stackTrace,
      );
      if (generation == _generation) _retryLater();
    }
  }

  void _disconnect() {
    _generation++;
    _retry?.cancel();
    _pingTimer?.cancel();
    _pingTimer = null;
    _channel?.sink.close();
    _channel = null;
  }

  void _onDisconnect(WebSocketChannel channel) {
    // One closed here, or replaced since, says nothing about the one in use.
    if (!identical(channel, _channel)) return;
    _channel = null;
    _pingTimer?.cancel();
    _pingTimer = null;
    _retryLater();
  }

  /// Tries again while the app is open: after 5 s, then twice as long each
  /// time nothing opened, up to a minute.
  void _retryLater() {
    if (_disposed || !_foreground) return;
    final seconds = min(60, 5 << min(_failures, 4));
    _failures++;
    _retry?.cancel();
    _retry = Timer(Duration(seconds: seconds), _connect);
  }

  void _onMessage(dynamic raw) {
    try {
      final msg = json.decode(raw as String) as Map<String, dynamic>;
      final type = msg['type'] as String?;
      if (type == 'inject_available') {
        _controller.add(const MuxbusEvent(MuxbusEventType.injectAvailable));
      }
    } catch (e, stackTrace) {
      AppLogger.log(
        'Muxbus socket message parse failed',
        name: 'MuxbusSocket',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }
}
