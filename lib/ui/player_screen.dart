import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../app/app_model.dart';
import '../data/models.dart';
import '../data/server_client.dart';
import 'qr_screen.dart';
import 'video_actions.dart';
import 'widgets.dart';

/// Full-screen playback. Swipe left or right to move through the event.
///
/// Pops with the ids of the videos deleted (or found missing) on the way, so
/// the gallery can drop them.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.app,
    required this.eventId,
    required this.videos,
    required this.initialIndex,
  });

  final AppModel app;
  final String eventId;
  final List<Video> videos;
  final int initialIndex;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late int _index = widget.initialIndex;
  late final PageController _pages = PageController(
    initialPage: widget.initialIndex,
  );
  VideoPlayerController? _controller;
  String? _unavailable;
  bool _retryable = false;
  bool _playedFromCache = false;
  int _loadToken = 0;
  final _removed = <String>{};

  AppModel get app => widget.app;
  Video get _video => widget.videos[_index];

  @override
  void initState() {
    super.initState();
    unawaited(_load(_index));
  }

  @override
  void dispose() {
    _controller?.dispose();
    _pages.dispose();
    super.dispose();
  }

  /// Plays from the device copy when there is one, otherwise streams from the PC.
  Future<void> _load(int index, {bool stream = false}) async {
    final token = ++_loadToken;
    final previous = _controller;
    _controller = null;
    await previous?.dispose();
    if (!mounted || token != _loadToken) return;
    setState(() {
      _unavailable = null;
      _retryable = false;
    });

    final video = widget.videos[index];
    final entry = stream ? null : app.cache.entry(video.id);
    final server = app.server;
    _playedFromCache = entry != null;
    final VideoPlayerController controller;
    if (entry != null) {
      controller = VideoPlayerController.file(app.cache.fileOf(entry));
    } else {
      final uri = app.absolute(video.streamUrl);
      if (uri == null) {
        _showPlaybackFailure();
        return;
      }
      controller = VideoPlayerController.networkUrl(
        uri,
        httpHeaders: ServerClient.appHeaders,
      );
    }

    try {
      await controller.initialize();
    } catch (error) {
      await controller.dispose();
      await _playbackFailed(token, video, server, error);
      return;
    }
    if (!mounted || token != _loadToken) {
      await controller.dispose();
      return;
    }
    setState(() => _controller = controller);
    controller.addListener(() {
      if (controller.value.hasError) {
        unawaited(
          Future<void>.microtask(
            () => _stopFailedPlayback(token, video, server, controller),
          ),
        );
      }
    });
    try {
      await controller.play();
    } catch (_) {
      await _stopFailedPlayback(token, video, server, controller);
    }
  }

  Future<void> _stopFailedPlayback(
    int token,
    Video video,
    ServerClient? server,
    VideoPlayerController controller,
  ) async {
    if (!mounted ||
        token != _loadToken ||
        !identical(_controller, controller)) {
      return;
    }
    setState(() => _controller = null);
    final error = StateError(
      controller.value.errorDescription ?? 'Playback failed',
    );
    await controller.dispose();
    await _playbackFailed(token, video, server, error);
  }

  Future<void> _playbackFailed(
    int token,
    Video video,
    ServerClient? source,
    Object error,
  ) async {
    if (!mounted || token != _loadToken) return;
    if (source != null && identical(source, app.server)) {
      try {
        final missing = await source.videoIsMissing(video.streamUrl);
        if (!mounted || token != _loadToken) return;
        if (missing && identical(source, app.server)) {
          setState(() {
            _removed.add(video.id);
            _unavailable = 'This video is no longer available';
          });
          return;
        }
      } catch (_) {
        // The probe reports connection errors through ServerClient.
      }
      app.reportFailure(error, source: source, recheck: true);
    }
    if (mounted && token == _loadToken) _showPlaybackFailure();
  }

  void _showPlaybackFailure() {
    setState(() {
      _unavailable = 'Could not play this video. Check the booth Wi-Fi.';
      _retryable = true;
    });
  }

  Future<void> _retry() async {
    final stream = _playedFromCache;
    if (!app.online) {
      await app.connect();
    }
    if (mounted) await _load(_index, stream: stream && app.online);
  }

  void _onPageChanged(int index) {
    _index = index;
    unawaited(_load(index));
  }

  Future<void> _delete() async {
    final video = _video;
    if (!await confirmDelete(context, count: 1) || !mounted) return;
    final deleted = await deleteVideos(context, app, [video]);
    if (deleted.isEmpty || !mounted) return;
    _removed.addAll(deleted);
    Navigator.of(context).pop(_removed.toList());
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) Navigator.of(context).pop(_removed.toList());
    },
    child: Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(_video.eventName, style: const TextStyle(fontSize: 16)),
        leading: BackButton(
          onPressed: () => Navigator.of(context).pop(_removed.toList()),
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _pages,
              itemCount: widget.videos.length,
              onPageChanged: _onPageChanged,
              itemBuilder: (context, index) => index == _index
                  ? _playerArea()
                  : Center(
                      child: AspectRatio(
                        aspectRatio: 16 / 9,
                        child: VideoThumb(
                          app: app,
                          url: app.absolute(widget.videos[index].thumbnailUrl),
                        ),
                      ),
                    ),
            ),
          ),
          _controls(),
        ],
      ),
    ),
  );

  Widget _playerArea() {
    final message = _unavailable;
    if (message != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                message,
                style: const TextStyle(color: Colors.white),
                textAlign: TextAlign.center,
              ),
              if (_retryable)
                TextButton(onPressed: _retry, child: const Text('Retry')),
            ],
          ),
        ),
      );
    }
    final controller = _controller;
    if (controller == null) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }
    final aspect = controller.value.aspectRatio > 0
        ? controller.value.aspectRatio
        : 16 / 9;
    return GestureDetector(
      onTap: () =>
          controller.value.isPlaying ? controller.pause() : controller.play(),
      child: Center(
        child: AspectRatio(aspectRatio: aspect, child: VideoPlayer(controller)),
      ),
    );
  }

  Widget _controls() {
    final controller = _controller;
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (controller != null)
              ListenableBuilder(
                listenable: controller,
                builder: (context, _) {
                  final playing = controller.value.isPlaying;
                  return Row(
                    children: [
                      IconButton(
                        color: Colors.white,
                        icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                        onPressed: () =>
                            playing ? controller.pause() : controller.play(),
                      ),
                      Expanded(
                        child: VideoProgressIndicator(
                          controller,
                          allowScrubbing: true,
                          colors: const VideoProgressColors(
                            playedColor: Colors.white,
                            bufferedColor: Colors.white38,
                            backgroundColor: Colors.white12,
                          ),
                        ),
                      ),
                      const Icon(
                        Icons.volume_up,
                        color: Colors.white,
                        size: 20,
                      ),
                      SizedBox(
                        width: 90,
                        child: Slider(
                          value: controller.value.volume,
                          onChanged: (value) => controller.setVolume(value),
                        ),
                      ),
                    ],
                  );
                },
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _action(Icons.ios_share, 'AirDrop', () {
                  unawaited(
                    sendWithAirDrop(
                      context,
                      app,
                      eventId: widget.eventId,
                      videos: [_video],
                    ),
                  );
                }),
                _action(Icons.qr_code_2, 'QR', () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => QrScreen(
                        app: app,
                        videos: widget.videos,
                        initialIndex: _index,
                      ),
                    ),
                  );
                }),
                _action(
                  Icons.delete_outline,
                  'Delete',
                  () => unawaited(_delete()),
                  color: Colors.red.shade300,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _action(
    IconData icon,
    String label,
    VoidCallback onPressed, {
    Color color = Colors.white,
  }) => TextButton.icon(
    style: TextButton.styleFrom(foregroundColor: color),
    onPressed: onPressed,
    icon: Icon(icon),
    label: Text(label),
  );
}
