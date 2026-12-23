import 'dart:async';

import 'package:agentmux_mobile/core/viewer/paired_host.dart';
import 'package:agentmux_mobile/core/viewer/paired_hosts_repository.dart';
import 'package:agentmux_mobile/core/viewer/pairing_service.dart';
import 'package:agentmux_mobile/core/viewer/scanned_code.dart';
import 'package:agentmux_mobile/core/viewer/viewer_client.dart';
import 'package:agentmux_mobile/features/discovery/qr_scan_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/viewer/viewer_fakes.dart';

/// Every pairing waits for the test to say how it failed.
class _HeldPairing extends Fake implements PairingService {
  Completer<PairedHost>? held;
  var asked = 0;

  @override
  Future<PairedHost> pair(PairCode code, {String? deviceName}) {
    asked++;
    return (held = Completer<PairedHost>()).future;
  }
}

void main() {
  final code = 'agentmux://pair?v=1&host=192.0.2.20&port=4000&fp=${'a' * 64}&code=ABCDEFGH23';

  Future<_HeldPairing> open(WidgetTester tester) async {
    final pairing = _HeldPairing();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secureStoreProvider.overrideWithValue(InMemorySecureStore()),
          pairingServiceProvider.overrideWithValue(pairing),
        ],
        child: const MaterialApp(home: QrScanScreen()),
      ),
    );
    return pairing;
  }

  Future<void> scan(WidgetTester tester, [String? raw]) async {
    tester
        .widget<MobileScanner>(find.byType(MobileScanner))
        .onDetect!(BarcodeCapture(barcodes: [Barcode(rawValue: raw ?? code)]));
    await tester.pump();
    await tester.pump();
  }

  Future<void> fail(WidgetTester tester, _HeldPairing pairing, PairingFailure failure) async {
    pairing.held!.completeError(PairingException(failure));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('the offer to forget stays while the code is read again', (tester) async {
    final pairing = await open(tester);
    await scan(tester);
    await fail(tester, pairing, PairingFailure.savedUnreadable);
    await tester.tap(find.text('Forget saved computers'));
    await tester.pump();

    // There is no camera here, so starting it a second time throws, out of a
    // call nothing awaits: the zone takes that one and nothing else.
    await runZonedGuarded(
      // Another code: the one that failed is not read again by itself.
      () => scan(tester, code.replaceFirst('ABCDEFGH23', 'ABCDEFGH24')),
      (e, s) {
        if (e is! MobileScannerException) Error.throwWithStackTrace(e, s);
      },
    );
    expect(find.text('Forget them'), findsOneWidget, reason: 'still being asked');
    await fail(tester, pairing, PairingFailure.unreachable);
    expect(find.text('Forget them'), findsOneWidget, reason: 'nothing was forgotten');
  });

  testWidgets('a pairing that could not be saved closes the scanner with it', (tester) async {
    final pairing = _HeldPairing();
    PairedHost? got;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secureStoreProvider.overrideWithValue(InMemorySecureStore()),
          pairingServiceProvider.overrideWithValue(pairing),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => got = await showQrScanScreen(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await scan(tester);
    final paired = testPairedHost(id: 'kept');
    pairing.held!.completeError(PairingException(PairingFailure.notSaved, paired: paired));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(QrScanScreen), findsNothing);
    expect(got, same(paired));
    expect(find.textContaining('could not save it'), findsOneWidget);
  });

  testWidgets('a code that failed is not tried again by itself', (tester) async {
    final pairing = await open(tester);
    await scan(tester);
    await fail(tester, pairing, PairingFailure.unreachable);
    final said = const PairingException(PairingFailure.unreachable).message;

    // The camera still sees it.
    await scan(tester);
    expect(pairing.asked, 1);
    expect(find.text(said), findsOneWidget);

    await runZonedGuarded(
      () async {
        await tester.tap(find.text('Try again'));
        await tester.pump();
        await tester.pump();
      },
      (e, s) {
        if (e is! MobileScannerException) Error.throwWithStackTrace(e, s);
      },
    );
    expect(pairing.asked, 2);
  });

  testWidgets('forgetting does not send the spent code again', (tester) async {
    final pairing = await open(tester);
    await scan(tester);
    await fail(tester, pairing, PairingFailure.savedUnreadable);
    await tester.tap(find.text('Forget saved computers'));
    await tester.pump();
    await tester.tap(find.text('Forget them'));
    await tester.pump();
    await tester.pump();

    // The camera still sees it, and the computer has taken it.
    await scan(tester);

    expect(pairing.asked, 1);
    expect(find.textContaining('Forgotten'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('only a code that could still work is offered again', (tester) async {
    final pairing = await open(tester);
    await scan(tester);
    await fail(tester, pairing, PairingFailure.codeRejected);

    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('another kind of code takes the offer to try again away', (tester) async {
    final pairing = await open(tester);
    await scan(tester);
    await fail(tester, pairing, PairingFailure.unreachable);
    expect(find.text('Try again'), findsOneWidget);

    await runZonedGuarded(
      () => scan(tester, 'https://example.test'),
      (e, s) {
        if (e is! MobileScannerException) Error.throwWithStackTrace(e, s);
      },
    );

    expect(find.textContaining("isn't a valid AgentMux pairing code"), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('after forgetting, the next scan takes the offer away', (tester) async {
    final pairing = await open(tester);
    await scan(tester);
    await fail(tester, pairing, PairingFailure.savedUnreadable);
    await tester.tap(find.text('Forget saved computers'));
    await tester.pump();
    await tester.tap(find.text('Forget them'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Forgotten'), findsOneWidget);

    await scan(tester, code.replaceFirst('ABCDEFGH23', 'ABCDEFGH24'));
    expect(find.textContaining('Forgotten'), findsNothing);
    expect(find.text('Forget saved computers'), findsNothing);
  });
}
