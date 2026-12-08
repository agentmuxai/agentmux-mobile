import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/api/cloud_refusal.dart';

/// The navigator the sheet is open in, so several calls refused together show it
/// once. Held by navigator, not by a flag: a navigator that is gone (a screen
/// torn down with the sheet open) never reports the sheet closed.
NavigatorState? _openIn;

/// Tells the person, in a sheet, what AgentMux Cloud said when it refused a
/// call for lack of free allowance (or because free use is paused or going too
/// fast): its own words, and when it ends. Nothing here sells anything: no
/// button to add credit, no link, whatever the answer carried.
Future<void> showCloudRefusalSheet(
  BuildContext context,
  CloudRefusal refusal,
) async {
  final navigator = Navigator.of(context);
  final open = _openIn;
  if (open != null && open.mounted && identical(open, navigator)) {
    return;
  }
  _openIn = navigator;
  try {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => CloudRefusalSheet(refusal: refusal),
    );
  } finally {
    if (identical(_openIn, navigator)) _openIn = null;
  }
}

class CloudRefusalSheet extends StatelessWidget {
  const CloudRefusalSheet({super.key, required this.refusal});

  final CloudRefusal refusal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reset = refusal.nextReset;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(refusal.message, style: theme.textTheme.bodyLarge),
            if (reset != null) ...[
              const SizedBox(height: 12),
              // The Cloud counts its days in UTC ("after midnight UTC"), so the
              // date is shown the same way, not shifted to this phone's zone.
              Text(
                'Back on ${DateFormat.yMMMMd().format(reset)} (UTC)',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('OK'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
