import 'package:freezed_annotation/freezed_annotation.dart';

part 'usage.freezed.dart';
part 'usage.g.dart';

@freezed
class QuotaItem with _$QuotaItem {
  const factory QuotaItem({
    required String resource,
    required int used,
    required int limit,
    @Default(0) double unitPriceUsd,
  }) = _QuotaItem;

  factory QuotaItem.fromJson(Map<String, dynamic> json) =>
      _$QuotaItemFromJson(json);
}

extension QuotaItemX on QuotaItem {
  double get fraction => limit > 0 ? (used / limit).clamp(0.0, 1.0) : 0.0;
  bool get isNearLimit => fraction >= 0.8;
  bool get isExhausted => used >= limit;
}

class UsageSummary {
  const UsageSummary({required this.quotas, required this.tier});

  final List<QuotaItem> quotas;
  final String tier;

  bool get isFree => tier == 'free';

  /// What one message over the free allowance costs, as the service said;
  /// null when it didn't.
  double? get messagePriceUsd {
    for (final q in quotas) {
      if (q.resource == 'jekt_messages' && q.unitPriceUsd > 0) {
        return q.unitPriceUsd;
      }
    }
    return null;
  }

  /// Reads `resources` of GET /usage/current: a map from a resource's name to
  /// its `count`, `free_limit` and `unit_price_usd`.
  static List<QuotaItem> parseQuotas(Map<String, dynamic> data) {
    final resources = data['resources'];
    if (resources is! Map<String, dynamic>) return const [];
    final items = <QuotaItem>[];
    for (final entry in resources.entries) {
      final v = entry.value;
      if (v is Map<String, dynamic>) {
        items.add(
          QuotaItem(
            resource: entry.key,
            used: (v['count'] as num?)?.toInt() ?? 0,
            limit: (v['free_limit'] as num?)?.toInt() ?? 0,
            unitPriceUsd: (v['unit_price_usd'] as num?)?.toDouble() ?? 0,
          ),
        );
      }
    }
    return items;
  }
}
