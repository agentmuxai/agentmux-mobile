import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/logging/app_logger.dart';
import '../../core/viewer/paired_hosts_repository.dart';

/// The way out when the saved computers can't be read at all: without it no
/// computer could ever be paired again. It asks first, in place. Drawn over
/// the camera view, which is always dark.
class ForgetSavedComputers extends ConsumerStatefulWidget {
  const ForgetSavedComputers({super.key, this.onForgotten});

  final VoidCallback? onForgotten;

  @override
  ConsumerState<ForgetSavedComputers> createState() => _ForgetSavedComputersState();
}

class _ForgetSavedComputersState extends ConsumerState<ForgetSavedComputers> {
  bool _asking = false;
  String? _said;

  Future<void> _forget() async {
    String said;
    try {
      await ref.read(pairedHostsProvider.notifier).forgetAll();
      said = 'Forgotten. Show a new code on the computer and scan it.';
      if (mounted) widget.onForgotten?.call();
    } catch (e) {
      AppLogger.log('Could not forget the saved computers: ${e.runtimeType}', name: 'PairedHosts');
      said = "This phone couldn't remove them. Reinstall the app.";
    }
    if (mounted) setState(() => _said = said);
  }

  @override
  Widget build(BuildContext context) {
    const white = TextStyle(color: Colors.white, fontSize: 13);
    if (_said case final said?) {
      return Text(said, textAlign: TextAlign.center, style: white);
    }
    if (!_asking) {
      return TextButton(
        onPressed: () => setState(() => _asking = true),
        child: const Text('Forget saved computers'),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'This removes every paired computer from this phone. You pair each one again.',
          textAlign: TextAlign.center,
          style: white,
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TextButton(onPressed: () => setState(() => _asking = false), child: const Text('Cancel')),
            TextButton(onPressed: _forget, child: const Text('Forget them')),
          ],
        ),
      ],
    );
  }
}
