// ignore_for_file: invalid_annotation_target
import 'package:freezed_annotation/freezed_annotation.dart';

part 'injection.freezed.dart';
part 'injection.g.dart';

@freezed
class Injection with _$Injection {
  const factory Injection({
    required String id,
    @JsonKey(name: 'target_agent') required String targetAgent,
    @JsonKey(name: 'source_agent') @Default('') String sourceAgent,
    required String message,
    @Default('normal') String priority,
    @Default('pending') String status,
    @JsonKey(name: 'created_at') required String createdAt,
    // False when no agent of that name is in the sender's account.
    @JsonKey(name: 'target_in_account') bool? targetInAccount,
    // How long the message waits to be picked up.
    @JsonKey(name: 'delivery_ttl_seconds') int? deliveryTtlSeconds,
  }) = _Injection;

  factory Injection.fromJson(Map<String, dynamic> json) =>
      _$InjectionFromJson(json);

  /// Builds an [Injection] from `POST /reactive/inject`'s actual response
  /// shape — a flat object (`success`, `injection_id`, `source_agent`,
  /// `target_agent`, `priority`, `created_at`, `ttl_seconds`; see
  /// muxbus/server/src/index.ts in agentmux-cloud), not the `{id, message,
  /// status, ...}` shape [Injection.fromJson] expects. The server never
  /// echoes the message back, so it's supplied by the caller (who already
  /// has it — it's what was just sent). Do not call [Injection.fromJson]
  /// on this endpoint's response: that's the exact bug this factory fixes
  /// (DOC-001, 2026-08-03 documentation analyst — every Inject call threw
  /// because the client parsed a nonexistent nested `injection` key using
  /// a schema this endpoint never returns).
  factory Injection.fromInjectResponse(
    Map<String, dynamic> json, {
    required String message,
  }) =>
      Injection(
        id: json['injection_id'] as String,
        targetAgent: json['target_agent'] as String,
        sourceAgent: json['source_agent'] as String? ?? '',
        message: message,
        priority: json['priority'] as String? ?? 'normal',
        createdAt: json['created_at'] as String,
        targetInAccount: json['target_in_account'] as bool?,
        deliveryTtlSeconds: (json['delivery_ttl_seconds'] as num?)?.toInt(),
      );
}

extension InjectionNotice on Injection {
  /// What to tell the person once the service has taken the message. It is
  /// queued, not delivered: it says for how long, when the service did.
  String get queuedNotice {
    final kept = _keptFor(deliveryTtlSeconds);
    if (targetInAccount == false) {
      const unknown = 'No agent of that name in your account.';
      return kept == null ? unknown : '$unknown Kept $kept in case one signs in.';
    }
    return kept == null
        ? 'Queued for the agent.'
        : 'Queued. Kept $kept for the agent to pick up.';
  }
}

String? _keptFor(int? seconds) {
  if (seconds == null || seconds <= 0) return null;
  if (seconds >= 3600 && seconds % 3600 == 0) return '${seconds ~/ 3600} h';
  return '${(seconds + 59) ~/ 60} min';
}
