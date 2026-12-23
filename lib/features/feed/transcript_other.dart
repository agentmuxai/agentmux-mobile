part of 'transcript.dart';

/// The lines of agents that aren't Claude Code, as the computer stores and
/// forwards them: ACP agents' JSON-RPC lines and Codex's events. The same
/// shapes the desktop reads (`providers/acp-translator.ts`,
/// `providers/codex-translator.ts`); anything else is shown as its plain text.
extension OtherFrames on Transcript {
  void _otherFrame(String frame) {
    final f = Transcript._json(frame);
    if (f == null) {
      final t = frame.trim();
      if (t.isNotEmpty) _items.add(PlainTextItem(_nextKey++, Transcript._cap(t)));
      return;
    }
    switch (f['type']) {
      case 'amx_truncated':
        _truncated(f);
        return;
      // What was sent to it, recorded by AgentMux the same way for every agent.
      case 'user_message':
        final m = f['message'];
        if (m is String) _userText(m, f);
        return;
      case 'user':
        final message = f['message'];
        if (message is Map && message['content'] is String) {
          _user(message['content'], null, f);
          return;
        }
    }
    if (_acpFrame(f) || _codexFrame(f)) return;
    final text = Transcript.bestText(f);
    if (text != null && text.trim().isNotEmpty) {
      _items.add(PlainTextItem(_nextKey++, Transcript._cap(text)));
    }
  }

  // ─── ACP ───────────────────────────────────────────────────────────────────

  bool _acpFrame(Map<String, dynamic> f) {
    final result = f['result'];
    if (result is Map && result['stopReason'] is String) {
      final stop = result['stopReason'];
      _endCalls(stop == 'end_turn' || stop == 'max_tokens' ? ToolState.done : ToolState.cancelled);
      // The computer writes `error` when an error did end the turn.
      _endTurn(const {}, failed: stop == 'error');
      return true;
    }
    final error = f['error'];
    if (error is Map && f['id'] != null) {
      final message = error['message'];
      _items.add(ErrorItem(
        _nextKey++,
        message is String && message.isNotEmpty ? message : 'The agent returned an error.',
      ));
      return true;
    }
    final params = f['params'];
    final update = params is Map ? params['update'] : f['update'];
    if (update is! Map || update['sessionUpdate'] is! String) return false;
    switch (update['sessionUpdate']) {
      case 'agent_message_chunk':
        final text = _blockText(update['content']);
        if (text.isNotEmpty) _replyChunk(text);
      case 'agent_thought_chunk':
        final text = _blockText(update['content']);
        if (text.isNotEmpty) _thoughtChunk(text);
      case 'tool_call' || 'tool_call_update':
        _acpTool(update);
    }
    // The other updates (modes, commands, plans) show nothing.
    return true;
  }

  static String _blockText(Object? block) {
    if (block is String) return block;
    if (block is Map && block['type'] == 'text' && block['text'] is String) {
      return block['text'] as String;
    }
    return '';
  }

  void _replyChunk(String text) {
    _openTurn();
    turn.phase = TurnPhase.writing;
    final last = _items.isEmpty ? null : _items.last;
    if (last != null && identical(last, _chunked) && last is AssistantTextItem) {
      _chunked = _items.last = AssistantTextItem(last.key, Transcript._cap(last.text + text));
    } else {
      _items.add(_chunked = AssistantTextItem(_nextKey++, Transcript._cap(text)));
    }
  }

  void _thoughtChunk(String text) {
    _openTurn();
    turn.phase = TurnPhase.thinking;
    final last = _items.isEmpty ? null : _items.last;
    if (last != null && identical(last, _chunked) && last is ThinkingItem) {
      last.text = Transcript._cap(last.text + text);
    } else {
      _items.add(_chunked = ThinkingItem(_nextKey++, Transcript._cap(text)));
    }
  }

  static const _acpKinds = {
    'execute': 'Bash',
    'read': 'Read',
    'edit': 'Edit',
    'search': 'Grep',
    'fetch': 'WebFetch',
  };

  void _acpTool(Map update) {
    final id = update['toolCallId'];
    if (id is! String || id.isEmpty) return;
    final raw = update['rawInput'];
    final input = raw is Map ? raw.cast<String, dynamic>() : null;
    var call = _calls[id];
    if (call == null) {
      if (update['sessionUpdate'] != 'tool_call') return;
      final title = update['title'];
      final name = update['name'];
      final kind = _acpKinds[update['kind']];
      final shown = name is String && name.isNotEmpty
          ? name
          : kind ?? (title is String && title.isNotEmpty ? title : 'tool');
      final summary = toolSummary(shown, input);
      call = _addCall(
        id,
        shown,
        summary.isEmpty && title is String && title != shown ? title : summary,
        input,
      );
    } else if (input != null && input.isNotEmpty) {
      call.input = input;
      final summary = toolSummary(call.name, input);
      if (summary.isNotEmpty) call.summary = summary;
    }
    final output = _acpOutput(update);
    if (output.isNotEmpty) call.result = Transcript._cap(output);
    switch (update['status']) {
      case 'completed':
        call.state = ToolState.done;
      case 'failed':
        call.state = ToolState.failed;
    }
  }

  /// What a tool call says it produced: its content, the command output some
  /// agents put under `_meta.terminal_output`, or a plain `rawOutput`.
  static String _acpOutput(Map update) {
    final parts = <String>[];
    final content = update['content'];
    if (content is List) {
      for (final item in content) {
        if (item is! Map) continue;
        if (item['type'] == 'content') {
          final text = _blockText(item['content']);
          if (text.isNotEmpty) parts.add(text);
        } else if (item['type'] == 'diff' && item['path'] is String) {
          parts.add(item['path'] as String);
        }
      }
    }
    final meta = update['_meta'];
    final terminal = meta is Map ? meta['terminal_output'] : null;
    final data = terminal is Map ? terminal['data'] : terminal;
    if (data is String && data.isNotEmpty) parts.add(data);
    final raw = update['rawOutput'];
    if (parts.isEmpty && raw is String) parts.add(raw);
    return parts.join('\n');
  }

  // ─── Codex ─────────────────────────────────────────────────────────────────

  bool _codexFrame(Map<String, dynamic> f) {
    final type = f['type'];
    switch (type) {
      case 'thread.started':
        _turnErrors.clear();
        return true;
      case 'agentmux_context':
        return true;
      case 'turn.started':
        // A turn that was cut off wrote no end; this one counts its items
        // from the start again.
        _endCalls(ToolState.cancelled);
        _turnErrors.clear();
        _openTurn();
        return true;
      case 'turn.completed':
        _endCalls(ToolState.done);
        _endTurn(f, failed: false);
        return true;
      case 'error':
        // Shown, no more: the turn goes on until it says it failed.
        _codexError(f);
        return true;
      case 'turn.failed':
        _codexError(f);
        _endCalls(ToolState.cancelled);
        _endTurn(const {}, failed: true);
        return true;
      case 'item.started' || 'item.updated' || 'item.completed':
        final item = f['item'];
        if (item is! Map) return true;
        return _codexItem(item, completed: type == 'item.completed');
    }
    return false;
  }

  bool _codexItem(Map item, {required bool completed}) {
    final kind = item['type'];
    final id = item['id'] is String ? item['id'] as String : '$kind';
    String text(Object? v) => v is String ? v : '';
    switch (kind) {
      case 'agent_message' || 'message':
        if (!completed || (kind == 'message' && item['role'] != 'assistant')) return true;
        var said = text(item['text']);
        final content = item['content'];
        if (said.isEmpty && content is List) {
          said = [
            for (final b in content)
              if (b is Map && b['type'] == 'output_text') text(b['text']),
          ].join();
        }
        if (said.trim().isEmpty) return true;
        _openTurn();
        _items.add(AssistantTextItem(_nextKey++, Transcript._cap(said)));
      case 'reasoning':
        final thought = text(item['text']);
        if (completed && thought.isNotEmpty) {
          _items.add(ThinkingItem(_nextKey++, Transcript._cap(thought)));
        }
      case 'command_execution':
        final command = text(item['command']);
        final call = _calls[id] ?? _addCall(id, 'Bash', toolSummary('Bash', {'command': command}), {'command': command});
        final output = text(item['aggregated_output']);
        if (output.isNotEmpty) call.result = Transcript._cap(output);
        if (completed) {
          final code = item['exit_code'];
          final status = item['status'];
          call.state = status == 'declined'
              ? ToolState.denied
              : (status == null || status == 'completed') && (code is! num || code == 0)
              ? ToolState.done
              : ToolState.failed;
        }
      case 'mcp_tool_call' || 'file_change' || 'web_search':
        final call = _calls[id] ?? _codexTool(id, item);
        final answer = _codexAnswer(item);
        if (answer.isNotEmpty) call.result = Transcript._cap(answer);
        if (completed) {
          call.state = item['status'] == 'failed' || item['error'] != null
              ? ToolState.failed
              : ToolState.done;
        }
      case 'error':
        final message = text(item['message']);
        if (completed && message.isNotEmpty && !message.startsWith('Model metadata for')) {
          _codexError(item);
        }
      default:
        return false;
    }
    return true;
  }

  ToolCallItem _codexTool(String id, Map item) {
    switch (item['type']) {
      case 'web_search':
        final input = <String, dynamic>{'query': item['query']};
        return _addCall(id, 'WebSearch', toolSummary('WebSearch', input), input);
      case 'file_change':
        final changes = item['changes'];
        final paths = [
          if (changes is List)
            for (final c in changes)
              if (c is Map && c['path'] is String) c['path'] as String,
        ];
        return _addCall(id, 'Edit', paths.join(', '), null);
      default:
        final raw = item['arguments'];
        final input = raw is Map ? raw.cast<String, dynamic>() : null;
        final name = '${item['server'] ?? 'mcp'}.${item['tool'] ?? 'tool'}';
        return _addCall(id, name, toolSummary(name, input), input);
    }
  }

  /// What an MCP tool answered: its error's words, else its result's text.
  static String _codexAnswer(Map item) {
    final error = item['error'];
    if (error is Map && error['message'] is String) return error['message'] as String;
    if (error is String) return error;
    final result = item['result'];
    if (result is String) return result;
    final content = result is Map ? result['content'] : null;
    if (content is! List) return '';
    return [
      for (final block in content)
        if (_blockText(block).isNotEmpty) _blockText(block),
    ].join('\n');
  }

  /// One row for one failure. Codex says it twice (`error`, then
  /// `turn.failed`), each time with the API's answer as a JSON string.
  void _codexError(Map f) {
    final error = f['error'];
    final raw = error is Map ? error['message'] : f['message'];
    var message = raw is String && raw.isNotEmpty ? raw : 'The turn failed.';
    var code = f['status'];
    final nested = Transcript._json(message);
    if (nested != null) {
      code = nested['status'] ?? code;
      final inner = nested['error'];
      final said = inner is Map ? inner['message'] : nested['message'];
      if (said is String && said.isNotEmpty) message = said;
    }
    // A dropped connection it is already retrying.
    if (message.contains('Reconnecting...')) return;
    if (!_turnErrors.add(message)) return;
    _items.add(ErrorItem(_nextKey++, message, code: code is int && code > 0 ? code : null));
  }

  // ─── Shared ────────────────────────────────────────────────────────────────

  ToolCallItem _addCall(String id, String name, String summary, Map<String, dynamic>? input) {
    _openTurn();
    turn.phase = TurnPhase.composing;
    final call = ToolCallItem(_nextKey++, id: id, name: name, summary: summary, input: input)
      ..receivedAt = _at;
    _items.add(call);
    return _calls[id] = call;
  }

  /// The turn is over: what still runs ended with it, and the ids can be
  /// used again (Codex counts them from the start of each turn).
  void _endCalls(ToolState state) {
    for (final call in _calls.values) {
      if (call.state == ToolState.running) call.state = state;
    }
    _calls.clear();
    // A reply after this is a new one.
    _chunked = null;
  }
}
