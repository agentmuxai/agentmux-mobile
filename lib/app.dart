import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/api/api_provider.dart';
import 'core/api/cloud_refusal.dart';
import 'core/auth/auth_provider.dart';
import 'core/push/push_service.dart';
import 'core/discovery/models/lan_instance.dart';
import 'core/fleet/fleet_store.dart';
import 'features/agent_detail/agent_detail_screen.dart';
import 'features/agent_list/agent_list_screen.dart';
import 'features/debug/debug_log_screen.dart';
import 'features/demo/demo_agent_detail_screen.dart';
import 'features/demo/demo_fleet_screen.dart';
import 'core/viewer/paired_host.dart';
import 'features/discovery/discovery_screen.dart';
import 'core/discovery/host_tree.dart';
import 'core/viewer/paired_hosts_repository.dart';
import 'features/swarm/swarm_screen.dart';
import 'features/sysinfo/sysinfo_screen.dart';
import 'features/tower/tower_screen.dart';
import 'features/feed/agent_feed_screen.dart';
import 'features/feed/unpaired_agent_screen.dart';
import 'features/login/login_screen.dart';
import 'features/notifications/history_screen.dart';
import 'features/terminal/terminal_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/usage/usage_screen.dart';
import 'shared/theme/app_theme.dart';
import 'shared/widgets/cloud_refusal_sheet.dart';

final _rootNavigatorKey = GlobalKey<NavigatorState>();
final _shellNavigatorKey = GlobalKey<NavigatorState>();

// Cloud-only routes that require authentication.
const _cloudRoutes = ['/usage', '/agents', '/notifications'];

GoRouter _buildRouter(AsyncValue<AuthStatus> authState) {
  return GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: '/discover',
    redirect: (context, state) {
      if (authState.isLoading) return null;
      final authed = authState.valueOrNull == AuthStatus.authenticated;
      final loc = state.matchedLocation;

      // Cloud screens require auth.
      if (_cloudRoutes.any((r) => loc.startsWith(r))) {
        if (!authed) return '/login';
      }
      // Authed user landing on /login → send to cloud agents view.
      if (authed && loc == '/login') return '/agents';
      return null;
    },
    routes: [
      // ── Discovery (default, no auth required) ──────────────────────────
      GoRoute(
        path: '/discover',
        builder: (_, __) => const DiscoveryScreen(),
      ),

      // ── Debug log (no auth required) ────────────────────────────────────
      GoRoute(
        path: '/debug-log',
        builder: (_, __) => const DebugLogScreen(),
      ),

      // ── Demo mode: static sample data, no network call, no auth ────────
      // See docs/specs/APP_STORE_SUBMISSION_READINESS.md — this is the
      // reviewer-testability path for anyone without a LAN instance or a
      // real Cognito account.
      GoRoute(
        path: '/demo',
        builder: (_, __) => const DemoFleetScreen(),
      ),
      GoRoute(
        path: '/demo/agent/:id',
        builder: (_, state) =>
            DemoAgentDetailScreen(agentId: state.pathParameters['id']!),
      ),

      // ── LAN agent of a computer this device has not paired with ────────
      GoRoute(
        path: '/instance/:addr/agent/:name/unpaired',
        builder: (_, state) {
          final extra = state.extra as Map<String, dynamic>?;
          if (extra == null ||
              extra['instance'] is! LanInstance ||
              extra['agent'] is! LanAgent) {
            return const DiscoveryScreen();
          }
          final route = extra['route'];
          final channel = extra['channel'];
          return UnpairedAgentScreen(
            instance: extra['instance'] as LanInstance,
            agent: extra['agent'] as LanAgent,
            channel: channel is String ? channel : null,
            route: route is ChannelRoute ? route : null,
          );
        },
      ),

      // ── A channel's Swarm: its agents, most active first ─────────────
      GoRoute(
        path: '/swarm/:hostKey/:channelKey',
        builder: (_, state) {
          final extra = state.extra as Map<String, dynamic>?;
          final channel = extra?['channel'];
          return SwarmScreen(
            hostKey: state.pathParameters['hostKey']!,
            channelKey: state.pathParameters['channelKey']!,
            initial: channel is ChannelNode ? channel : null,
          );
        },
      ),

      // ── A paired computer's CPU and memory, live ────────────────────
      GoRoute(
        path: '/viewer/:pairId/sysinfo',
        builder: (_, state) {
          final extra = state.extra as Map<String, dynamic>?;
          if (extra == null || extra['pairing'] is! PairingMatch) {
            return const DiscoveryScreen();
          }
          return SysinfoScreen(pairing: extra['pairing'] as PairingMatch);
        },
      ),

      // ── A paired computer's Tower: its tasks and processes ─────────
      GoRoute(
        path: '/viewer/:pairId/tower',
        builder: (_, state) {
          final extra = state.extra as Map<String, dynamic>?;
          if (extra == null || extra['pairing'] is! PairingMatch) {
            return const DiscoveryScreen();
          }
          return TowerScreen(pairing: extra['pairing'] as PairingMatch);
        },
      ),

      // ── One terminal of a paired computer, read-only ──────────────────
      GoRoute(
        path: '/viewer/:pairId/terminal/:blockId',
        builder: (_, state) {
          final extra = state.extra as Map<String, dynamic>?;
          if (extra == null || extra['pairing'] is! PairingMatch) {
            return const DiscoveryScreen();
          }
          final label = extra['label'];
          return TerminalScreen(
            pairing: extra['pairing'] as PairingMatch,
            blockId: state.pathParameters['blockId']!,
            label: label is String && label.isNotEmpty ? label : 'Terminal',
          );
        },
      ),

      // ── Live feed of an agent of a paired computer (no auth required) ──
      GoRoute(
        path: '/viewer/:pairId/agent/:name',
        builder: (_, state) {
          final extra = state.extra as Map<String, dynamic>?;
          if (extra == null ||
              extra['pairing'] is! PairingMatch ||
              extra['instance'] is! LanInstance ||
              extra['agent'] is! LanAgent) {
            return const DiscoveryScreen();
          }
          final route = extra['route'];
          final channel = extra['channel'];
          return AgentFeedScreen(
            pairing: extra['pairing'] as PairingMatch,
            instance: extra['instance'] as LanInstance,
            agent: extra['agent'] as LanAgent,
            channel: channel is String ? channel : null,
            route: route is ChannelRoute ? route : null,
          );
        },
      ),

      // ── The notes agents sent (auth-gated via redirect) ────────────────
      GoRoute(
        path: '/notifications',
        builder: (_, __) => const HistoryScreen(),
      ),

      // ── Login ─────────────────────────────────────────────────────────
      GoRoute(
        path: '/login',
        builder: (_, __) => const LoginScreen(),
      ),

      // ── Cloud shell (auth-gated via redirect) ──────────────────────────
      ShellRoute(
        navigatorKey: _shellNavigatorKey,
        builder: (_, __, child) => _CloudShell(child: child),
        routes: [
          GoRoute(
            path: '/agents',
            builder: (_, __) => const AgentListScreen(),
            routes: [
              GoRoute(
                path: ':id',
                parentNavigatorKey: _rootNavigatorKey,
                builder: (_, state) =>
                    AgentDetailScreen(agentId: state.pathParameters['id']!),
              ),
            ],
          ),
          GoRoute(
            path: '/usage',
            builder: (_, __) => const UsageScreen(),
          ),
          GoRoute(
            path: '/settings',
            builder: (_, __) => const SettingsScreen(),
          ),
        ],
      ),
    ],
  );
}

class AgentMuxApp extends ConsumerWidget {
  const AgentMuxApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authProvider);
    final router = _buildRouter(authState);

    // A call AgentMux Cloud refused for lack of free allowance: say so once,
    // in the Cloud's own words.
    ref.listen<CloudRefusal?>(cloudRefusalProvider, (_, refusal) {
      if (refusal == null) return;
      ref.read(cloudRefusalProvider.notifier).state = null;
      final context = _rootNavigatorKey.currentContext;
      if (context != null) showCloudRefusalSheet(context, refusal);
    });

    return MaterialApp.router(
      title: 'AgentMux',
      // The OS decides the colour mode; both themes are built from the same
      // palette roles (AppPalette).
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.system,
      builder: (context, child) => _PushLifecycle(
        router: router,
        child: appThemeBuilder(context, child),
      ),
      routerConfig: router,
      debugShowCheckedModeBanner: false,
    );
  }
}

// Bottom-nav shell for cloud screens: /agents, /usage, /settings.
class _CloudShell extends ConsumerWidget {
  const _CloudShell({required this.child});
  final Widget child;

  static const _tabs = ['/agents', '/usage', '/settings'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).matchedLocation;
    final index = _tabs.indexWhere((t) => location.startsWith(t)).clamp(0, 2);
    final authState = ref.watch(authProvider);
    final isAuthed = authState.valueOrNull == AuthStatus.authenticated;

    // Only Settings is actually usable unauthenticated — Agents/Usage are
    // both auth-gated by the router's own redirect and would just bounce
    // straight to /login with no explanation if tapped. Showing all three
    // tabs as if they were live options is misleading in that state (a real
    // finding from Codex/muxreview review on #28: an unauthenticated user
    // reaching Settings via Discovery's new menu item could tap Agents/Usage
    // and get silently redirected). Settings' own AppBar already has an
    // explicit back button for this case, so dropping the tab bar entirely
    // isn't a dead end.
    if (!isAuthed) {
      return Scaffold(body: child);
    }

    return Scaffold(
      body: child,
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: index,
        onTap: (i) => context.go(_tabs[i]),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.smart_toy_outlined),
            activeIcon: Icon(Icons.smart_toy),
            label: 'Agents',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.bar_chart_outlined),
            activeIcon: Icon(Icons.bar_chart),
            label: 'Usage',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.settings_outlined),
            activeIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}

/// Starts notifications when the person is signed in, and opens the history
/// when they tap a notification (or the app was opened by one).
class _PushLifecycle extends ConsumerStatefulWidget {
  const _PushLifecycle({required this.router, required this.child});
  final GoRouter router;
  final Widget child;

  @override
  ConsumerState<_PushLifecycle> createState() => _PushLifecycleState();
}

class _PushLifecycleState extends ConsumerState<_PushLifecycle> {
  StreamSubscription<void>? _taps;

  /// Saved computers that couldn't be read at start are read on coming back.
  late final AppLifecycleListener _lifecycle;

  /// A tap on a notification (or a launch by one) waits here until the person
  /// is known: the router is rebuilt every time the sign-in state changes, so
  /// going to the history while it is still loading would be undone, and a
  /// signed-out person has no history to open. The tap is held until they sign
  /// in during this run of the app; it is not kept past it.
  bool _pendingOpen = false;

  /// A tap can reach the app twice, as the launch flag and as a call (iOS does
  /// both when the app has a handler by then). Requests within this window of
  /// the last one are the same tap.
  static const _sameTap = Duration(seconds: 3);
  DateTime? _lastRequestAt;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () => unawaited(ref.read(pairedHostsProvider.notifier).rereadIfUnread()),
    );
    final platform = ref.read(pushPlatformProvider);
    _taps = platform.opened.listen((_) => _requestOpen());
    platform.takeLaunchOpen().then((opened) {
      if (opened && mounted) _requestOpen();
    });
  }

  @override
  void dispose() {
    _taps?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  void _requestOpen() {
    final now = clock.now();
    final last = _lastRequestAt;
    if (last != null && now.difference(last) <= _sameTap) return;
    _lastRequestAt = now;
    _pendingOpen = true;
    _applyPendingOpen();
  }

  void _applyPendingOpen() {
    if (!_pendingOpen) return;
    final auth = ref.read(authProvider);
    if (auth.isLoading || auth.valueOrNull != AuthStatus.authenticated) return;
    _pendingOpen = false;
    // After the frame that carries the router built for this sign-in state.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Already there, the screen is kept as it is and reads nothing by
      // itself; a tap is for a note it may not have yet.
      if (widget.router.routeInformationProvider.value.uri.path == '/notifications') {
        unawaited(ref.read(historyControllerProvider.notifier).refresh());
      } else {
        widget.router.go('/notifications');
      }
    });
    // A tap on an idle screen draws nothing by itself.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(authProvider, (_, next) {
      if (next.valueOrNull == AuthStatus.authenticated) {
        ref.read(pushControllerProvider.notifier).load();
      }
      _applyPendingOpen();
    });
    return widget.child;
  }
}
