import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../app/app_model.dart';

Future<void> scanPairingQr(BuildContext context, AppModel app) async {
  final raw = await Navigator.push<String>(
    context,
    MaterialPageRoute(builder: (_) => const ScanPairingScreen()),
  );
  if (raw != null && context.mounted) await app.pair(raw);
}

String pairingError(Object error) => error is FormatException
    ? error.message
    : 'Pairing failed. Join the booth Wi-Fi and scan the code again.';

Future<void> scanPairingAgain(BuildContext context, AppModel app) async {
  try {
    await scanPairingQr(context, app);
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(pairingError(error))));
    }
  }
}

/// First run: pair the Reader with the booth PC by scanning its QR code.
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key, required this.app});

  final AppModel app;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _scan() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await scanPairingQr(context, widget.app);
    } catch (error) {
      if (mounted) setState(() => _error = pairingError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Fotoshare Reader')),
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.qr_code_scanner, size: 72),
            const SizedBox(height: 16),
            Text(
              'Pair with the booth PC',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            if (widget.app.pairingLost)
              const Text(
                'This device is no longer paired. Scan the pairing QR code on the PC.',
                textAlign: TextAlign.center,
              )
            else
              const Text(
                'Join the booth Wi-Fi, open "Pair a device" on the PC, then scan the pairing QR code.',
                textAlign: TextAlign.center,
              ),
            const SizedBox(height: 24),
            if (_error != null) ...[
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              const SizedBox(height: 16),
            ],
            FilledButton.icon(
              onPressed: _busy ? null : _scan,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.qr_code),
              label: const Text('Scan pairing QR'),
            ),
          ],
        ),
      ),
    ),
  );
}

class ScanPairingScreen extends StatefulWidget {
  const ScanPairingScreen({super.key});

  @override
  State<ScanPairingScreen> createState() => _ScanPairingScreenState();
}

class _ScanPairingScreenState extends State<ScanPairingScreen> {
  bool _done = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scan pairing QR')),
    body: MobileScanner(
      onDetect: (capture) {
        if (_done || capture.barcodes.isEmpty) return;
        final value = capture.barcodes.first.rawValue;
        if (value == null) return;
        _done = true;
        Navigator.pop(context, value);
      },
      errorBuilder: (context, error, child) => const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'The camera is unavailable. Allow camera access for Fotoshare Reader in Settings.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    ),
  );
}
