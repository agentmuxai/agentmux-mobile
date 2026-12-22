import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_provider.dart';
import '../../core/api/muxbus_socket.dart';
import '../../core/models/message.dart';

/// One agent as one sign-in sees it (`session` is `sessionProvider`).
typedef AgentDetailKey = ({int session, String agentId});

class AgentDetailNotifier
    extends FamilyAsyncNotifier<List<Message>, AgentDetailKey> {
  @override
  Future<List<Message>> build(AgentDetailKey key) async {
    final socket = ref.watch(muxbusSocketProvider);
    final sub = socket.events.listen((event) {
      if (event.type == MuxbusEventType.injectAvailable) refresh();
    });
    ref.onDispose(sub.cancel);

    return _fetch();
  }

  // A read-only view: leaves the agent's unread messages unread.
  Future<List<Message>> _fetch() => ref
      .read(muxbusClientProvider)
      .getMessages(arg.agentId, unreadOnly: false);

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(_fetch);
  }
}

final agentDetailProvider = AsyncNotifierProviderFamily<AgentDetailNotifier,
    List<Message>, AgentDetailKey>(
  AgentDetailNotifier.new,
);
