import 'dart:convert';

import 'package:agentmux_mobile/features/feed/transcript.dart';
import 'package:flutter_test/flutter_test.dart';

import 'claude_fixtures.dart';

/// One line of an ACP agent's log: a `session/update` notification.
String _update(Map<String, Object?> update) => jsonEncode({
  'jsonrpc': '2.0',
  'method': 'session/update',
  'params': {'sessionId': 's', 'update': update},
});

String _chunk(String kind, String text) => _update({
  'sessionUpdate': kind,
  'content': {'type': 'text', 'text': text},
});

/// One line of a Codex log.
String _item(String stage, Map<String, Object?> item) =>
    jsonEncode({'type': 'item.$stage', 'item': item});

void main() {
  test('an ACP agent\'s reply, thought, command and its output', () {
    final t = Transcript(provider: 'grok')
      ..addFrames([
        userPrompt('run the tests'),
        _chunk('agent_thought_chunk', 'Hm.'),
        _chunk('agent_message_chunk', 'Running '),
        _chunk('agent_message_chunk', 'them.'),
        _update({
          'sessionUpdate': 'tool_call',
          'toolCallId': 'c1',
          'title': 'Run tests',
          'kind': 'execute',
          'status': 'pending',
          'rawInput': {'command': 'npm test'},
        }),
      ]);
    expect(t.items.map((i) => i.runtimeType), [
      PromptItem,
      ThinkingItem,
      AssistantTextItem,
      ToolCallItem,
    ]);
    expect((t.items[2] as AssistantTextItem).text, 'Running them.');
    final call = t.items[3] as ToolCallItem;
    expect((call.name, call.summary, call.state), ('Bash', 'npm test', ToolState.running));
    expect(t.turn.open, isTrue);

    t.addFrames([
      _update({
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'c1',
        'status': 'failed',
        'content': [
          {
            'type': 'content',
            'content': {'type': 'text', 'text': '2 failed'},
          },
        ],
      }),
      _chunk('agent_message_chunk', 'Two failed.'),
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 3,
        'result': {'stopReason': 'end_turn'},
      }),
    ]);
    expect((call.state, call.result), (ToolState.failed, '2 failed'));
    expect((t.items.last as AssistantTextItem).text, 'Two failed.');
    expect(t.turn.open, isFalse);
  });

  test('an ACP error is shown', () {
    final t = Transcript(provider: 'copilot')
      ..addFrames([
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 3,
          'error': {'code': -32000, 'message': 'sign in first'},
        }),
      ]);
    expect((t.items.single as ErrorItem).message, 'sign in first');
  });

  test('Codex: reply, command with its output, and a failed turn', () {
    final t = Transcript(provider: 'codex')
      ..addFrames([
        jsonEncode({'type': 'thread.started', 'thread_id': 'x'}),
        jsonEncode({'type': 'turn.started'}),
        _item('started', {
          'id': 'item_0',
          'type': 'command_execution',
          'command': 'git status',
          'status': 'in_progress',
        }),
        _item('completed', {
          'id': 'item_0',
          'type': 'command_execution',
          'command': 'git status',
          'aggregated_output': 'clean',
          'exit_code': 0,
          'status': 'completed',
        }),
        _item('completed', {'id': 'item_1', 'type': 'agent_message', 'text': 'All clean.'}),
        jsonEncode({
          'type': 'turn.failed',
          'error': {'message': 'stream disconnected'},
        }),
        // The next turn counts its items from nothing again.
        _item('started', {'id': 'item_0', 'type': 'command_execution', 'command': 'ls'}),
      ]);
    expect(t.items.map((i) => i.runtimeType), [
      ToolCallItem,
      AssistantTextItem,
      ErrorItem,
      ToolCallItem,
    ]);
    final first = t.items[0] as ToolCallItem;
    expect((first.summary, first.result, first.state), ('git status', 'clean', ToolState.done));
    expect((t.items[2] as ErrorItem).message, 'stream disconnected');
    expect((t.items[3] as ToolCallItem).summary, 'ls');
  });
}
