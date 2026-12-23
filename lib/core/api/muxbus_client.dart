import 'dart:async';
import 'dart:io' show HttpDate, HttpException;

import 'package:clock/clock.dart';
import 'package:dio/dio.dart';
import 'package:mutex/mutex.dart';

import '../auth/auth_repository.dart';
import '../fleet/cloud_instances.dart';
import '../models/agent.dart';
import '../models/injection.dart';
import '../models/message.dart';
import '../models/usage.dart';
import '../push/push_api.dart';
import '../push/push_models.dart';
import 'cloud_refusal.dart';
import 'muxbus_api_base.dart';

const _apiBase = muxbusApiBase;

/// How `DELETE /api/account` ended.
enum DeleteAccountOutcome {
  /// The account and what it stored are gone (also: it already was).
  deleted,

  /// The account is locked and still being removed; the service finishes it.
  deleting,

  /// The token is no longer valid: the person is signed out already.
  signedOut,

  /// The service refused (a desktop agent's token, or a disabled account).
  refused,

  /// It failed partway or could not be reached; trying again is safe.
  failed,
}

class MuxbusClient implements PushApi {
  /// [httpClientAdapter] replaces the network in tests. [onRefusal] is told of
  /// every call the Cloud refuses for lack of free allowance (see
  /// [CloudRefusal]), so the app can say so to the person; the call still
  /// fails for its caller as before.
  MuxbusClient(
    this._auth, {
    HttpClientAdapter? httpClientAdapter,
    void Function(CloudRefusal refusal)? onRefusal,
  }) {
    _dio = Dio(BaseOptions(
      baseUrl: _apiBase,
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 20),
    ));
    if (httpClientAdapter != null) _dio.httpClientAdapter = httpClientAdapter;
    _dio.interceptors.add(_AuthInterceptor(_auth, _dio, _refreshMutex));
    if (onRefusal != null) _dio.interceptors.add(_RefusalInterceptor(onRefusal));
  }

  final AuthRepository _auth;
  final _refreshMutex = Mutex();
  late final Dio _dio;

  // ── Agents ───────────────────────────────────────────────────────────────

  Future<List<Agent>> getAgents() async {
    final res = await _dio.get<Map<String, dynamic>>('/api/agents');
    final list = (res.data!['agents'] as List).cast<Map<String, dynamic>>();
    return list.map(Agent.fromJson).toList();
  }

  // ── Installs (cloud host list) ───────────────────────────────────────────

  /// This account's AgentMux installs, for the host tree (`GET /wan-instances`,
  /// `SPEC_FLEET_HOST_TAGS_AND_CLOUD_HOSTS_2026_10_06.md` section 5). Throws
  /// [CloudInstancesUnsupported] when the relay predates the route (404).
  Future<List<CloudInstance>> getInstances() async {
    try {
      final res = await _dio.get<Object>('/wan-instances');
      return CloudInstance.parseList(
        res.data,
        relayNow: _relayDate(res.headers.value('date')),
        fetchedAt: clock.now(),
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        throw const CloudInstancesUnsupported();
      }
      rethrow;
    }
  }

  /// The relay's clock from an HTTP `Date` header; null when absent or
  /// unreadable.
  static DateTime? _relayDate(String? header) {
    if (header == null) return null;
    try {
      return HttpDate.parse(header);
    } on FormatException {
      return null;
    } on HttpException {
      return null;
    }
  }

  // ── Messages ─────────────────────────────────────────────────────────────

  /// [agentId]'s mailbox. Reading never marks messages read unless
  /// [markAsRead] is set: the agent consumes its own mailbox, and a viewer
  /// looking at it must not use its unread messages up.
  Future<List<Message>> getMessages(
    String agentId, {
    bool unreadOnly = false,
    int limit = 50,
    bool markAsRead = false,
  }) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/messages',
      queryParameters: {
        'unread_only': unreadOnly,
        'limit': limit,
        'mark_as_read': markAsRead,
      },
      options: Options(headers: {'x-agent-id': agentId}),
    );
    final list = (res.data!['messages'] as List).cast<Map<String, dynamic>>();
    return list.map(Message.fromJson).toList();
  }

  // ── Injections ───────────────────────────────────────────────────────────

  Future<Injection> postInjection({
    required String targetAgent,
    required String message,
    required String priority,
    required String sourceAgentId,
    required String idempotencyKey,
  }) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/reactive/inject',
      data: {
        'target_agent': targetAgent,
        'message': message,
        'priority': priority,
        // The same key on a retry: a message whose first answer was lost is
        // not stored twice.
        'idempotency_key': idempotencyKey,
      },
      options: Options(headers: {'x-agent-id': sourceAgentId}),
    );
    // The response is a flat object with no "injection" key (see
    // Injection.fromInjectResponse's doc comment) — passing `message` back
    // in since the server doesn't echo it.
    return Injection.fromInjectResponse(res.data!, message: message);
  }

  // ── Usage & billing ───────────────────────────────────────────────────────

  Future<UsageSummary> getUsage() async {
    final usageRes = await _dio.get<Map<String, dynamic>>('/usage/current');
    final tierRes = await _dio.get<Map<String, dynamic>>('/billing/tier');

    return UsageSummary(
      quotas: UsageSummary.parseQuotas(usageRes.data!),
      tier: tierRes.data!['billing_tier'] as String? ?? 'free',
    );
  }

  // ── Push notifications ───────────────────────────────────────────────────

  @override
  Future<void> registerDevice(PushRegistration registration) async {
    await _dio.post<Object?>('/push/devices', data: registration.toJson());
  }

  @override
  Future<void> deleteDevice(String deviceId) async {
    await _dio.delete<Object?>('/push/devices/${Uri.encodeComponent(deviceId)}');
  }

  @override
  Future<void> setDeviceEnabled(String deviceId, bool enabled) async {
    await _dio.patch<Object?>(
      '/push/devices/${Uri.encodeComponent(deviceId)}',
      data: {'enabled': enabled},
    );
  }

  @override
  Future<List<PushDeviceInfo>> listDevices() async {
    final res = await _dio.get<Map<String, dynamic>>('/push/devices');
    final list = (res.data!['devices'] as List).cast<Map<String, dynamic>>();
    return list.map(PushDeviceInfo.fromJson).toList();
  }

  @override
  Future<PushPrefs> getPrefs() async {
    final res = await _dio.get<Map<String, dynamic>>('/push/prefs');
    return PushPrefs.fromJson(res.data!);
  }

  @override
  Future<PushPrefs> putPrefs(PushPrefs prefs) async {
    final res = await _dio.put<Map<String, dynamic>>('/push/prefs', data: prefs.toJson());
    return PushPrefs.fromJson(res.data!);
  }

  @override
  Future<InboxPage> getInbox(String deviceId, {String? before, int limit = 30}) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/push/inbox',
      queryParameters: {
        'device_id': deviceId,
        'limit': limit,
        if (before != null) 'before': before,
      },
    );
    final items = <InboxItem>[];
    for (final raw in (res.data!['items'] as List).cast<Map<String, dynamic>>()) {
      // A row this app cannot read is left out, not a reason to show nothing.
      try {
        items.add(InboxItem.fromJson(raw));
      } catch (_) {}
    }
    return InboxPage(items, res.data!['cursor'] as String?);
  }

  @override
  Future<void> deleteInboxItem(String deviceId, String id) async {
    await _dio.delete<Object?>(
      '/push/inbox/${Uri.encodeComponent(id)}',
      queryParameters: {'device_id': deviceId},
    );
  }

  @override
  Future<int> clearInbox(String deviceId) async {
    final res = await _dio.delete<Map<String, dynamic>>(
      '/push/inbox',
      queryParameters: {'device_id': deviceId},
    );
    return (res.data?['removed'] as num?)?.toInt() ?? 0;
  }

  // ── Account ──────────────────────────────────────────────────────────────

  /// How many cloud workspaces deleting the account would remove
  /// (`GET /api/account/deletion`), for the question asked first. Null when
  /// the number cannot be read; 0 from a service without that route (404),
  /// whose deletion removes none.
  Future<int?> accountWorkspaces() async {
    try {
      final res = await _dio.get<Object?>('/api/account/deletion');
      final data = res.data;
      final count = data is Map ? data['workspaces'] : null;
      return count is int && count >= 0 ? count : null;
    } on DioException catch (e) {
      return e.response?.statusCode == 404 ? 0 : null;
    } catch (_) {
      return null;
    }
  }

  /// Deletes the signed-in account and what it stored (`DELETE /api/account`).
  /// The caller clears the local session on [DeleteAccountOutcome.deleted],
  /// [DeleteAccountOutcome.deleting] and [DeleteAccountOutcome.signedOut].
  Future<DeleteAccountOutcome> deleteAccount() async {
    // The token is made here, so that "could not refresh it" is told apart from
    // "the service says the session is gone": the first must not end the
    // session, the account still exists.
    final String token;
    try {
      token = await _auth.getValidAccessToken();
    } on DioException catch (e) {
      // Only a definite refusal of the refresh token ends the session; no
      // answer, a 5xx or a 429 leaves the account, and the session, alone.
      final status = e.response?.statusCode;
      return status == 400 || status == 401
          ? DeleteAccountOutcome.signedOut
          : DeleteAccountOutcome.failed;
    } on AuthNetworkError {
      return DeleteAccountOutcome.failed;
    } on AuthUnavailable {
      return DeleteAccountOutcome.failed;
    } on AuthException {
      // No session, or no refresh token: nothing left to delete with.
      return DeleteAccountOutcome.signedOut;
    } catch (_) {
      return DeleteAccountOutcome.failed;
    }
    try {
      final res = await _dio.delete<Object?>(
        '/api/account',
        options: Options(
          headers: {'Authorization': 'Bearer $token'},
          extra: {'noRefresh': true},
        ),
      );
      // 202: accepted and not finished. Only a 200 says it is all gone.
      return res.statusCode == 202
          ? DeleteAccountOutcome.deleting
          : DeleteAccountOutcome.deleted;
    } on DioException catch (e) {
      return switch (e.response?.statusCode) {
        401 => DeleteAccountOutcome.signedOut,
        403 => DeleteAccountOutcome.refused,
        _ => DeleteAccountOutcome.failed,
      };
    }
  }
}

// ── Free-allowance refusals ──────────────────────────────────────────────────

/// Passes a Cloud refusal for lack of free allowance to [_onRefusal], then lets
/// the error go on to the caller unchanged.
class _RefusalInterceptor extends Interceptor {
  _RefusalInterceptor(this._onRefusal);

  final void Function(CloudRefusal refusal) _onRefusal;

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final res = err.response;
    final refusal = CloudRefusal.fromResponse(res?.statusCode, res?.data);
    if (refusal != null) _onRefusal(refusal);
    handler.next(err);
  }
}

// ── Auth + refresh interceptor ────────────────────────────────────────────────

class _AuthInterceptor extends Interceptor {
  _AuthInterceptor(this._auth, this._dio, this._mutex);

  final AuthRepository _auth;
  final Dio _dio;
  final Mutex _mutex;

  // "One future" pattern — all concurrent 401s wait on the same refresh.
  Completer<String>? _refreshing;

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    try {
      final token = await _auth.getValidAccessToken();
      options.headers['Authorization'] = 'Bearer $token';
    } catch (_) {
      // No token yet — let the request proceed; server will 401.
    }
    handler.next(options);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    // A request that must see its own answer (`noRefresh`), and one already
    // retried with a fresh token, are not retried.
    if (err.response?.statusCode != 401 ||
        err.requestOptions.extra['noRefresh'] == true ||
        err.requestOptions.extra['retriedAfterRefresh'] == true) {
      return handler.next(err);
    }

    String newToken;
    if (_refreshing != null) {
      // Another request already kicked off a refresh — wait for it.
      try {
        newToken = await _refreshing!.future;
      } catch (e) {
        return handler.reject(err);
      }
    } else {
      final completer = Completer<String>();
      _refreshing = completer;
      try {
        newToken = await _mutex.protect(() => _auth.refreshTokens());
        completer.complete(newToken);
      } catch (e) {
        completer.completeError(e);
        _refreshing = null;
        return handler.reject(err);
      } finally {
        _refreshing = null;
      }
    }

    // Retry original request with new token.
    err.requestOptions.headers['Authorization'] = 'Bearer $newToken';
    err.requestOptions.extra['retriedAfterRefresh'] = true;
    try {
      final retried = await _dio.fetch(err.requestOptions);
      handler.resolve(retried);
    } catch (e) {
      // The retry's own failure, not the first 401 it replaces.
      handler.reject(e is DioException ? e : err);
    }
  }
}
