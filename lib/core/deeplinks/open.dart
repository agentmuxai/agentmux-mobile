import 'parse.dart';
import 'registry.dart';

/// The surface this app is, in the registry's `surfaces`.
const mobileSurface = 'mobile';

/// The code of a refusal because the view is not in this app (or not at the
/// computer a link names).
const notOnThisSurface = 'not_on_this_surface';

const _notOnThisSurfaceReason = 'AgentMux Mobile does not have this place.';

/// Where a view opens in this app: the router location for a read link, or
/// null when the app has no screen for that place yet.
typedef DeepLinkRoute = String? Function(ParsedDeepLink link);

/// The views this app opens, by the registry's view id. A view appears here
/// only together with `mobile` in its `surfaces` in the registry
/// (`assets/deeplinks/destinations.json`): the registry says where a view
/// exists, this table says where it is. Empty until the first mobile view.
const Map<String, DeepLinkRoute> mobileDeepLinkRoutes = {};

sealed class DeepLinkOutcome {
  const DeepLinkOutcome();
}

/// The link names a place this app has; go to [location].
class DeepLinkOpened extends DeepLinkOutcome {
  const DeepLinkOpened(this.location, this.link);
  final String location;
  final ParsedDeepLink link;
}

/// Nothing is opened. [reason] says why, [remedy] what would work, when there
/// is something.
class DeepLinkRefused extends DeepLinkOutcome {
  const DeepLinkRefused(this.code, this.reason, {this.remedy});
  final String code;
  final String reason;
  final String? remedy;

  /// One line a person can read: the reason, then what would work.
  String get message => remedy == null ? reason : '$reason $remedy';
}

/// Reads an `agentmux://` link and opens, or refuses, in this app.
class DeepLinkOpener {
  const DeepLinkOpener({
    required this.registry,
    this.routes = mobileDeepLinkRoutes,
    this.surface = mobileSurface,
  });

  final DeepLinkRegistry registry;
  final Map<String, DeepLinkRoute> routes;
  final String surface;

  DeepLinkOutcome open(String raw) {
    final read = parseDeepLink(raw.trim(), registry);
    switch (read) {
      case DeepLinkRefusal(:final code, :final reason):
        // A place of a later build is something a newer app (or the computer)
        // has, so it carries the same remedy as a view this app lacks.
        return DeepLinkRefused(
          code,
          reason,
          remedy: code == 'not_yet' ? registry.fallback : null,
        );
      case DeepLinkRead(:final link):
        final view = registry.view(link.view);
        // A link that names another computer is that computer's place: never
        // opened by this app's own screens.
        if (view == null ||
            !view.surfaces.contains(surface) ||
            link.host != null) {
          return _notHere(view);
        }
        final location = routes[link.view]?.call(link);
        if (location == null) return _notHere(view);
        return DeepLinkOpened(location, link);
    }
  }

  DeepLinkRefused _notHere(DeepLinkView? view) => DeepLinkRefused(
    notOnThisSurface,
    _notOnThisSurfaceReason,
    remedy: view?.fallback ?? registry.fallback,
  );
}
