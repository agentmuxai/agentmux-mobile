import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

/// The deep-link registry this app reads: the one data file of AgentMux's
/// link destinations (`assets/deeplinks/destinations.json`, a copy of the
/// desktop repository's registry at the commit in `assets/deeplinks/PIN`).
/// Nothing here says what a destination is beyond that file.

/// The asset the registry is bundled as.
const deepLinkRegistryAsset = 'assets/deeplinks/destinations.json';

/// What a registry file with no `fallback` of its own tells a person.
const defaultDeepLinkFallback = 'Open it in AgentMux on your computer.';

/// The kind of a variable segment or a parameter.
abstract interface class DeepLinkTyped {
  String get kind;

  /// The ids an `enum` accepts.
  List<String>? get valueIds;
  int? get min;
  int? get max;
}

class DeepLinkVar implements DeepLinkTyped {
  const DeepLinkVar({
    required this.name,
    required this.kind,
    this.valueIds,
    this.min,
    this.max,
  });

  factory DeepLinkVar.fromJson(Map<String, dynamic> json) => DeepLinkVar(
    name: json['var'] as String,
    kind: json['kind'] as String,
    valueIds: _enumIds(json['values']),
    min: json['min'] as int?,
    max: json['max'] as int?,
  );

  final String name;
  @override
  final String kind;
  @override
  final List<String>? valueIds;
  @override
  final int? min;
  @override
  final int? max;
}

class DeepLinkParam implements DeepLinkTyped {
  const DeepLinkParam({
    required this.name,
    required this.kind,
    this.valueIds,
    this.min,
    this.max,
    this.onlyWith,
  });

  factory DeepLinkParam.fromJson(Map<String, dynamic> json) => DeepLinkParam(
    name: json['name'] as String,
    kind: json['kind'] as String,
    valueIds: _enumIds(json['values']),
    min: json['min'] as int?,
    max: json['max'] as int?,
    onlyWith: (json['onlyWith'] as Map<String, dynamic>?)?.map(
      (k, v) => MapEntry(k, (v as List<dynamic>).cast<String>()),
    ),
  );

  final String name;
  @override
  final String kind;
  @override
  final List<String>? valueIds;
  @override
  final int? min;
  @override
  final int? max;

  /// Allowed only when the place's enum var holds one of these values.
  final Map<String, List<String>>? onlyWith;
}

class DeepLinkPlace {
  const DeepLinkPlace({
    required this.id,
    required this.segments,
    required this.hasAnchor,
    required this.params,
  });

  factory DeepLinkPlace.fromJson(Map<String, dynamic> json) => DeepLinkPlace(
    id: json['id'] as String,
    // A segment is a literal (String) or a variable (DeepLinkVar).
    segments: [
      for (final s in json['segments'] as List<dynamic>)
        s is String ? s : DeepLinkVar.fromJson(s as Map<String, dynamic>),
    ],
    hasAnchor: json['anchor'] != null,
    params: [
      for (final p in (json['params'] as List<dynamic>?) ?? const [])
        DeepLinkParam.fromJson(p as Map<String, dynamic>),
    ],
  );

  final String id;
  final List<Object> segments;
  final bool hasAnchor;
  final List<DeepLinkParam> params;
}

class DeepLinkView {
  const DeepLinkView({
    required this.id,
    required this.build,
    required this.surfaces,
    required this.places,
    this.fallback,
    this.prefix = false,
    this.requiresPlace = false,
  });

  factory DeepLinkView.fromJson(Map<String, dynamic> json) => DeepLinkView(
    id: json['id'] as String,
    build: json['build'] as int,
    surfaces: (json['surfaces'] as List<dynamic>).cast<String>(),
    fallback: json['fallback'] as String?,
    prefix: json['prefix'] == true,
    requiresPlace: json['requiresPlace'] == true,
    places: [
      for (final p in json['places'] as List<dynamic>)
        DeepLinkPlace.fromJson(p as Map<String, dynamic>),
    ],
  );

  final String id;
  final int build;

  /// `desktop`, `web` and `mobile`: where the view exists.
  final List<String> surfaces;

  /// What would work where the view does not exist; the registry's own when
  /// absent.
  final String? fallback;

  /// The link's view is `<id>.<package>` (a widget).
  final bool prefix;
  final bool requiresPlace;
  final List<DeepLinkPlace> places;
}

class DeepLinkAlias {
  const DeepLinkAlias({required this.from, required this.to});
  final List<String> from;
  final List<String> to;
}

class DeepLinkRegistry {
  const DeepLinkRegistry({
    required this.grammar,
    required this.build,
    required this.maxBytes,
    required this.errors,
    required this.fallback,
    required this.views,
    required this.aliases,
  });

  factory DeepLinkRegistry.fromJson(Map<String, dynamic> json) =>
      DeepLinkRegistry(
        grammar: json['grammar'] as int,
        build: json['build'] as int,
        maxBytes: json['maxBytes'] as int,
        errors: (json['errors'] as Map<String, dynamic>).cast<String, String>(),
        fallback: (json['fallback'] as String?) ?? defaultDeepLinkFallback,
        views: [
          for (final v in json['views'] as List<dynamic>)
            DeepLinkView.fromJson(v as Map<String, dynamic>),
        ],
        aliases: [
          for (final a in (json['aliases'] as List<dynamic>?) ?? const [])
            DeepLinkAlias(
              from:
                  ((a as Map<String, dynamic>)['from'] as List<dynamic>)
                      .cast<String>(),
              to: (a['to'] as List<dynamic>).cast<String>(),
            ),
        ],
      );

  factory DeepLinkRegistry.fromJsonText(String text) =>
      DeepLinkRegistry.fromJson(jsonDecode(text) as Map<String, dynamic>);

  final int grammar;

  /// The build of the registry this app has: a view of a later build is
  /// declared and opens nothing.
  final int build;
  final int maxBytes;
  final Map<String, String> errors;

  /// What a person is told to do for a view this app lacks.
  final String fallback;
  final List<DeepLinkView> views;
  final List<DeepLinkAlias> aliases;

  DeepLinkView? view(String id) {
    for (final v in views) {
      if (v.id == id) return v;
    }
    return null;
  }
}

/// The registry bundled with the app.
Future<DeepLinkRegistry> loadBundledDeepLinkRegistry() async =>
    DeepLinkRegistry.fromJsonText(
      await rootBundle.loadString(deepLinkRegistryAsset),
    );

List<String>? _enumIds(Object? values) =>
    values == null
        ? null
        : [
          for (final v in values as List<dynamic>)
            (v as Map<String, dynamic>)['id'] as String,
        ];
