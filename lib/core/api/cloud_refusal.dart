/// A call to AgentMux Cloud that was refused for lack of free allowance, or
/// because free use is paused or going too fast (billing #49331, F5).
///
/// The Cloud sends the words for the person ready to show (`message`), so the
/// app keeps none of its own wording for them. It reads three answers:
///
/// * HTTP 402 `quota_exceeded`: the person's free allowance is used up.
/// * HTTP 503 `free_capacity`: free use is paused on the Cloud's side; it is
///   not about the person's allowance.
/// * HTTP 429 `slow-down`: too many starts in a day.
///
/// Fields the app does not use are not kept: in particular the app never
/// offers to buy anything, so an `add_credit_url` in a body is dropped here,
/// and the old `free_tier_limit`, `current_count` and `upgrade_url` are
/// ignored.
library;

/// Which refusal it is; the sheet words nothing differently by kind, but a
/// caller may want to tell a paused service from a used-up allowance.
enum CloudRefusalKind { allowance, capacity, slowDown }

class CloudRefusal {
  const CloudRefusal({
    required this.kind,
    required this.message,
    this.nextReset,
    this.retryAfter,
  });

  final CloudRefusalKind kind;

  /// The words for the person, as the Cloud sent them.
  final String message;

  /// When the allowance returns or the pause ends, in UTC; null when the
  /// Cloud gave no readable time.
  final DateTime? nextReset;

  /// How long to wait before trying again, when the Cloud said.
  final Duration? retryAfter;

  /// The refusal in an answer, or null when the answer is not one: another
  /// status, a body that is not the Cloud's envelope, or one with no words for
  /// the person (the app would have nothing to show).
  static CloudRefusal? fromResponse(int? status, Object? body) {
    if (body is! Map) return null;
    final kind = switch ((status, body['error'])) {
      (402, 'quota_exceeded') => CloudRefusalKind.allowance,
      (503, 'free_capacity') => CloudRefusalKind.capacity,
      (429, 'slow-down') => CloudRefusalKind.slowDown,
      _ => null,
    };
    if (kind == null) return null;
    final message = body['message'];
    if (message is! String || message.trim().isEmpty) return null;
    final reset = body['next_reset'];
    final retry = body['retry_after_seconds'];
    return CloudRefusal(
      kind: kind,
      message: message.trim(),
      nextReset: reset is String ? DateTime.tryParse(reset)?.toUtc() : null,
      retryAfter:
          retry is num && retry >= 0 ? Duration(seconds: retry.round()) : null,
    );
  }

  @override
  String toString() => 'CloudRefusal(${kind.name})';
}
