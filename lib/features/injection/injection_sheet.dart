import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/models/injection.dart';
import '../../shared/theme/app_theme.dart';
import 'injection_provider.dart';

class InjectionSheet extends ConsumerStatefulWidget {
  const InjectionSheet({super.key, required this.targetAgent});
  final String targetAgent;

  @override
  ConsumerState<InjectionSheet> createState() => _InjectionSheetState();
}

class _InjectionSheetState extends ConsumerState<InjectionSheet> {
  // A sheet opened while a send is on its way shows what is being sent.
  late final _controller = TextEditingController(
    text: ref
        .read(injectionProvider(
          (session: ref.read(sessionProvider), targetAgent: widget.targetAgent),
        ))
        .message,
  );
  static const _priorities = ['normal', 'urgent'];
  static const _priorityLabels = {'normal': 'Normal', 'urgent': 'Urgent'};

  /// Sends, and says how it went when the sheet has been closed meanwhile.
  Future<void> _send(InjectionKey key) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    final draft = injectionProvider(key);
    // Listened to, so the state is still there to read after the send.
    final held = container.listen(draft, (_, _) {});
    await container.read(draft.notifier).submit();
    final state = held.read();
    held.close();
    if (mounted || !messenger.mounted) return;
    final said = state.error != null
        ? "Didn't send to ${key.targetAgent}: ${state.error}"
        : state.sent?.queuedNotice;
    if (said != null) messenger.showSnackBar(SnackBar(content: Text(said)));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final key = (
      session: ref.watch(sessionProvider),
      targetAgent: widget.targetAgent,
    );
    final draft = injectionProvider(key);
    final state = ref.watch(draft);
    final notifier = ref.read(draft.notifier);

    // Close sheet on successful send.
    ref.listen(draft, (prev, next) {
      final sent = next.sent;
      if (sent != null && sent != prev?.sent) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showSnackBar(SnackBar(content: Text(sent.queuedNotice)));
      }
    });

    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                'Inject into ${widget.targetAgent}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Spacer(),
              IconButton(
                icon: Icon(Icons.close, color: context.palette.textMuted),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            maxLines: 4,
            autofocus: true,
            style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
            decoration: const InputDecoration(
              hintText: 'Type your message…',
            ),
            onChanged: notifier.setMessage,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Text('Priority',
                  style: TextStyle(color: context.palette.textSecondary, fontSize: 13)),
              const SizedBox(width: 12),
              ..._priorities.map((p) => Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(_priorityLabels[p]!),
                      selected: state.priority == p,
                      onSelected: (_) => notifier.setPriority(p),
                      selectedColor: context.palette.primary.withAlpha(40),
                      labelStyle: TextStyle(
                        color: state.priority == p
                            ? context.palette.primary
                            : context.palette.textSecondary,
                        fontSize: 12,
                      ),
                      side: BorderSide(
                        color: state.priority == p
                            ? context.palette.primary
                            : context.palette.border,
                      ),
                    ),
                  )),
            ],
          ),
          if (state.error != null) ...[
            const SizedBox(height: 8),
            Text(state.error!,
                style: TextStyle(color: context.palette.error, fontSize: 12)),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: state.submitting || state.message.trim().isEmpty
                ? null
                : () => _send(key),
            style: FilledButton.styleFrom(
              backgroundColor: context.palette.primary,
              padding: const EdgeInsets.symmetric(vertical: 12),
            ),
            child: state.submitting
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                : const Text('Send injection'),
          ),
        ],
      ),
    );
  }
}
