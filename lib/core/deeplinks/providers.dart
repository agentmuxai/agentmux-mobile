import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'open.dart';
import 'registry.dart';

/// The opener over the registry bundled with the app.
final deepLinkOpenerProvider = FutureProvider<DeepLinkOpener>((ref) async {
  return DeepLinkOpener(registry: await loadBundledDeepLinkRegistry());
});
