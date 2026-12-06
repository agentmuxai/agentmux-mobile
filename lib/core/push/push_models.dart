import 'dart:convert';
import 'dart:typed_data';

import 'push_seal.dart';

/// What the person controls about notifications, kept for the whole account
/// (every phone). Times are `HH:MM`, 24-hour, in [QuietHours.tz].
class PushPrefs {
  const PushPrefs({
    this.enabled = true,
    this.urgentBreaksQuiet = false,
    this.quiet,
    this.mutedAgents = const [],
    this.extra = const {},
  });

  /// The fields this app edits. Every other field the service holds (and any it
  /// adds later) is kept in [extra] and sent back unchanged, because a write
  /// replaces the whole set.
  static const _known = {'enabled', 'urgent_breaks_quiet', 'quiet', 'muted_agents'};

  factory PushPrefs.fromJson(Map<String, dynamic> json) {
    final quiet = json['quiet'];
    final muted = json['muted_agents'];
    return PushPrefs(
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      urgentBreaksQuiet: json['urgent_breaks_quiet'] == true,
      quiet: quiet is Map<String, dynamic> ? QuietHours.fromJson(quiet) : null,
      mutedAgents: muted is List ? muted.whereType<String>().toList() : const [],
      extra: {
        for (final e in json.entries)
          if (!_known.contains(e.key)) e.key: e.value,
      },
    );
  }

  final bool enabled;
  final bool urgentBreaksQuiet;
  final QuietHours? quiet;
  final List<String> mutedAgents;

  /// Fields of the service's preferences this app does not edit.
  final Map<String, dynamic> extra;

  PushPrefs copyWith({
    bool? enabled,
    bool? urgentBreaksQuiet,
    QuietHours? quiet,
    bool clearQuiet = false,
    List<String>? mutedAgents,
  }) =>
      PushPrefs(
        enabled: enabled ?? this.enabled,
        urgentBreaksQuiet: urgentBreaksQuiet ?? this.urgentBreaksQuiet,
        quiet: clearQuiet ? null : (quiet ?? this.quiet),
        mutedAgents: mutedAgents ?? this.mutedAgents,
        extra: extra,
      );

  /// The body of a replacement of the whole preferences: the fields this app
  /// edits, over everything else as it was read.
  Map<String, dynamic> toJson() => {
        ...extra,
        'enabled': enabled,
        'urgent_breaks_quiet': urgentBreaksQuiet,
        'quiet': quiet?.toJson(),
        'muted_agents': mutedAgents,
      };

  @override
  bool operator ==(Object other) =>
      other is PushPrefs &&
      other.enabled == enabled &&
      other.urgentBreaksQuiet == urgentBreaksQuiet &&
      other.quiet == quiet &&
      _listEq(other.mutedAgents, mutedAgents) &&
      jsonEncode(other.extra) == jsonEncode(extra);

  @override
  int get hashCode => Object.hash(
        enabled,
        urgentBreaksQuiet,
        quiet,
        Object.hashAll(mutedAgents),
        jsonEncode(extra),
      );
}

bool _listEq(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class QuietHours {
  const QuietHours({required this.start, required this.end, required this.tz});

  factory QuietHours.fromJson(Map<String, dynamic> json) => QuietHours(
        start: json['start'] as String? ?? '22:00',
        end: json['end'] as String? ?? '07:00',
        tz: json['tz'] as String? ?? 'UTC',
      );

  final String start;
  final String end;
  final String tz;

  QuietHours copyWith({String? start, String? end, String? tz}) =>
      QuietHours(start: start ?? this.start, end: end ?? this.end, tz: tz ?? this.tz);

  Map<String, dynamic> toJson() => {'start': start, 'end': end, 'tz': tz};

  @override
  bool operator ==(Object other) =>
      other is QuietHours && other.start == start && other.end == end && other.tz == tz;

  @override
  int get hashCode => Object.hash(start, end, tz);
}

/// One of the person's phones, as the service lists it (never with its token).
class PushDeviceInfo {
  const PushDeviceInfo({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.enabled,
  });

  factory PushDeviceInfo.fromJson(Map<String, dynamic> json) => PushDeviceInfo(
        deviceId: json['device_id'] as String,
        name: json['name'] as String? ?? '',
        platform: json['platform'] as String? ?? '',
        enabled: json['enabled'] != false,
      );

  final String deviceId;
  final String name;
  final String platform;
  final bool enabled;
}

/// What a phone sends to register itself.
class PushRegistration {
  const PushRegistration({
    required this.deviceId,
    required this.platform,
    required this.token,
    required this.apnsEnv,
    required this.pushPublic,
    required this.signPublic,
    required this.name,
    required this.appVersion,
  });

  final String deviceId;

  /// `ios` or `android`.
  final String platform;
  final String token;

  /// `sandbox` or `production` on iOS; null on Android.
  final String? apnsEnv;

  /// The 65-byte point notes are sealed to, and the one replies are signed with.
  final Uint8List pushPublic;
  final Uint8List signPublic;
  final String name;
  final String appVersion;

  Map<String, dynamic> toJson() => {
        'device_id': deviceId,
        'platform': platform,
        'token': token,
        if (apnsEnv != null) 'apns_env': apnsEnv,
        'push_pub': base64.encode(pushPublic),
        'sign_pub': base64.encode(signPublic),
        'name': name,
        'app_version': appVersion,
      };
}

/// How a note stands: handed to Apple or Google, kept in the history only, or
/// not accepted.
enum PushItemState { sent, held, failed }

/// One row of the history, as stored: the sealed note and what is known about
/// it without opening it. [from] is checked by the
/// service and is what the screen shows; the note's own text never names the
/// sender.
class InboxItem {
  const InboxItem({
    required this.id,
    required this.at,
    required this.agentId,
    required this.from,
    required this.kind,
    required this.priority,
    required this.state,
    required this.heldReason,
    required this.sealed,
  });

  factory InboxItem.fromJson(Map<String, dynamic> json) => InboxItem(
        id: json['id'] as String,
        at: DateTime.fromMillisecondsSinceEpoch((json['at'] as num).toInt()),
        agentId: json['agent_id'] as String? ?? '',
        from: json['from'] as String? ?? '',
        kind: json['kind'] as String? ?? 'info',
        priority: json['priority'] as String? ?? 'normal',
        state: switch (json['state']) {
          'held' => PushItemState.held,
          'failed' => PushItemState.failed,
          _ => PushItemState.sent,
        },
        heldReason: json['held_reason'] as String?,
        sealed: SealedBlob.fromJson(json['blob'] as Map<String, dynamic>),
      );

  final String id;
  final DateTime at;
  final String agentId;
  final String from;
  final String kind;
  final String priority;
  final PushItemState state;
  final String? heldReason;
  final SealedBlob sealed;
}

class InboxPage {
  const InboxPage(this.items, this.cursor);
  final List<InboxItem> items;

  /// Pass back to get the next, older, page; null when there is none.
  final String? cursor;
}

/// The words of a note, once opened. Plain text only.
class PushNote {
  const PushNote({required this.title, required this.body});

  /// Reads the opened plaintext. Anything missing is empty: a note that cannot
  /// be read is shown as such, never guessed at.
  factory PushNote.fromPlaintext(Uint8List plaintext) {
    final json = jsonDecode(utf8.decode(plaintext));
    if (json is! Map<String, dynamic>) throw const FormatException('not a note');
    String text(Object? v, int max) {
      final s = v is String ? v : '';
      return s.length > max ? s.substring(0, max) : s;
    }

    return PushNote(title: text(json['title'], 120), body: text(json['body'], 1000));
  }

  final String title;
  final String body;
}

/// The words the screen gives a held or failed note.
String heldLabel(InboxItem item) {
  if (item.state == PushItemState.failed) return 'Not delivered';
  if (item.state != PushItemState.held) return '';
  return switch (item.heldReason) {
    'muted' => 'Held back: agent muted',
    'quiet_hours' => 'Held back: quiet hours',
    'off' => 'Held back: notifications off',
    'device_off' => 'Held back: off on this phone',
    'info_priority' => 'History only',
    _ => 'Held back',
  };
}
