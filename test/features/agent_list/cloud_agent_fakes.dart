import 'package:agentmux_mobile/core/api/api_provider.dart';
import 'package:agentmux_mobile/core/api/muxbus_client.dart';
import 'package:agentmux_mobile/core/api/muxbus_socket.dart';
import 'package:agentmux_mobile/core/auth/auth_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/auth_fakes.dart';

/// A signed-in account whose cloud answers are canned: the real client over a
/// fake network, and a socket that never connects.
class FakeCloud {
  FakeCloud({Map<String, FakeAnswer>? routes})
    : adapter = RouteAdapter({
        '/api/messages': const FakeAnswer(200, {'messages': <Object>[]}),
        ...?routes,
      });

  final auth = FakeAuthRepository(signedIn: true);
  final RouteAdapter adapter;

  List<Override> get overrides => [
    authRepositoryProvider.overrideWithValue(auth),
    muxbusClientProvider.overrideWithValue(
      MuxbusClient(auth, httpClientAdapter: adapter),
    ),
    muxbusSocketProvider.overrideWithValue(MuxbusSocket(auth)),
  ];
}
