import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_provider.dart';
import '../../core/models/usage.dart';

class UsageNotifier extends AutoDisposeFamilyAsyncNotifier<UsageSummary, int> {
  @override
  Future<UsageSummary> build(int session) {
    // The counts move elsewhere: read them again when the app comes back, and
    // when a call was just refused for them.
    final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
    ref.onDispose(lifecycle.dispose);
    ref.listen(cloudRefusalProvider, (_, refusal) {
      // Not while reading: a refusal of this very read would ask it again,
      // for as long as it is refused.
      if (refusal != null && !state.isLoading) ref.invalidateSelf();
    });
    return ref.read(muxbusClientProvider).getUsage();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(
      () => ref.read(muxbusClientProvider).getUsage(),
    );
  }
}

/// Keyed by `sessionProvider`, as the agent list is. Dropped when no screen
/// shows it, so opening Usage reads it again.
final usageProvider = AsyncNotifierProvider.autoDispose
    .family<UsageNotifier, UsageSummary, int>(UsageNotifier.new);
