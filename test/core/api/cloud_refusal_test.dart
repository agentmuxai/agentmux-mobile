import 'package:agentmux_mobile/core/api/cloud_refusal.dart';
import 'package:agentmux_mobile/core/api/muxbus_client.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../auth/auth_fakes.dart';

// Bodies as AgentMux Cloud's control API builds them (example figures).
const _noneLeft = {
  'error': 'quota_exceeded',
  'service': 'workspace',
  'resource': 'workspace_hours',
  'unit': 'hours',
  'used': 10,
  'limit': 10,
  'period': '2026-12',
  'next_reset': '2027-01-01T00:00:00.000Z',
  'message':
      'You have used your free workspace time for December. It comes back on January 1.',
  'add_credit_url': null,
  'retryable': false,
  'request_id': null,
  'minutesLeft': 0,
};

const _paused = {
  'error': 'free_capacity',
  'service': 'workspace',
  'message':
      'Free workspaces are paused for today. This is on our side, not your allowance. Try again after midnight UTC.',
  'next_reset': '2026-12-09T00:00:00.000Z',
  'retry_after_seconds': 43200,
  'retryable': true,
  'request_id': null,
};

const _slowDown = {
  'error': 'slow-down',
  'service': 'workspace',
  'message':
      'You have started free workspaces 20 times today, the most that can be started in a day. Try again after midnight UTC.',
  'next_reset': '2026-12-09T00:00:00.000Z',
  'retry_after_seconds': 43200,
  'retryable': true,
  'request_id': null,
};

void main() {
  group('CloudRefusal.fromResponse', () {
    test('402 quota_exceeded: the Cloud\'s words and the reset time', () {
      final r = CloudRefusal.fromResponse(402, _noneLeft)!;
      expect(r.kind, CloudRefusalKind.allowance);
      expect(r.message, _noneLeft['message']);
      expect(r.nextReset, DateTime.utc(2027, 1, 1));
      expect(r.retryAfter, isNull);
    });

    test(
      '503 free_capacity is a pause on the Cloud\'s side, with how long to wait',
      () {
        final r = CloudRefusal.fromResponse(503, _paused)!;
        expect(r.kind, CloudRefusalKind.capacity);
        expect(r.message, _paused['message']);
        expect(r.nextReset, DateTime.utc(2026, 12, 9));
        expect(r.retryAfter, const Duration(seconds: 43200));
      },
    );

    test('429 slow-down', () {
      final r = CloudRefusal.fromResponse(429, _slowDown)!;
      expect(r.kind, CloudRefusalKind.slowDown);
      expect(r.message, _slowDown['message']);
    });

    test('the old fields and an add-credit link are not kept', () {
      final r =
          CloudRefusal.fromResponse(402, {
            ..._noneLeft,
            'add_credit_url': 'https://example.com/buy',
            'upgrade_url': 'https://example.com/upgrade',
            'free_tier_limit': 3,
            'current_count': 3,
          })!;
      // Nothing on the refusal could carry a link or a figure to sell.
      expect(r.toString(), 'CloudRefusal(allowance)');
      expect(r.message, isNot(contains('example.com')));
    });

    test('a refusal with no readable time or wait still shows its words', () {
      final r =
          CloudRefusal.fromResponse(402, {
            'error': 'quota_exceeded',
            'message': 'Words.',
            'next_reset': 'not a time',
            'retry_after_seconds': 'soon',
          })!;
      expect(r.message, 'Words.');
      expect(r.nextReset, isNull);
      expect(r.retryAfter, isNull);
    });

    test('anything that is not the Cloud\'s envelope is not a refusal', () {
      // Another status with the same error word, or the status with another error.
      expect(CloudRefusal.fromResponse(200, _noneLeft), isNull);
      expect(CloudRefusal.fromResponse(500, _paused), isNull);
      expect(
        CloudRefusal.fromResponse(402, {
          'error': 'payment_required',
          'message': 'x',
        }),
        isNull,
      );
      expect(
        CloudRefusal.fromResponse(429, {
          'error': 'quota_exceeded',
          'message': 'x',
        }),
        isNull,
      );
      // No words for the person: the app has nothing to show.
      expect(
        CloudRefusal.fromResponse(402, {'error': 'quota_exceeded'}),
        isNull,
      );
      expect(
        CloudRefusal.fromResponse(402, {
          'error': 'quota_exceeded',
          'message': '  ',
        }),
        isNull,
      );
      // Not a JSON object, or no answer at all.
      expect(CloudRefusal.fromResponse(402, 'quota_exceeded'), isNull);
      expect(CloudRefusal.fromResponse(402, null), isNull);
      expect(CloudRefusal.fromResponse(null, _noneLeft), isNull);
    });
  });

  group('MuxbusClient tells of a refusal', () {
    MuxbusClient client(RouteAdapter adapter, List<CloudRefusal> seen) =>
        MuxbusClient(
          FakeAuthRepository(signedIn: true),
          httpClientAdapter: adapter,
          onRefusal: seen.add,
        );

    test(
      'a refused call reports the refusal and still fails for its caller',
      () async {
        final seen = <CloudRefusal>[];
        final adapter = RouteAdapter({
          '/api/agents': const FakeAnswer(402, _noneLeft),
        });
        await expectLater(
          client(adapter, seen).getAgents(),
          throwsA(
            isA<DioException>().having(
              (e) => e.response?.statusCode,
              'status',
              402,
            ),
          ),
        );
        expect(seen, hasLength(1));
        expect(seen.single.kind, CloudRefusalKind.allowance);
        expect(seen.single.message, _noneLeft['message']);
      },
    );

    test('503 free_capacity and 429 slow-down are reported too', () async {
      final seen = <CloudRefusal>[];
      final paused = RouteAdapter({
        '/api/agents': const FakeAnswer(503, _paused),
      });
      await expectLater(
        client(paused, seen).getAgents(),
        throwsA(isA<DioException>()),
      );
      final slow = RouteAdapter({
        '/api/agents': const FakeAnswer(429, _slowDown),
      });
      await expectLater(
        client(slow, seen).getAgents(),
        throwsA(isA<DioException>()),
      );
      expect(seen.map((r) => r.kind), [
        CloudRefusalKind.capacity,
        CloudRefusalKind.slowDown,
      ]);
    });

    test('other failures are not reported as refusals', () async {
      final seen = <CloudRefusal>[];
      for (final status in [400, 403, 404, 500, 503]) {
        final adapter = RouteAdapter({
          '/api/agents': FakeAnswer(status, const {
            'error': 'other',
            'message': 'x',
          }),
        });
        await expectLater(
          client(adapter, seen).getAgents(),
          throwsA(isA<DioException>()),
        );
      }
      expect(seen, isEmpty);
    });
  });
}
