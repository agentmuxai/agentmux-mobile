import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/auth_provider.dart';
import '../../shared/theme/app_theme.dart';
import '../../shared/widgets/adaptive.dart';
import '../../shared/widgets/quota_bar.dart';
import 'usage_provider.dart';

class UsageScreen extends ConsumerWidget {
  const UsageScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final usage = usageProvider(ref.watch(sessionProvider));
    final usageAsync = ref.watch(usage);

    return Scaffold(
      appBar: AppBarInset(child: AppBar(
        title: const Text('Usage & Billing'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () => ref.read(usage.notifier).refresh(),
          ),
        ],
      )),
      body: ContentWidth(child: usageAsync.when(
        loading: () => Center(
          child: CircularProgressIndicator(color: context.palette.primary),
        ),
        error: (e, _) => Center(
          child: Text(e.toString(),
              style: TextStyle(color: context.palette.textSecondary)),
        ),
        data: (summary) => RefreshIndicator(
          onRefresh: () => ref.read(usage.notifier).refresh(),
          color: context.palette.primary,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _TierBanner(
                tier: summary.tier,
                messagePriceUsd: summary.messagePriceUsd,
              ),
              const SizedBox(height: 20),
              Text(
                'Monthly quota',
                style: TextStyle(
                  color: context.palette.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              ...summary.quotas.map((q) => Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: QuotaBar(item: q),
                  )),
              if (summary.isFree) ...[
                const SizedBox(height: 8),
                Text(
                  'Resets at the start of each billing period.',
                  style: TextStyle(color: context.palette.textMuted, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      )),
    );
  }
}

class _TierBanner extends StatelessWidget {
  const _TierBanner({required this.tier, required this.messagePriceUsd});
  final String tier;
  final double? messagePriceUsd;

  @override
  Widget build(BuildContext context) {
    final isFree = tier == 'free';
    final isOwner = tier == 'owner';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.palette.surfaceVariant,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: context.palette.border),
      ),
      child: Row(
        children: [
          Icon(
            isFree ? Icons.star_border : Icons.star,
            color: isFree ? context.palette.textMuted : context.palette.warning,
            size: 20,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isFree
                      ? 'MuxBus · Free tier'
                      : isOwner
                          ? 'MuxBus'
                          : 'MuxBus · Metered',
                  style: TextStyle(
                    color: context.palette.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                Text(
                  isFree
                      ? 'Upgrade at cloud.agentmux.ai/billing'
                      : isOwner
                          ? 'This account is not billed'
                          : messagePriceUsd == null
                              ? 'Pay-as-you-go above the free allowance'
                              : 'Pay-as-you-go · \$$messagePriceUsd per message above the free allowance',
                  style: TextStyle(
                    color: context.palette.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
