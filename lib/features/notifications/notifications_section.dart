import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/push/push_models.dart';
import '../../core/push/push_service.dart';
import '../../shared/theme/app_theme.dart';

/// The Notifications part of Settings: turning them on for this phone, the
/// person's controls, and the way to the history. Not shown on a device that
/// cannot receive pushes.
class NotificationsSection extends ConsumerStatefulWidget {
  const NotificationsSection({super.key});

  @override
  ConsumerState<NotificationsSection> createState() => _NotificationsSectionState();
}

class _NotificationsSectionState extends ConsumerState<NotificationsSection> {
  @override
  void initState() {
    super.initState();
    // Reads what the service holds when the person opens Settings.
    Future.microtask(() => ref.read(pushControllerProvider.notifier).load());
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(pushControllerProvider);
    if (s.status == PushStatus.unsupported) return const SizedBox.shrink();
    final c = ref.read(pushControllerProvider.notifier);
    final p = context.palette;
    final prefs = s.prefs;

    final tiles = <Widget>[];
    switch (s.status) {
      case PushStatus.off:
      case PushStatus.unsupported:
        tiles.add(SwitchListTile(
          key: const ValueKey('push-enable'),
          secondary: const Icon(Icons.notifications_none),
          title: Text('Notifications on this phone', style: TextStyle(color: p.textPrimary)),
          subtitle: Text(
            'Get a note when one of your agents needs you. The words are '
            'sealed to this phone; Apple and Google only see that a note arrived.',
            style: TextStyle(color: p.textSecondary, fontSize: 12),
          ),
          value: false,
          onChanged: (_) => c.enable(),
        ));
      case PushStatus.working:
        tiles.add(const ListTile(
          key: ValueKey('push-working'),
          leading: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
          title: Text('Notifications'),
        ));
      case PushStatus.denied:
        tiles.add(ListTile(
          key: const ValueKey('push-denied'),
          leading: Icon(Icons.notifications_off_outlined, color: p.textMuted),
          title: Text('Notifications are off for AgentMux', style: TextStyle(color: p.textPrimary)),
          subtitle: Text(
            'Allow them in this phone\'s system settings, then try again.',
            style: TextStyle(color: p.textSecondary, fontSize: 12),
          ),
          trailing: TextButton(onPressed: c.enable, child: const Text('Try again')),
        ));
      case PushStatus.notConfigured:
        tiles.add(ListTile(
          key: const ValueKey('push-unavailable'),
          leading: Icon(Icons.notifications_off_outlined, color: p.textMuted),
          title: Text('Notifications are not available in this build', style: TextStyle(color: p.textPrimary)),
          trailing: TextButton(onPressed: c.enable, child: const Text('Try again')),
        ));
      case PushStatus.failed:
        tiles.add(ListTile(
          key: const ValueKey('push-failed'),
          leading: Icon(Icons.error_outline, color: p.error),
          title: Text(s.error ?? 'Something went wrong', style: TextStyle(color: p.textPrimary)),
          // Turning on covers a first try and a phone already on: a load
          // does nothing for a phone that never got that far.
          trailing: TextButton(onPressed: c.enable, child: const Text('Try again')),
        ));
      case PushStatus.on:
        tiles.addAll([
          SwitchListTile(
            key: const ValueKey('push-device'),
            secondary: const Icon(Icons.notifications_active_outlined),
            title: Text('On this phone', style: TextStyle(color: p.textPrimary)),
            value: s.deviceEnabled,
            onChanged: c.setDeviceEnabled,
          ),
          SwitchListTile(
            key: const ValueKey('push-account'),
            secondary: const Icon(Icons.devices_outlined),
            title: Text('On all my phones', style: TextStyle(color: p.textPrimary)),
            subtitle: Text(
              'Off keeps every note in the history and sends none to a phone.',
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
            value: prefs.enabled,
            onChanged: (v) => c.setPrefs(prefs.copyWith(enabled: v)),
          ),
          SwitchListTile(
            key: const ValueKey('push-quiet'),
            secondary: const Icon(Icons.bedtime_outlined),
            title: Text('Quiet hours', style: TextStyle(color: p.textPrimary)),
            subtitle: Text(
              prefs.quiet == null
                  ? 'No notes arrive between the times you choose.'
                  : '${prefs.quiet!.start} to ${prefs.quiet!.end} (${prefs.quiet!.tz})',
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
            value: prefs.quiet != null,
            onChanged: (on) => c.setPrefs(
              on
                  ? prefs.copyWith(quiet: QuietHours(start: '22:00', end: '07:00', tz: s.timeZone))
                  : prefs.copyWith(clearQuiet: true),
            ),
          ),
          if (prefs.quiet != null) ...[
            ListTile(
              key: const ValueKey('push-quiet-start'),
              contentPadding: const EdgeInsetsDirectional.only(start: 72, end: 16),
              title: const Text('From'),
              trailing: Text(prefs.quiet!.start),
              onTap: () => _pickTime(prefs.quiet!.start, (t) => c.setPrefs(prefs.copyWith(quiet: prefs.quiet!.copyWith(start: t)))),
            ),
            ListTile(
              key: const ValueKey('push-quiet-end'),
              contentPadding: const EdgeInsetsDirectional.only(start: 72, end: 16),
              title: const Text('Until'),
              trailing: Text(prefs.quiet!.end),
              onTap: () => _pickTime(prefs.quiet!.end, (t) => c.setPrefs(prefs.copyWith(quiet: prefs.quiet!.copyWith(end: t)))),
            ),
            SwitchListTile(
              key: const ValueKey('push-urgent'),
              contentPadding: const EdgeInsetsDirectional.only(start: 72, end: 16),
              title: const Text('Urgent notes break quiet hours'),
              value: prefs.urgentBreaksQuiet,
              onChanged: (v) => c.setPrefs(prefs.copyWith(urgentBreaksQuiet: v)),
            ),
          ],
          for (final agent in prefs.mutedAgents)
            ListTile(
              key: ValueKey('push-muted-$agent'),
              leading: Icon(Icons.volume_off_outlined, color: p.textMuted),
              title: Text('$agent is muted', style: TextStyle(color: p.textPrimary)),
              trailing: TextButton(onPressed: () => c.unmuteAgent(agent), child: const Text('Unmute')),
            ),
          ListTile(
            key: const ValueKey('push-history'),
            leading: const Icon(Icons.history),
            title: Text('Notification history', style: TextStyle(color: p.textPrimary)),
            trailing: Icon(Icons.chevron_right, color: p.textMuted),
            onTap: () => context.push('/notifications'),
          ),
          ListTile(
            key: const ValueKey('push-stop'),
            leading: Icon(Icons.notifications_off_outlined, color: p.error),
            title: Text('Stop notifications on this phone', style: TextStyle(color: p.error)),
            subtitle: Text(
              'Removes this phone and its history. You can turn them on again.',
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
            onTap: c.disable,
          ),
        ]);
    }

    if (s.error != null && s.status == PushStatus.on) {
      tiles.add(ListTile(
        key: const ValueKey('push-error'),
        leading: Icon(Icons.error_outline, color: p.error),
        title: Text(s.error!, style: TextStyle(color: p.error, fontSize: 13)),
      ));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Text(
            'NOTIFICATIONS',
            style: TextStyle(
              color: p.textMuted,
              fontSize: 11,
              letterSpacing: 0.8,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        ...tiles,
        const Divider(height: 1),
        const SizedBox(height: 8),
      ],
    );
  }

  Future<void> _pickTime(String current, void Function(String) set) async {
    final parts = current.split(':');
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: int.tryParse(parts[0]) ?? 22, minute: int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked == null) return;
    set('${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}');
  }
}
