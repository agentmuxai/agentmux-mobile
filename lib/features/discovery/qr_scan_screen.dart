import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/deeplinks/open.dart';
import '../../core/deeplinks/providers.dart';
import '../../core/discovery/discovery_provider.dart';
import '../../core/viewer/paired_host.dart';
import '../../core/viewer/pairing_service.dart';
import '../../core/viewer/scanned_code.dart';
import '../../core/viewer/viewer_client.dart';
import '../../shared/theme/app_theme.dart';
import '../../shared/widgets/adaptive.dart';
import 'forget_saved_computers.dart';

/// Scans an AgentMux QR code and acts on it:
///
/// - `agentmux://pair?v=1&...` pairs this device with the computer that shows
///   it (`SPEC_AGENT_STATUS_AND_LIVE_PANE_FEED_2026_10_07.md` 13.2), over TLS
///   pinned to the code's fingerprint, and pops with the new [PairedHost].
/// - `agentmux://connect?host=<ip>&port=<port>&token=<key>` connects to the
///   LAN instance it describes: the QR-code fallback for [ManualAddSheet],
///   same `addManual` call.
class QrScanScreen extends ConsumerStatefulWidget {
  const QrScanScreen({super.key});

  @override
  ConsumerState<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends ConsumerState<QrScanScreen> {
  final _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  // True while we're validating/connecting to a scanned code — guards
  // against onDetect firing again for the same or a subsequent frame.
  bool _connecting = false;
  String? _error;

  /// The saved computers can't be read: offer to forget them. The offer
  /// stays through later scans until they have been forgotten.
  bool _unreadable = false;
  bool _forgotten = false;

  /// The code that just failed. The camera goes on seeing it, and trying it
  /// again by itself hides why it failed and counts against the computer's
  /// limit of wrong codes: only a tap, or another code, goes on.
  String? _failed;

  /// Whether trying [_failed] again could work: the computer may not have
  /// taken it. A refused or spent code needs a new one.
  bool _canRetry = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // Returned by [_deepLinkNotice] when the code was a link this app opened.
  static const _handled = '';

  /// A scanned `agentmux://` link that is not a pairing code is a deep link:
  /// open it when this app has the place, otherwise say why not and what would
  /// work. Null when the code is not a deep link at all.
  Future<String?> _deepLinkNotice(String raw) async {
    if (!raw.trim().startsWith('agentmux://')) return null;
    final DeepLinkOpener opener;
    try {
      opener = await ref.read(deepLinkOpenerProvider.future);
    } catch (_) {
      return 'This app could not read that link.';
    }
    switch (opener.open(raw)) {
      case DeepLinkOpened(:final location):
        if (!mounted) return _handled;
        final router = GoRouter.of(context);
        Navigator.of(context).pop();
        router.go(location);
        return _handled;
      case DeepLinkRefused(:final message):
        return message;
    }
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_connecting) return;

    final raw = capture.barcodes
        .map((b) => b.rawValue)
        .firstWhere((v) => v != null && v.isNotEmpty, orElse: () => null);
    if (raw == null || raw == _failed) return;
    await _use(raw);
  }

  Future<void> _use(String raw) async {
    if (_connecting) return;
    final parsed = parseScannedCode(raw);
    if (parsed == null) {
      // Hold the guard across the await, so a second detection of the same
      // code cannot open the link (and pop this screen) twice. It stays held
      // once the link opened: the screen is on its way out.
      _connecting = true;
      final notice = await _deepLinkNotice(raw);
      if (!mounted || notice == _handled) return;
      setState(() {
        _connecting = false;
        _canRetry = false;
        _error = notice ?? 'That QR code isn\'t a valid AgentMux pairing code.';
      });
      return;
    }

    setState(() {
      _connecting = true;
      _error = null;
      _failed = null;
      _canRetry = false;
      if (_forgotten) _unreadable = _forgotten = false;
    });
    await _controller.stop();

    try {
      switch (parsed) {
        case PairCode():
          PairedHost paired;
          String said;
          try {
            paired = await ref.read(pairingServiceProvider).pair(parsed);
            said = 'Paired with ${paired.hostname}';
          } on PairingException catch (e) {
            // Made but not written down: a pairing until the app closes.
            final kept = e.paired;
            if (kept == null) rethrow;
            paired = kept;
            said = e.message;
          }
          if (!mounted) return;
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(said)));
          Navigator.of(context).pop(paired);
        case ConnectCode(:final host, :final port, :final token):
          await ref
              .read(discoveryProvider.notifier)
              .addManual(host, port, token);
          if (mounted) Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _connecting = false;
          _failed = raw;
          _canRetry = e is! PairingException || e.failure == PairingFailure.unreachable;
          if (e is PairingException && e.failure == PairingFailure.savedUnreadable) {
            _unreadable = true;
          }
          _error =
              e is PairingException
                  ? e.message
                  : 'Could not connect — check the code and try again.';
        });
        await _controller.start();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBarInset(
        child: AppBar(
          title: const Text('Scan QR code'),
          actions: [
            IconButton(
              icon: ValueListenableBuilder(
                valueListenable: _controller,
                builder: (context, state, child) {
                  return switch (state.torchState) {
                    TorchState.on => const Icon(Icons.flash_on),
                    TorchState.off => const Icon(Icons.flash_off),
                    TorchState.auto => const Icon(Icons.flash_auto),
                    TorchState.unavailable => const Icon(Icons.flash_off),
                  };
                },
              ),
              onPressed: () => _controller.toggleTorch(),
            ),
          ],
        ),
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => _CameraErrorView(error: error),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black87],
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Point your camera at the "Pair a device" QR code\nshown by AgentMux on your computer.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, fontSize: 13),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      // The camera view is always dark: the dark mode's red.
                      style: TextStyle(
                        color: AppPalette.dark.error,
                        fontSize: 13,
                      ),
                    ),
                  ],
                  if (_canRetry)
                    TextButton(
                      onPressed: () => _use(_failed!),
                      style: TextButton.styleFrom(foregroundColor: Colors.white),
                      child: const Text('Try again'),
                    ),
                  // Keyed: the rows around it come and go while it asks.
                  if (_unreadable)
                    ForgetSavedComputers(
                      key: const ValueKey('forget-saved'),
                      onForgotten: () => _forgotten = true,
                    ),
                  if (_connecting) ...[
                    const SizedBox(height: 16),
                    const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CameraErrorView extends StatelessWidget {
  const _CameraErrorView({required this.error});
  final MobileScannerException error;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.videocam_off, size: 48, color: Colors.white38),
          const SizedBox(height: 16),
          Text(
            'Camera unavailable: ${error.errorDetails?.message ?? error.errorCode}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
        ],
      ),
    );
  }
}

/// Opens the scanner; completes with the new pairing when a pair code was
/// scanned, null otherwise.
Future<PairedHost?> showQrScanScreen(BuildContext context) async {
  final result = await Navigator.of(
    context,
  ).push<Object?>(MaterialPageRoute(builder: (_) => const QrScanScreen()));
  return result is PairedHost ? result : null;
}
