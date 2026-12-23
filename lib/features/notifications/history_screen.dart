import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/push/push_models.dart';
import '../../core/push/push_service.dart';
import '../../shared/theme/app_theme.dart';
import '../../shared/widgets/adaptive.dart';

/// The notes agents sent, newest first, opened on this phone. The sender line
/// is the one the service checked; the words under it are plain text and are
/// never turned into links.
class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});

  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  bool _confirmingClear = false;

  /// Notes arrive while the app is away.
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.read(historyControllerProvider.notifier).refresh());
    _lifecycle = AppLifecycleListener(
      onResume: () => ref.read(historyControllerProvider.notifier).refresh(),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final h = ref.watch(historyControllerProvider);
    final c = ref.read(historyControllerProvider.notifier);
    final muted = ref.watch(pushControllerProvider.select((s) => s.prefs.mutedAgents));
    final p = context.palette;

    Widget body;
    if (h.entries.isEmpty && h.loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (h.entries.isEmpty) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            h.error ?? 'No notes yet. When an agent needs you, it shows here.',
            key: const ValueKey('history-empty'),
            textAlign: TextAlign.center,
            style: TextStyle(color: p.textSecondary),
          ),
        ),
      );
    } else {
      body = ListView.builder(
        itemCount: h.entries.length + (h.hasMore ? 1 : 0),
        itemBuilder: (context, i) {
          if (i == h.entries.length) {
            return Padding(
              padding: const EdgeInsets.all(12),
              child: Center(
                child: h.loading
                    ? const CircularProgressIndicator()
                    : TextButton(
                        key: const ValueKey('history-more'),
                        onPressed: c.more,
                        child: const Text('Older notes'),
                      ),
              ),
            );
          }
          final e = h.entries[i];
          return _NoteTile(
            entry: e,
            muted: muted.contains(e.item.agentId.toLowerCase()),
            onDelete: () => c.delete(e.item.id),
            onMute: () => ref.read(pushControllerProvider.notifier).muteAgent(e.item.agentId),
          );
        },
      );
    }

    return Scaffold(
      appBar: AppBarInset(
        child: AppBar(
          title: const Text('Notifications'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => context.canPop() ? context.pop() : context.go('/settings'),
          ),
          actions: [
            if (h.entries.isNotEmpty)
              IconButton(
                key: const ValueKey('history-clear'),
                tooltip: 'Clear history',
                icon: const Icon(Icons.delete_sweep_outlined),
                onPressed: () => setState(() => _confirmingClear = true),
              ),
          ],
        ),
      ),
      body: ContentWidth(
        child: Column(
          children: [
            if (_confirmingClear)
              Material(
                color: p.surfaceVariant,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    children: [
                      const Expanded(child: Text('Delete every note on this phone\'s history?')),
                      TextButton(
                        key: const ValueKey('history-clear-cancel'),
                        onPressed: () => setState(() => _confirmingClear = false),
                        child: const Text('Cancel'),
                      ),
                      FilledButton(
                        key: const ValueKey('history-clear-confirm'),
                        style: FilledButton.styleFrom(backgroundColor: p.error),
                        onPressed: () async {
                          setState(() => _confirmingClear = false);
                          await c.clear();
                        },
                        child: const Text('Delete'),
                      ),
                    ],
                  ),
                ),
              ),
            if (h.error != null && h.entries.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(h.error!, style: TextStyle(color: p.error, fontSize: 13)),
              ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}

class _NoteTile extends StatelessWidget {
  const _NoteTile({
    required this.entry,
    required this.muted,
    required this.onDelete,
    required this.onMute,
  });

  final HistoryEntry entry;
  final bool muted;
  final VoidCallback onDelete;
  final VoidCallback onMute;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final item = entry.item;
    final note = entry.note;
    final label = heldLabel(item);
    return Container(
      key: ValueKey('note-${item.id}'),
      padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.surfaceVariant))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The sender, in the app's own style: it comes from the
                // service, never from the words below it.
                Text(
                  item.from,
                  key: ValueKey('note-from-${item.id}'),
                  style: TextStyle(color: p.primary, fontWeight: FontWeight.w700, fontSize: 13),
                ),
                const SizedBox(height: 2),
                if (note == null)
                  Text(
                    'This note could not be opened on this phone.',
                    style: TextStyle(color: p.textMuted, fontStyle: FontStyle.italic),
                  )
                else ...[
                  if (note.title.isNotEmpty)
                    Text(note.title, style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w600)),
                  if (note.body.isNotEmpty) Text(note.body, style: TextStyle(color: p.textPrimary)),
                ],
                const SizedBox(height: 4),
                Text(
                  [_when(item.at), if (label.isNotEmpty) label].join(' · '),
                  style: TextStyle(color: p.textMuted, fontSize: 11),
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            key: ValueKey('note-menu-${item.id}'),
            icon: Icon(Icons.more_vert, color: p.textMuted),
            onSelected: (v) => v == 'delete' ? onDelete() : onMute(),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'delete', child: Text('Delete')),
              if (!muted && item.agentId.isNotEmpty)
                PopupMenuItem(value: 'mute', child: Text('Mute ${item.agentId}')),
            ],
          ),
        ],
      ),
    );
  }

  static String _when(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}
