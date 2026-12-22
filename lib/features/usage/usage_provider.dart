import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_provider.dart';
import '../../core/models/usage.dart';

class UsageNotifier extends FamilyAsyncNotifier<UsageSummary, int> {
  @override
  Future<UsageSummary> build(int session) =>
      ref.read(muxbusClientProvider).getUsage();

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(
      () => ref.read(muxbusClientProvider).getUsage(),
    );
  }
}

/// Keyed by `sessionProvider`, as the agent list is.
final usageProvider =
    AsyncNotifierProviderFamily<UsageNotifier, UsageSummary, int>(
  UsageNotifier.new,
);
