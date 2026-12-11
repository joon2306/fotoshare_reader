import 'package:flutter/material.dart';

import '../app/app_model.dart';
import '../data/server_client.dart';
import 'setup_screen.dart';

class BoothConnectionBanner extends StatelessWidget {
  const BoothConnectionBanner({super.key, required this.app});

  final AppModel app;

  @override
  Widget build(BuildContext context) {
    final connecting = app.state == LinkState.connecting;
    return Material(
      color: Colors.amber.shade100,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              connecting ? 'Reconnecting to the booth PC…' : 'Cannot reach the Fotoshare server. Check that you are on the booth Wi-Fi.',
            ),
            Wrap(
              children: [
                TextButton(
                  onPressed: connecting ? null : app.connect,
                  child: const Text('Try again'),
                ),
                TextButton(
                  onPressed: () => scanPairingAgain(context, app),
                  child: const Text('Scan pairing QR'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A thumbnail from the server. Shows a play icon when there is none or it fails.
class VideoThumb extends StatelessWidget {
  const VideoThumb({
    super.key,
    required this.app,
    this.url,
    this.fit = BoxFit.cover,
  });

  final AppModel app;
  final Uri? url;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final placeholder = ColoredBox(
      color: Colors.grey.shade800,
      child: const Center(
        child: Icon(Icons.play_circle_outline, color: Colors.white70, size: 36),
      ),
    );
    final uri = url;
    if (uri == null) return placeholder;
    final server = app.server;
    return Image.network(
      uri.toString(),
      headers: ServerClient.appHeaders,
      fit: fit,
      gaplessPlayback: true,
      errorBuilder: (context, error, stack) {
        if (isConnectionFailure(error)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            app.reportFailure(error, source: server);
          });
        }
        return placeholder;
      },
      loadingBuilder: (context, child, progress) =>
          progress == null ? child : placeholder,
    );
  }
}

/// Small rounded label on top of a thumbnail.
class TileBadge extends StatelessWidget {
  const TileBadge({super.key, required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}

/// Shown on every screen while a recorder is not reporting. It stays until the
/// recorder reports again.
class RecorderBanner extends StatelessWidget {
  const RecorderBanner({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => SafeArea(
    bottom: false,
    child: Material(
      color: Colors.red.shade700,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Colors.white),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
