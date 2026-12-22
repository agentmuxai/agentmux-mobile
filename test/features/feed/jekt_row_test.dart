import 'package:agentmux_mobile/features/feed/feed_theme.dart';
import 'package:agentmux_mobile/features/feed/messages.dart';
import 'package:agentmux_mobile/features/feed/notes_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Another agent's message, closed: a sender nothing proved shows on the row,
/// by the desktop's rule (any trust that doesn't end in `-verified`, except a
/// signature that only expired).

Jekt _jekt(String trust, {String? sig}) => parseJekt(
  '[JEKT:FROM=agent1 TO=qtest TIER=coord DELIVERY=host TRUST=$trust '
  '${sig == null ? '' : 'SIG=$sig '}MSGID=m1 PRIORITY=normal TS=1791936481]\n'
  'please look\n[/JEKT]',
)!;

Future<void> _closed(WidgetTester tester, Jekt jekt) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(body: JektView(jekt: jekt, open: false)),
  ),
);

final _delivery = '${jektDeliveryIcons['host']} host';

Color? _color(WidgetTester tester, String text) =>
    tester.widget<Text>(find.text(text)).style?.color;

void main() {
  for (final trust in ['self-declared', 'network-claimed', 'unverified']) {
    testWidgets('$trust is named and marked on the closed row', (tester) async {
      await _closed(tester, _jekt(trust));
      expect(_color(tester, trust), FeedPalette.dark.warningText);
      expect(_color(tester, _delivery), FeedPalette.dark.warningText);
    });
  }

  for (final (name, trust, sig) in [
    ('a proven sender', 'host-verified', null),
    ('a signature that only expired', 'network-claimed', 'expired'),
  ]) {
    testWidgets('$name is not marked', (tester) async {
      await _closed(tester, _jekt(trust, sig: sig));
      expect(find.text(trust), findsNothing);
      expect(_color(tester, _delivery), FeedPalette.dark.secondary);
    });
  }
}
