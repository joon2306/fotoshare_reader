import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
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
    this.videosListenable,
  });

  final AppModel app;
  final List<Video> videos;
  final int initialIndex;
  final ValueListenable<List<Video>>? videosListenable;

  @override
  State<QrScreen> createState() => _QrScreenState();
}

class _QrScreenState extends State<QrScreen> {
  late final PageController _pages = PageController(
    initialPage: widget.initialIndex,
  );
  late final AppLifecycleListener _lifecycle;
  bool _checking = true;
  bool _useLocalWifi = false;
  late int _currentIndex = widget.initialIndex;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () => unawaited(_checkConnection()),
    );
    widget.app.native.setBoostBrightness(true);
    _prioritize(_currentIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_checkConnection());
    });
  }

  List<Video> get _currentVideos => widget.videosListenable?.value ?? widget.videos;

  void _prioritize(int index) {
    final list = _currentVideos;
    if (index < 0 || index >= list.length) return;
    final video = list[index];
    if (video.cloudShareUrl != null) {
      final server = widget.app.server;
      if (server != null) {
        unawaited(server.prioritizeCloudUpload(video.id));
      }
    }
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
  Widget build(BuildContext context) {
    final listenable = widget.videosListenable;
    Widget buildScaffold(List<Video> videos) {
      final currentVideo =
          (_currentIndex >= 0 && _currentIndex < videos.length)
          ? videos[_currentIndex]
          : null;
      final hasCloud = currentVideo?.cloudShareUrl != null;

      return Scaffold(
        appBar: AppBar(
          title: const Text('Share QR code'),
          actions: [
            if (hasCloud)
              TextButton(
                onPressed: () => setState(() => _useLocalWifi = !_useLocalWifi),
                child: Text(
                  _useLocalWifi ? 'Use Cloud QR' : 'Use Booth Wi-Fi QR instead',
                ),
              ),
          ],
        ),
        body: ListenableBuilder(
          listenable: widget.app,
          builder: (context, _) => PageView.builder(
            controller: _pages,
            itemCount: videos.length,
            onPageChanged: (index) {
              setState(() => _currentIndex = index);
              _prioritize(index);
            },
            itemBuilder: (context, index) => _QrPage(
              app: widget.app,
              video: videos[index],
              checking: _checking,
              useLocalWifi: _useLocalWifi,
            ),
          ),
        ),
      );
    }

    if (listenable == null) {
      return buildScaffold(widget.videos);
    }
    return ValueListenableBuilder<List<Video>>(
      valueListenable: listenable,
      builder: (context, videos, _) => buildScaffold(videos),
    );
  }
}

String? _cloudStatusLabel(String? status) => switch (status) {
  'queued' || 'transcoding' || 'uploading' =>
    'Syncing to cloud… (guest can scan now)',
  'ready' => 'Ready online',
  'failed' =>
    'PC offline — guest can scan now; video will appear once PC is online',
  _ => null,
};

class _QrPage extends StatelessWidget {
  const _QrPage({
    required this.app,
    required this.video,
    required this.checking,
    required this.useLocalWifi,
  });

  final AppModel app;
  final Video video;
  final bool checking;
  final bool useLocalWifi;

  @override
  Widget build(BuildContext context) {
    final useCloud = video.cloudShareUrl != null && !useLocalWifi;
    final qrData = useCloud
        ? video.cloudShareUrl
        : (checking ? null : app.shareUri(video)?.toString());
    final statusLabel = useCloud ? _cloudStatusLabel(video.cloudStatus) : null;
    final when = video.recordedAt;
    final size = math.min(MediaQuery.sizeOf(context).width * 0.8, 320.0);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: qrData == null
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
                          data: qrData,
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
            if (statusLabel != null) ...[
              const SizedBox(height: 8),
              Chip(label: Text(statusLabel)),
            ],
            const SizedBox(height: 8),
            if (qrData != null)
              Text(
                useCloud
                    ? 'Guests scan with their camera using their own mobile data — no Wi-Fi needed.'
                    : 'Guests join the booth Wi-Fi first, then scan this code. '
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
