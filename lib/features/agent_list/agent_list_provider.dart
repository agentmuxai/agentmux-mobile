import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_provider.dart';
import '../../core/api/muxbus_socket.dart';
import '../../core/models/agent.dart';

class AgentListNotifier extends FamilyAsyncNotifier<List<Agent>, int> {
  @override
  Future<List<Agent>> build(int session) async {
    // Refresh the list on every inject_available signal.
    final socket = ref.watch(muxbusSocketProvider);
    final sub = socket.events.listen((event) {
      if (event.type == MuxbusEventType.injectAvailable) refresh();
    });
    ref.onDispose(sub.cancel);

    return _fetch();
  }

  Future<List<Agent>> _fetch() =>
      ref.read(muxbusClientProvider).getAgents();

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(_fetch);
  }
}

/// Keyed by `sessionProvider`: each sign-in has its own list, so nothing of one
/// person's is shown to the next, not even while theirs loads.
final agentListProvider =
    AsyncNotifierProviderFamily<AgentListNotifier, List<Agent>, int>(
  AgentListNotifier.new,
);
