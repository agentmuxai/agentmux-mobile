import 'package:agentmux_mobile/core/api/api_provider.dart';
import 'package:agentmux_mobile/core/api/muxbus_client.dart';
import 'package:agentmux_mobile/core/auth/auth_provider.dart';
import 'package:agentmux_mobile/core/billing/billing_provider.dart';
import 'package:agentmux_mobile/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_fakes.dart';

void main() {
  testWidgets('an owner account is not called metered', (tester) async {
    final auth = FakeAuthRepository(signedIn: true, email: 'person@example.test');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(auth),
          muxbusClientProvider.overrideWithValue(
            MuxbusClient(auth, httpClientAdapter: RouteAdapter(const {})),
          ),
          billingTierProvider.overrideWith((ref) => 'owner'),
        ],
        child: MaterialApp.router(
          routerConfig: GoRouter(
            initialLocation: '/settings',
            routes: [GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen())],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('This account is not billed'), findsOneWidget);
    expect(find.text('Pay-as-you-go'), findsNothing);
    expect(find.textContaining('Metered'), findsNothing);
  });
}
