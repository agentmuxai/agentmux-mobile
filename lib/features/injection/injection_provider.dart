import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_provider.dart';
import '../../core/api/cloud_refusal.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/models/injection.dart';

class InjectionState {
  const InjectionState({
    this.message = '',
    this.priority = 'normal',
    this.submitting = false,
    this.error,
    this.sent,
  });

  final String message;
  final String priority;
  final bool submitting;
  final String? error;
  final Injection? sent;

  InjectionState copyWith({
    String? message,
    String? priority,
    bool? submitting,
    String? error,
    Injection? sent,
  }) =>
      InjectionState(
        message: message ?? this.message,
        priority: priority ?? this.priority,
        submitting: submitting ?? this.submitting,
        error: error, // null when omitted — clears on setMessage/setPriority (intentional UX)
        sent: sent ?? this.sent,
      );
}

/// The message to one agent as one sign-in writes it (`session` is
/// `sessionProvider`).
typedef InjectionKey = ({int session, String targetAgent});

/// One send sheet's state. It goes when the sheet closes, so the next one
/// starts empty, unless a send is on its way or did not go: that text stays,
/// with its key, until it has been sent.
class InjectionNotifier
    extends AutoDisposeFamilyNotifier<InjectionState, InjectionKey> {
  /// The key of the message being tried, and the text and priority it is for.
  String? _key;
  (String, String)? _keyFor;

  /// Holds this state while there is a send that has not gone.
  KeepAliveLink? _unsent;

  String _keyOf(String message, String priority) {
    if (_keyFor != (message, priority)) {
      _keyFor = (message, priority);
      final random = Random.secure();
      _key = [
        for (var i = 0; i < 16; i++)
          random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ].join();
    }
    return _key!;
  }

  @override
  InjectionState build(InjectionKey key) => const InjectionState();

  void setMessage(String v) => state = state.copyWith(message: v);
  void setPriority(String v) => state = state.copyWith(priority: v);

  Future<void> submit() async {
    final msg = state.message.trim();
    if (msg.isEmpty) return;

    state = state.copyWith(submitting: true, error: null);
    // A send outlives a sheet closed while it is on its way, and one that
    // fails keeps its text for the next sheet.
    _unsent ??= ref.keepAlive();

    try {
      final auth = ref.read(authRepositoryProvider);
      final sub = await auth.getUserSub() ?? 'mobile';
      final sourceId = 'mobile:$sub';

      final priority = state.priority;
      final injection = await ref.read(muxbusClientProvider).postInjection(
            targetAgent: arg.targetAgent,
            message: msg,
            priority: priority,
            sourceAgentId: sourceId,
            idempotencyKey: _keyOf(msg, priority),
          );
      _keyFor = null;
      state = state.copyWith(submitting: false, sent: injection, message: '');
      _unsent?.close();
      _unsent = null;
    } on DioException catch (e) {
      // A refusal for lack of allowance comes with its own words.
      final refusal = CloudRefusal.fromResponse(
        e.response?.statusCode,
        e.response?.data,
      );
      state = state.copyWith(
        submitting: false,
        error: refusal?.message ?? e.message ?? e.toString(),
      );
    } catch (e) {
      state = state.copyWith(submitting: false, error: e.toString());
    }
  }
}

final injectionProvider = NotifierProvider.autoDispose
    .family<InjectionNotifier, InjectionState, InjectionKey>(
  InjectionNotifier.new,
);
