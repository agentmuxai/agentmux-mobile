import 'package:agentmux_mobile/core/api/cloud_refusal.dart';
import 'package:agentmux_mobile/shared/widgets/cloud_refusal_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _words =
    'You have used your free workspace time for December. It comes back on January 1.';

CloudRefusal _refusal({
  CloudRefusalKind kind = CloudRefusalKind.allowance,
  String message = _words,
  DateTime? nextReset,
}) => CloudRefusal(kind: kind, message: message, nextReset: nextReset);

Future<void> _open(WidgetTester tester, CloudRefusal refusal) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder:
            (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showCloudRefusalSheet(context, refusal),
                  child: const Text('open'),
                ),
              ),
            ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows the Cloud\'s words verbatim and the reset date', (
    tester,
  ) async {
    await _open(tester, _refusal(nextReset: DateTime.utc(2027, 1, 1)));
    expect(find.text(_words), findsOneWidget);
    expect(find.text('Back on January 1, 2027 (UTC)'), findsOneWidget);
  });

  testWidgets('has no date line when the Cloud gave none', (tester) async {
    await _open(tester, _refusal());
    expect(find.text(_words), findsOneWidget);
    expect(find.textContaining('Back on'), findsNothing);
  });

  testWidgets('a pause on the Cloud\'s side says only what the Cloud said', (
    tester,
  ) async {
    const paused =
        'Free workspaces are paused for today. This is on our side, not your allowance. Try again after midnight UTC.';
    await _open(
      tester,
      _refusal(
        kind: CloudRefusalKind.capacity,
        message: paused,
        nextReset: DateTime.utc(2026, 12, 9),
      ),
    );
    expect(find.text(paused), findsOneWidget);
  });

  testWidgets('sells nothing and never says "quota": one OK button, no link', (
    tester,
  ) async {
    await _open(tester, _refusal(nextReset: DateTime.utc(2027, 1, 1)));
    final sheet = find.byType(CloudRefusalSheet);
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.byType(FilledButton)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.byType(TextButton)),
      findsNothing,
    );
    expect(
      find.descendant(of: sheet, matching: find.byType(OutlinedButton)),
      findsNothing,
    );
    final texts = tester.widgetList<Text>(
      find.descendant(of: sheet, matching: find.byType(Text)),
    );
    for (final t in texts) {
      final s = (t.data ?? '').toLowerCase();
      expect(s, isNot(contains('quota')));
      expect(s, isNot(contains('credit')));
      expect(s, isNot(contains('upgrade')));
    }
    expect(find.text('OK'), findsOneWidget);
  });

  testWidgets('OK closes it', (tester) async {
    await _open(tester, _refusal());
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.byType(CloudRefusalSheet), findsNothing);
  });

  testWidgets('several refusals together show one sheet', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            ctx = context;
            return const Scaffold(body: SizedBox());
          },
        ),
      ),
    );
    showCloudRefusalSheet(ctx, _refusal());
    showCloudRefusalSheet(ctx, _refusal(message: 'Another.'));
    await tester.pumpAndSettle();
    expect(find.byType(CloudRefusalSheet), findsOneWidget);
    expect(find.text('Another.'), findsNothing);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
  });
}
