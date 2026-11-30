import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app/app_model.dart';
import '../data/format.dart';
import '../data/models.dart';
import 'widgets.dart';

/// Shows the share QR code of one or more videos. Swipe to move to the next
/// video. Raises the screen brightness while it is open.
class QrScreen extends StatefulWidget {
  const QrScreen({
    super.key,
    required this.app,
    required this.videos,
    required this.initialIndex,
  });

  final AppModel app;
  final List<Video> videos;
  final int initialIndex;

  @override
  State<QrScreen> createState() => _QrScreenState();
}

class _QrScreenState extends State<QrScreen> {
  late final PageController _pages = PageController(
    initialPage: widget.initialIndex,
  );
  late final AppLifecycleListener _lifecycle;
  bool _checking = true;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () => unawaited(_checkConnection()),
    );
    widget.app.native.setBoostBrightness(true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_checkConnection());
    });
  }

  Future<void> _checkConnection() async {
    if (!_checking) setState(() => _checking = true);
    await widget.app.connect();
    if (mounted) setState(() => _checking = false);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.app.native.setBoostBrightness(false);
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Share QR code')),
    body: ListenableBuilder(
      listenable: widget.app,
      builder: (context, _) => PageView.builder(
        controller: _pages,
        itemCount: widget.videos.length,
        itemBuilder: (context, index) => _QrPage(
          app: widget.app,
          video: widget.videos[index],
          checking: _checking,
        ),
      ),
    ),
  );
}

class _QrPage extends StatelessWidget {
  const _QrPage({
    required this.app,
    required this.video,
    required this.checking,
  });

  final AppModel app;
  final Video video;
  final bool checking;

  @override
  Widget build(BuildContext context) {
    final shareUri = checking ? null : app.shareUri(video);
    final when = video.recordedAt;
    final size = math.min(MediaQuery.sizeOf(context).width * 0.8, 320.0);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: shareUri == null
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Reconnecting to the booth PC…',
                            textAlign: TextAlign.center,
                          ),
                          if (app.state == LinkState.offline)
                            TextButton(
                              onPressed: app.connect,
                              child: const Text('Try again'),
                            ),
                        ],
                      )
                    : Container(
                        color: Colors.white,
                        child: QrImageView(
                          data: shareUri.toString(),
                          size: size,
                          padding: const EdgeInsets.all(20),
                          backgroundColor: Colors.white,
                          // Level M or better, so a slightly damaged or glared code still scans.
                          errorCorrectionLevel: QrErrorCorrectLevel.M,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                SizedBox(
                  width: 72,
                  height: 72,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: VideoThumb(
                      app: app,
                      url: app.absolute(video.thumbnailUrl),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        video.eventName,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (when != null) Text(dayAndTime(when)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (shareUri != null)
              Text(
                'Guests join the booth Wi-Fi first, then scan this code. '
                'If the page does not open, turn off mobile data and scan again.',
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
          ],
        ),
      ),
    );
  }
}

/// Asks for the booth hotspot name and password once, then shows a Wi-Fi join QR code.
Future<void> showBoothWifi(BuildContext context, AppModel app) async {
  if (app.booth.hotspotName == null) {
    final entered = await showDialog<({String name, String password})>(
      context: context,
      builder: (_) => const _HotspotDialog(),
    );
    if (entered == null || !context.mounted) return;
    await app.saveHotspot(name: entered.name, password: entered.password);
  }
  if (!context.mounted) return;
  await Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => BoothWifiScreen(app: app)),
  );
}

class _HotspotDialog extends StatefulWidget {
  const _HotspotDialog();

  @override
  State<_HotspotDialog> createState() => _HotspotDialogState();
}

class _HotspotDialogState extends State<_HotspotDialog> {
  final _name = TextEditingController(text: 'Fotoshare Booth');
  final _password = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Booth Wi-Fi'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _name,
          decoration: const InputDecoration(labelText: 'Network name'),
        ),
        TextField(
          controller: _password,
          decoration: const InputDecoration(labelText: 'Password'),
          obscureText: true,
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          final name = _name.text.trim();
          if (name.isEmpty) return;
          Navigator.pop(context, (name: name, password: _password.text));
        },
        child: const Text('Save'),
      ),
    ],
  );
}

/// Join QR code for the booth hotspot, so Android guests can join it.
class BoothWifiScreen extends StatefulWidget {
  const BoothWifiScreen({super.key, required this.app});

  final AppModel app;

  @override
  State<BoothWifiScreen> createState() => _BoothWifiScreenState();
}

class _BoothWifiScreenState extends State<BoothWifiScreen> {
  @override
  void initState() {
    super.initState();
    widget.app.native.setBoostBrightness(true);
  }

  @override
  void dispose() {
    widget.app.native.setBoostBrightness(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final booth = widget.app.booth;
    final name = booth.hotspotName ?? '';
    final password = booth.hotspotPassword ?? '';
    final size = math.min(MediaQuery.sizeOf(context).width * 0.8, 320.0);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Booth Wi-Fi'),
        actions: [
          IconButton(
            tooltip: 'Change',
            icon: const Icon(Icons.edit),
            onPressed: () async {
              final entered =
                  await showDialog<({String name, String password})>(
                    context: context,
                    builder: (_) => const _HotspotDialog(),
                  );
              if (entered == null || !context.mounted) return;
              await widget.app.saveHotspot(
                name: entered.name,
                password: entered.password,
              );
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Expanded(
                child: Center(
                  child: Container(
                    color: Colors.white,
                    child: QrImageView(
                      data: wifiQrPayload(name, password),
                      size: size,
                      padding: const EdgeInsets.all(20),
                      backgroundColor: Colors.white,
                      errorCorrectionLevel: QrErrorCorrectLevel.M,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(name, style: Theme.of(context).textTheme.titleMedium),
              Text(password.isEmpty ? 'Open network' : 'Password: $password'),
              const SizedBox(height: 8),
              const Text(
                'Guests scan this code to join the booth Wi-Fi.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
