import 'dart:convert';

import 'registry.dart';

/// This app's parser of `agentmux://` deep links. The desktop app (TypeScript)
/// and its server (Rust) read the same grammar from the same registry and run
/// the same conformance file (`assets/deeplinks/conformance.json`); this is the
/// third parser, written from them, and `test/core/deeplinks/parse_test.dart`
/// runs that file. A change in the grammar is a change here.
///
/// The order of the checks is part of the contract, so every side gives the
/// same reason for the same link:
/// 1. length, then the scheme;
/// 2. the shape: view, segments, query and anchor, no empty part;
/// 3. each part, left to right: its characters, its percent-encoding (decoded
///    once), control characters, its one written form;
/// 4. the view (an alias is rewritten first), its build, the place, `host`,
///    the parameters, the anchor.

const deepLinkScheme = 'agentmux://';

/// The parameter every link may take, last: the computer its place is on.
const deepLinkHostParam = 'host';

/// A link read: its view, the place it matched, the values of the place's
/// variables, its parameters and anchor. Values are `String` or `int`.
class ParsedDeepLink {
  const ParsedDeepLink({
    required this.view,
    required this.place,
    required this.values,
    required this.params,
    required this.anchor,
    required this.canonical,
    this.host,
  });

  final String view;

  /// The place's id, or null for the view as it is.
  final String? place;
  final Map<String, Object> values;
  final Map<String, Object> params;
  final String? anchor;

  /// The computer the place is on (`host=machine[/channel]`), when named.
  final String? host;

  /// The link's one written form: what copying it gives.
  final String canonical;
}

sealed class DeepLinkParse {
  const DeepLinkParse();
}

class DeepLinkRead extends DeepLinkParse {
  const DeepLinkRead(this.link);
  final ParsedDeepLink link;
}

class DeepLinkRefusal extends DeepLinkParse {
  const DeepLinkRefusal(this.code, this.reason);

  /// One of the registry's error codes (`too_long`, `unknown_view`, ...).
  final String code;

  /// The registry's sentence for [code].
  final String reason;
}

class _Refusal implements Exception {
  const _Refusal(this.code);
  final String code;
}

Never _refuse(String code) => throw _Refusal(code);

final _unreserved = RegExp(r'^[A-Za-z0-9\-._~]$');
final _pct = RegExp(r'%[0-9A-Fa-f]{2}');
final _hex2 = RegExp(r'^[0-9A-Fa-f]{2}$');

/// C0 and C1 controls, DEL, the bidirectional marks, embeddings, overrides and
/// isolates, zero-width characters.
final _control = RegExp(
  r'[\u0000-\u001f\u007f-\u009f\u061c\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufeff]',
  unicode: true,
);
final _id = RegExp(r'^[a-z0-9][a-z0-9._-]{0,127}$');
final _slug = RegExp(r'^[a-z0-9][a-z0-9-]{0,23}$');
final _int = RegExp(r'^(0|[1-9][0-9]{0,9})$');
final _leadingZero = RegExp(r'^0[0-9]+$');
final _opaque = RegExp(r'^e_[a-z0-9]{8,32}$');
final _paramKey = RegExp(r'^[a-z][a-z0-9_]{0,31}$');
final _host = RegExp(
  r'^[a-z0-9][a-z0-9._-]{0,62}(/[a-z0-9][a-z0-9._-]{0,62})?$',
);
final _ipv4Like = RegExp(r'^[0-9.]+(/|$)');
final _package = RegExp(r'^[a-z0-9][a-z0-9-]*\.[a-z0-9][a-z0-9-]*$');
final _aliasVar = RegExp(r'^\{\w+\}$');
final _driveAbs = RegExp(r'^[A-Za-z]:/');

/// Windows device names, which open a device whatever folder or extension they
/// are written with.
final _device = RegExp(
  r'^(con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³]|conin\$|conout\$)$',
  caseSensitive: false,
  unicode: true,
);

/// The one percent-encoding of [text]: unreserved characters as they are,
/// every other byte as `%HH`, upper case.
String encodeDeepLinkPart(String text) {
  final out = StringBuffer();
  for (final byte in utf8.encode(text)) {
    final ch = String.fromCharCode(byte);
    if (byte < 0x80 && _unreserved.hasMatch(ch)) {
      out.write(ch);
    } else {
      out.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
  }
  return out.toString();
}

/// [raw] decoded once, with every check of step 3.
String _decodePart(String raw) {
  final bytes = <int>[];
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (ch == '%') {
      final end = i + 3 > raw.length ? raw.length : i + 3;
      final hex = raw.substring(i + 1, end);
      if (!_hex2.hasMatch(hex)) _refuse('bad_encoding');
      bytes.add(int.parse(hex, radix: 16));
      i += 2;
    } else if (_unreserved.hasMatch(ch)) {
      bytes.add(ch.codeUnitAt(0));
    } else {
      _refuse('bad_syntax');
    }
  }
  String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    _refuse('bad_encoding');
  }
  // Dart's decoder drops a leading byte-order mark; the other parsers keep it
  // as a character, which is refused below, so keep it here too.
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    text = String.fromCharCode(0xFEFF) + text;
  }
  if (_pct.hasMatch(text)) _refuse('double_encoded');
  if (_control.hasMatch(text)) _refuse('control_char');
  if (encodeDeepLinkPart(text) != raw) _refuse('not_canonical');
  return text;
}

/// Why [path] may not be opened by a link, as a structural check every side
/// makes the same way, or null. The desktop applies the rest (what the caller
/// may read, where a symbolic link leads) when it opens the link.
String? deepLinkPathProblem(String path) {
  if (path.contains(r'\')) return 'bad_path';
  final String rest;
  if (_driveAbs.hasMatch(path)) {
    rest = path.substring(3);
  } else if (path.startsWith('/') && !path.startsWith('//')) {
    rest = path.substring(1);
  } else {
    return 'bad_path'; // relative, a drive-relative `C:x`, or a UNC `//server`
  }
  if (rest.isEmpty) return null;
  for (final seg in rest.split('/')) {
    if (seg.isEmpty || seg == '.' || seg == '..') return 'bad_path';
    if (seg.contains(':')) {
      return 'bad_path'; // a data stream, or a second drive
    }
    if (seg.endsWith('.') || seg.endsWith(' ')) return 'bad_path';
    if (_device.hasMatch(seg.split('.').first)) return 'bad_path';
  }
  return null;
}

bool _nameProblem(String name) =>
    name.runes.length > 255 ||
    name == '.' ||
    name == '..' ||
    name.contains(RegExp(r'[/\\:]')) ||
    _device.hasMatch(name.split('.').first) ||
    name.endsWith(' ') ||
    name.endsWith('.');

/// [text] read as a value of [spec]'s kind. An enum value that isn't one is the
/// caller's to name (place or value).
Object _typedValue(DeepLinkTyped spec, String text, String enumMiss) {
  switch (spec.kind) {
    case 'enum':
      final ids = spec.valueIds!;
      if (ids.contains(text)) return text;
      return _refuse(
        ids.contains(text.toLowerCase()) ? 'not_canonical' : enumMiss,
      );
    case 'id':
      if (_id.hasMatch(text)) return text;
      return _refuse(
        _id.hasMatch(text.toLowerCase()) ? 'not_canonical' : 'bad_value',
      );
    case 'slug':
      if (_slug.hasMatch(text)) return text;
      return _refuse(
        _slug.hasMatch(text.toLowerCase()) ? 'not_canonical' : 'bad_value',
      );
    case 'int':
      if (!_int.hasMatch(text)) {
        return _refuse(
          _leadingZero.hasMatch(text) ? 'not_canonical' : 'bad_value',
        );
      }
      final n = int.parse(text);
      if (n < (spec.min ?? 0) || n > (spec.max ?? 2147483647)) {
        _refuse('bad_value');
      }
      return n;
    case 'opaque':
      return _opaque.hasMatch(text) ? text : _refuse('bad_value');
    case 'path':
      return deepLinkPathProblem(text) != null ? _refuse('bad_path') : text;
    case 'name':
      return _nameProblem(text) ? _refuse('bad_value') : text;
  }
  return _refuse('bad_value'); // a kind this app does not know
}

class _Plain implements DeepLinkTyped {
  const _Plain(this.kind);
  @override
  final String kind;
  @override
  List<String>? get valueIds => null;
  @override
  int? get min => null;
  @override
  int? get max => null;
}

class _Shape {
  _Shape(this.head, this.segments, this.params, this.anchor);
  final String head;
  final List<String> segments;
  final List<(String, String)> params;
  final String? anchor;
}

/// Step 2 and 3: the link cut into its parts, each decoded once.
_Shape _shapeOf(String link, DeepLinkRegistry reg) {
  if (utf8.encode(link).length > reg.maxBytes) _refuse('too_long');
  if (!link.startsWith(deepLinkScheme)) _refuse('not_agentmux');
  var rest = link.substring(deepLinkScheme.length);
  String? anchorRaw;
  final hash = rest.indexOf('#');
  if (hash >= 0) {
    anchorRaw = rest.substring(hash + 1);
    rest = rest.substring(0, hash);
    if (anchorRaw.isEmpty || anchorRaw.contains('#')) _refuse('bad_syntax');
  }
  String? queryRaw;
  final qm = rest.indexOf('?');
  if (qm >= 0) {
    queryRaw = rest.substring(qm + 1);
    rest = rest.substring(0, qm);
    if (queryRaw.isEmpty || queryRaw.contains('?')) _refuse('bad_syntax');
  }
  final rawSegments = rest.split('/');
  if (rawSegments.any((s) => s.isEmpty)) _refuse('bad_syntax');
  final rawParams = <(String, String)>[];
  if (queryRaw != null) {
    for (final piece in queryRaw.split('&')) {
      final eq = piece.indexOf('=');
      if (piece.isEmpty || eq < 0) _refuse('bad_syntax');
      rawParams.add((piece.substring(0, eq), piece.substring(eq + 1)));
    }
  }
  final decoded = rawSegments.map(_decodePart).toList();
  final params = <(String, String)>[];
  for (final (k, v) in rawParams) {
    if (!_paramKey.hasMatch(k)) {
      _refuse(
        _paramKey.hasMatch(k.toLowerCase()) ? 'not_canonical' : 'bad_syntax',
      );
    }
    if (v.isEmpty) _refuse('empty_param');
    params.add((k, _decodePart(v)));
  }
  final anchor = anchorRaw == null ? null : _decodePart(anchorRaw);
  return _Shape(decoded.first, decoded.sublist(1), params, anchor);
}

/// An alias rewritten to the form it stands for.
_Shape _unalias(_Shape shape, DeepLinkRegistry reg) {
  for (final alias in reg.aliases) {
    final parts = [shape.head, ...shape.segments];
    if (alias.from.length != parts.length || alias.from[0] != parts[0]) {
      continue;
    }
    final bound = <String, String>{};
    var fits = true;
    for (var i = 0; i < alias.from.length; i++) {
      final f = alias.from[i];
      if (_aliasVar.hasMatch(f)) {
        bound[f] = parts[i];
      } else if (f != parts[i]) {
        fits = false;
        break;
      }
    }
    if (!fits) continue;
    final to = alias.to.map((t) => bound[t] ?? t).toList();
    return _Shape(to.first, to.sublist(1), shape.params, shape.anchor);
  }
  return shape;
}

(DeepLinkView, String?) _findView(String head, DeepLinkRegistry reg) {
  for (final v in reg.views) {
    if (!v.prefix && v.id == head) return (v, null);
  }
  for (final v in reg.views.where((x) => x.prefix)) {
    final lead = '${v.id}.';
    if (head.startsWith(lead) &&
        _package.hasMatch(head.substring(lead.length))) {
      return (v, head.substring(lead.length));
    }
  }
  if (head != head.toLowerCase() &&
      reg.views.any((v) => v.id == head.toLowerCase())) {
    _refuse('not_canonical');
  }
  return _refuse('unknown_view');
}

/// The place [segments] names, with its variables' values.
(DeepLinkPlace, Map<String, Object>) _matchPlace(
  DeepLinkView view,
  List<String> segments,
) {
  final shaped =
      view.places.where((p) {
        if (p.segments.length != segments.length) return false;
        for (var i = 0; i < segments.length; i++) {
          final s = p.segments[i];
          if (s is String &&
              s != segments[i] &&
              s != segments[i].toLowerCase()) {
            return false;
          }
        }
        return true;
      }).toList();
  if (shaped.isEmpty) _refuse('unknown_place');
  // A literal written in another case is the right place in the wrong form.
  final exact =
      shaped.where((p) {
        for (var i = 0; i < segments.length; i++) {
          final s = p.segments[i];
          if (s is String && s != segments[i]) return false;
        }
        return true;
      }).toList();
  if (exact.isEmpty) _refuse('not_canonical');
  _Refusal? first;
  for (final place in exact) {
    try {
      final values = <String, Object>{};
      for (var i = 0; i < place.segments.length; i++) {
        final s = place.segments[i];
        if (s is DeepLinkVar) {
          values[s.name] = _typedValue(s, segments[i], 'unknown_place');
        }
      }
      return (place, values);
    } on _Refusal catch (err) {
      first ??= err;
    }
  }
  throw first!;
}

/// The given parameters without `host`, and its value: once, last,
/// `machine[/channel]` in lower case.
(List<(String, String)>, String?) _takeHost(List<(String, String)> given) {
  final at = given.indexWhere((p) => p.$1 == deepLinkHostParam);
  if (at < 0) return (given, null);
  if (given.where((p) => p.$1 == deepLinkHostParam).length > 1) {
    _refuse('duplicate_param');
  }
  if (at != given.length - 1) _refuse('not_canonical');
  final text = given[at].$2;
  // A machine's name, never an address: digits and dots alone are an IPv4 address.
  if (_ipv4Like.hasMatch(text)) _refuse('bad_value');
  if (!_host.hasMatch(text)) {
    _refuse(_host.hasMatch(text.toLowerCase()) ? 'not_canonical' : 'bad_value');
  }
  return (given.sublist(0, at), text);
}

Map<String, Object> _readParams(
  DeepLinkPlace? place,
  Map<String, Object> values,
  List<(String, String)> given,
) {
  final declared = place?.params ?? const <DeepLinkParam>[];
  final seen = <String>{};
  var lastIndex = -1;
  final out = <String, Object>{};
  for (final (key, text) in given) {
    if (!seen.add(key)) _refuse('duplicate_param');
    final index = declared.indexWhere((p) => p.name == key);
    if (index < 0) _refuse('unknown_param');
    final spec = declared[index];
    final only = spec.onlyWith;
    if (only != null &&
        !only.entries.every(
          (e) => e.value.contains(values[e.key].toString()),
        )) {
      _refuse('unknown_param');
    }
    if (index < lastIndex) _refuse('not_canonical');
    lastIndex = index;
    out[key] = _typedValue(spec, text, 'bad_value');
  }
  return out;
}

/// The one written form of a destination: what copying a link gives.
String formatDeepLink(
  DeepLinkRegistry reg, {
  required String view,
  String? place,
  Map<String, Object> values = const {},
  Map<String, Object> params = const {},
  String? anchor,
  String? host,
}) {
  final v = reg.view(view);
  if (v == null) throw ArgumentError('no deep-link view "$view"');
  DeepLinkPlace? p;
  if (place != null) {
    p = v.places.where((x) => x.id == place).firstOrNull;
    if (p == null) {
      throw ArgumentError('the ${v.id} view has no place "$place"');
    }
  }
  final head = v.prefix ? '${v.id}.${values['package']}' : v.id;
  final parts = [
    head,
    for (final s in p?.segments ?? const <Object>[])
      s is String ? s : '${values[(s as DeepLinkVar).name]}',
  ];
  final link = StringBuffer(deepLinkScheme)
    ..write(parts.map(encodeDeepLinkPart).join('/'));
  final written = <String>[
    for (final d in p?.params ?? const <DeepLinkParam>[])
      if (params[d.name] != null)
        '${d.name}=${encodeDeepLinkPart('${params[d.name]}')}',
    if (host != null && host.isNotEmpty)
      '$deepLinkHostParam=${encodeDeepLinkPart(host)}',
  ];
  if (written.isNotEmpty) link.write('?${written.join('&')}');
  if (anchor != null && anchor.isNotEmpty) {
    link.write('#${encodeDeepLinkPart(anchor)}');
  }
  return link.toString();
}

/// Reads [link] against the registry: the destination it names, or why it is
/// refused.
DeepLinkParse parseDeepLink(String link, DeepLinkRegistry reg) {
  try {
    final shape = _unalias(_shapeOf(link, reg), reg);
    final (view, pkg) = _findView(shape.head, reg);
    if (view.build > reg.build) _refuse('not_yet');
    DeepLinkPlace? place;
    var values = <String, Object>{};
    if (shape.segments.isEmpty) {
      if (view.requiresPlace) _refuse('missing_place');
    } else {
      (place, values) = _matchPlace(view, shape.segments);
    }
    if (pkg != null) values = {'package': pkg, ...values};
    final (rest, host) = _takeHost(shape.params);
    final params = _readParams(place, values, rest);
    if (shape.anchor != null) {
      if (place == null || !place.hasAnchor) _refuse('unknown_anchor');
      _typedValue(const _Plain('id'), shape.anchor!, 'bad_value');
    }
    final canonical = formatDeepLink(
      reg,
      view: view.id,
      place: place?.id,
      values: values,
      params: params,
      anchor: shape.anchor,
      host: host,
    );
    return DeepLinkRead(
      ParsedDeepLink(
        view: view.id,
        place: place?.id,
        values: values,
        params: params,
        anchor: shape.anchor,
        host: host,
        canonical: canonical,
      ),
    );
  } on _Refusal catch (err) {
    return DeepLinkRefusal(err.code, reg.errors[err.code] ?? err.code);
  }
}
