import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_provider.dart';
import 'cloud_refusal.dart';
import 'muxbus_client.dart';
import 'muxbus_socket.dart';

/// The last call AgentMux Cloud refused for lack of free allowance, for the app
/// to tell the person once; the app sets it back to null when it has.
final cloudRefusalProvider = StateProvider<CloudRefusal?>((ref) {
  ref.watch(sessionProvider);
  return null;
});

final muxbusClientProvider = Provider<MuxbusClient>((ref) {
  return MuxbusClient(
    ref.watch(authRepositoryProvider),
    onRefusal:
        (refusal) => ref.read(cloudRefusalProvider.notifier).state = refusal,
  );
});

final muxbusSocketProvider = Provider<MuxbusSocket>((ref) {
  // A connection is one person's: each sign-in opens its own.
  ref.watch(sessionProvider);
  final socket = MuxbusSocket(ref.watch(authRepositoryProvider));
  socket.init();
  ref.onDispose(socket.dispose);
  return socket;
});
