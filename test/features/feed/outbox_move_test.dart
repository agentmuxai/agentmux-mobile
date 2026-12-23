import 'package:agentmux_mobile/features/feed/send_panel.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pairing again brings every agent\'s unsent words to the new pairing', () {
    final kept = <String, String>{'old/A': 'one', 'old/B': 'two', 'other/A': 'x'};
    moveToPairing(kept, 'old', 'new');
    expect(kept, {'new/A': 'one', 'new/B': 'two', 'other/A': 'x'});
    moveToPairing(kept, 'new', 'new');
    expect(kept, hasLength(3));
  });
}
