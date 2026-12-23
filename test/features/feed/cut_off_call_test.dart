import 'dart:async';

import 'package:agentmux_mobile/core/viewer/feed_events.dart';
import 'package:agentmux_mobile/features/feed/feed_controller.dart';
import 'package:agentmux_mobile/features/feed/transcript.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'claude_fixtures.dart';

/// A call with no result: the agent's process ended during it.
final _call = toolUse('toolu_old', 'Bash', {'command': 'make test'});

final _nextReply = frame({
  'type': 'stream_event',
  'event': {
    'type': 'message_start',
    'message': {'id': 'msg_2'},
  },
});

ToolCallItem _tool(Transcript t) => t.items.whereType<ToolCallItem>().first;

void main() {
  test('a message sent during a call leaves the call running', () {
    final t = Transcript(provider: 'claude')..addFrames([userPrompt('one'), _call, userPrompt('two')]);
    expect(t.runningTool, isNotNull);
    t.addFrames([toolResult('toolu_old', 'ok')]);
    expect(_tool(t).state, ToolState.done);
  });

  for (final (name, later) in <(String, String)>[('a new session', systemInit), ('the next reply', _nextReply)]) {
    test('$name shows a call with no result as cancelled', () {
      final t = Transcript(provider: 'claude')..addFrames([userPrompt('one'), _call, userPrompt('two'), later]);
      expect(t.runningTool, isNull);
      expect(_tool(t).state, ToolState.cancelled);
    });
  }

  test('a background agent keeps its running step through the next reply', () {
    final t = Transcript(provider: 'claude')
      ..addFrames([
        userPrompt('one'),
        toolUse('toolu_agent', 'Agent', {'description': 'Look', 'prompt': 'Look'}),
        frame({
          'type': 'assistant',
          'parent_tool_use_id': 'toolu_agent',
          'message': {
            'content': [
              {'type': 'tool_use', 'id': 'toolu_step', 'name': 'Bash', 'input': {}},
            ],
          },
        }),
        toolResult('toolu_agent', 'Started in the background'),
        _nextReply,
      ]);
    expect(_tool(t).steps.single.state, ToolState.running);
  });

  for (final state in ['idle', 'stopped', 'error', 'limited', 'signed_out']) {
    test('an agent that is $state is not running a call', () {
      fakeAsync((async) {
        final events = StreamController<FeedEvent?>();
        final c = FeedController(source: ({lastEventId}) => events.stream, onUnauthorized: () {})..start();
        events.add(FeedSnapshot(provider: 'claude', gen: '1', fromLine: 0, nextLine: 2, lines: [userPrompt('one'), _call], id: '1:2'));
        async.flushMicrotasks();
        expect(c.transcript!.runningTool, isNotNull);

        events.add(FeedStatus(state: state));
        async.flushMicrotasks();
        expect(c.transcript!.runningTool, isNull);
        expect(_tool(c.transcript!).state, ToolState.cancelled);
        c.dispose();
      });
    });
  }

  test('a status from before a reconnect says nothing about the new transcript', () {
    fakeAsync((async) {
      final streams = <StreamController<FeedEvent?>>[];
      final c = FeedController(
        source: ({lastEventId}) {
          streams.add(StreamController<FeedEvent?>());
          return streams.last.stream;
        },
        onUnauthorized: () {},
      )..start();
      streams.last.add(const FeedStatus(state: 'idle'));
      async.flushMicrotasks();
      streams.last.close();
      async.elapse(const Duration(minutes: 1));
      expect(streams, hasLength(2));

      // A call started while the stream was down.
      streams.last.add(FeedSnapshot(provider: 'claude', gen: '1', fromLine: 0, nextLine: 2, lines: [userPrompt('one'), _call], id: '1:2'));
      async.flushMicrotasks();

      expect(c.transcript!.runningTool, isNotNull);
      c.dispose();
    });
  });

  test('a status that came before the transcript applies to it', () {
    fakeAsync((async) {
      final events = StreamController<FeedEvent?>();
      final c = FeedController(source: ({lastEventId}) => events.stream, onUnauthorized: () {})..start();
      events
        ..add(const FeedStatus(state: 'stopped'))
        ..add(FeedSnapshot(provider: 'claude', gen: '1', fromLine: 0, nextLine: 2, lines: [userPrompt('one'), _call], id: '1:2'));
      async.flushMicrotasks();
      expect(_tool(c.transcript!).state, ToolState.cancelled);
      c.dispose();
    });
  });
}
