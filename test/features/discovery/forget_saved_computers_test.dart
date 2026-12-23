import 'package:agentmux_mobile/core/viewer/paired_hosts_repository.dart';
import 'package:agentmux_mobile/features/discovery/forget_saved_computers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/viewer/viewer_fakes.dart';

void main() {
  testWidgets('forgetting asks first, then removes the saved list', (tester) async {
    final store = InMemorySecureStore()
      ..values[PairedHostsRepository.storageKey] = 'unreadable';
    await tester.pumpWidget(
      ProviderScope(
        overrides: [secureStoreProvider.overrideWithValue(store)],
        child: const MaterialApp(home: Scaffold(body: ForgetSavedComputers())),
      ),
    );
    await tester.tap(find.text('Forget saved computers'));
    await tester.pump();
    expect(store.values, isNotEmpty, reason: 'asked first');
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.tap(find.text('Forget saved computers'));
    await tester.pump();
    await tester.tap(find.text('Forget them'));
    await tester.pumpAndSettle();
    expect(store.values, isEmpty);
    expect(find.textContaining('Forgotten'), findsOneWidget);
  });
}
