import 'dart:async';

import 'package:flutter/material.dart';

import '../app/app_model.dart';
import '../data/format.dart';
import '../data/models.dart';
import '../data/server_client.dart';
import 'player_screen.dart';
import 'qr_screen.dart';
import 'video_actions.dart';
import 'widgets.dart';

/// Videos of one event, newest first. Supports live updates, paging, selection,
/// AirDrop, deletion and jumping to a time of day.
class GalleryScreen extends StatefulWidget {
  const GalleryScreen({
    super.key,
    required this.app,
    required this.eventId,
    required this.eventName,
  });

  final AppModel app;
  final String eventId;
  final String eventName;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  static const _gap = 4.0;

  final _scroll = ScrollController();
  List<Video> _videos = [];
  final ValueNotifier<List<Video>> _videosNotifier = ValueNotifier(const []);

  /// How many leading entries of [_videos] came from the newest server page.
  /// Live updates replace only those, so loaded older pages are kept.
  int _firstPageCount = 0;
  String? _nextToken;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  final _newIds = <String>{};
  final _selected = <String>{};
  bool _selecting = false;
  double _gridWidth = 0;

  StreamSubscription<Map<String, dynamic>>? _live;
  Timer? _liveRetry;
  bool _disposed = false;
  int _refreshVersion = 0;
  int _pagingVersion = 0;
  bool _resetOnRefresh = true;
  late LinkState _lastState = app.state;
  ServerClient? _lastServer;
  Uri? _pageAddress;
  ({List<Video> videos, int firstPageCount, double? offset})? _offlinePages;

  AppModel get app => widget.app;

  int get _columns => _gridWidth >= 900
      ? 6
      : _gridWidth >= 700
      ? 5
      : _gridWidth >= 360
      ? 3
      : 2;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _lastState = app.state;
    _lastServer = app.server;
    app.addListener(_onAppChanged);
    unawaited(_refresh(reset: true));
    _startLive();
  }

  @override
  void dispose() {
    _disposed = true;
    app.removeListener(_onAppChanged);
    _scroll.dispose();
    _videosNotifier.dispose();
    _stopLive();
    super.dispose();
  }

  void _onAppChanged() {
    final server = app.server;
    if (_lastState == app.state && identical(_lastServer, server)) return;
    _lastState = app.state;
    _lastServer = server;
    _stopLive();
    ++_pagingVersion;
    _loadingMore = false;
    if (app.state == LinkState.connecting) {
      ++_refreshVersion;
      setState(() => _loading = false);
      return;
    }
    if (!app.online || server == null) {
      if (_pageAddress != null && app.state == LinkState.offline) {
        _offlinePages ??= (
          videos: _videos,
          firstPageCount: _firstPageCount,
          offset: _scroll.hasClients ? _scroll.offset : null,
        );
      }
      _loadFromCache();
      return;
    }

    final sameAddress = server.address == _pageAddress;
    if (sameAddress) _resetOnRefresh = false;
    final savedPages = _offlinePages;
    _offlinePages = null;
    if (sameAddress && savedPages != null) {
      _videos = savedPages.videos;
      _firstPageCount = savedPages.firstPageCount;
      final offset = savedPages.offset;
      if (offset != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              !identical(server, app.server) ||
              !_scroll.hasClients) {
            return;
          }
          _scroll.jumpTo(
            offset.clamp(0.0, _scroll.position.maxScrollExtent).toDouble(),
          );
        });
      }
    }
    unawaited(_refresh(reset: !sameAddress));
    _startLive();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.extentAfter < 800) unawaited(_loadMore());
  }

  /// Loads the newest page. [reset] drops loaded older pages (pull to refresh).
  /// Otherwise the newest page is merged in (live updates).
  Future<void> _refresh({required bool reset, bool showSpinner = true}) async {
    final version = ++_refreshVersion;
    final server = app.server;
    if (!app.online || server == null) {
      _loadFromCache();
      return;
    }
    if (reset) {
      ++_pagingVersion;
      _loadingMore = false;
      _resetOnRefresh = true;
    }
    if (showSpinner && mounted) setState(() => _loading = _videos.isEmpty);
    try {
      final page = await server.listVideos(widget.eventId);
      if (!mounted ||
          version != _refreshVersion ||
          !identical(server, app.server)) {
        return;
      }
      setState(() {
        final pageIds = {for (final v in page.videos) v.id};
        final previous = {for (final v in _videos) v.id};
        if (previous.isNotEmpty) {
          for (final video in page.videos) {
            if (!previous.contains(video.id)) _newIds.add(video.id);
          }
        }
        final keep = !_resetOnRefresh && _videos.isNotEmpty;
        _resetOnRefresh = false;
        final rest = keep
            ? _videos
                  .skip(_firstPageCount)
                  .where((v) => !pageIds.contains(v.id))
                  .toList()
            : <Video>[];
        _videos = [...page.videos, ...rest];
        _pageAddress = server.address;
        _firstPageCount = page.videos.length;
        if (keep) {
          // Offsets count from the newest video, so the next page starts after
          // everything loaded so far.
          final more = page.nextPageToken != null || rest.isNotEmpty;
          _nextToken = more ? '${_videos.length}' : null;
        } else {
          _nextToken = page.nextPageToken;
        }
        _error = null;
      });
      unawaited(_prefetchNew());
    } catch (_) {
      if (mounted &&
          version == _refreshVersion &&
          identical(server, app.server)) {
        setState(
          () => _error = 'Could not load videos. Pull down to try again.',
        );
      }
    } finally {
      if (mounted && version == _refreshVersion) {
        setState(() => _loading = false);
      }
    }
  }

  /// Returns false when the page could not be loaded.
  Future<bool> _loadMore() async {
    final token = _nextToken;
    final server = app.server;
    if (token == null) return true;
    if (_loadingMore || _loading || server == null || !app.online) return false;
    final version = ++_pagingVersion;
    setState(() => _loadingMore = true);
    try {
      final page = await server.listVideos(widget.eventId, pageToken: token);
      if (!mounted ||
          version != _pagingVersion ||
          !identical(server, app.server)) {
        return false;
      }
      final known = {for (final v in _videos) v.id};
      setState(() {
        _videos = [
          ..._videos,
          ...page.videos.where((v) => !known.contains(v.id)),
        ];
        _nextToken = page.nextPageToken;
      });
      return true;
    } catch (_) {
      if (mounted &&
          version == _pagingVersion &&
          identical(server, app.server)) {
        setState(
          () => _error = 'Could not load more videos. Pull down to try again.',
        );
      }
      return false;
    } finally {
      if (mounted && version == _pagingVersion) {
        setState(() => _loadingMore = false);
      }
    }
  }

  void _loadFromCache() {
    if (!mounted) return;
    setState(() {
      _videos = [
        for (final entry in app.cache.entriesFor(widget.eventId)) entry.video,
      ];
      _firstPageCount = _videos.length;
      _nextToken = null;
      _loading = false;
      _error = null;
    });
  }

  /// Keeps new arrivals on the device ahead of time, as the spec asks.
  Future<void> _prefetchNew() async {
    final server = app.server;
    final fresh = _videos
        .where((v) => _newIds.contains(v.id) && !app.cache.isCached(v.id))
        .toList();
    if (fresh.isEmpty) return;
    await app.cache.prefetch(
      widget.eventId,
      fresh,
      (video) => app.absolute(video.downloadUrl),
      keepGoing: () => mounted && app.online && identical(app.server, server),
      onFailure: (error) => app.reportFailure(error, source: server),
    );
  }

  void _startLive() {
    _stopLive();
    final server = app.server;
    if (!app.online || server == null || _disposed) return;
    _live = server
        .eventUpdates(widget.eventId)
        .listen(
          (message) {
            if (identical(server, app.server)) _onLiveMessage(message);
          },
          onError: (_) => _retryLive(server),
          onDone: () => _retryLive(server),
          cancelOnError: true,
        );
  }

  void _stopLive() {
    unawaited(_live?.cancel());
    _live = null;
    _liveRetry?.cancel();
    _liveRetry = null;
  }

  void _retryLive(ServerClient server) {
    if (_disposed || !app.online || !identical(server, app.server)) return;
    _live = null;
    _liveRetry?.cancel();
    _liveRetry = Timer(const Duration(seconds: 5), () {
      if (_disposed || _live != null || !app.online) return;
      _startLive();
      unawaited(_refresh(reset: false, showSpinner: false));
    });
  }

  Future<void> _pullToRefresh() async {
    final needsCheck = !app.online || _error != null;
    final previous = app.server;
    if (needsCheck) await app.connect();
    // A replacement connection already triggered a refresh in _onAppChanged.
    if (mounted && identical(previous, app.server)) {
      await _refresh(reset: !needsCheck);
    }
  }

  void _onLiveMessage(Map<String, dynamic> message) {
    final id = message['videoId'];
    if (id is! String) return;
    if (message['type'] == 'deleted') {
      _removeIds({id});
    } else if (message['type'] == 'cloudStatus') {
      final status = message['cloudStatus'] as String?;
      final shareUrl = message['cloudShareUrl'] as String?;
      if (!mounted) return;
      setState(() {
        _videos = [
          for (final video in _videos)
            if (video.id == id)
              video.copyWith(cloudStatus: status, cloudShareUrl: shareUrl)
            else
              video,
        ];
        _videosNotifier.value = _videos;
      });
    } else if (message['type'] == 'added' || message['type'] == 'updated') {
      unawaited(_refresh(reset: false, showSpinner: false));
    }
  }

  void _removeIds(Set<String> ids) {
    if (!mounted) return;
    setState(() {
      final removedFromFirstPage = _videos
          .take(_firstPageCount)
          .where((v) => ids.contains(v.id))
          .length;
      _videos.removeWhere((v) => ids.contains(v.id));
      _firstPageCount -= removedFromFirstPage;
      _selected.removeAll(ids);
    });
  }

  void _toggleSelected(Video video) {
    setState(() {
      if (!_selected.remove(video.id)) _selected.add(video.id);
    });
  }

  List<Video> get _selectedVideos => [
    for (final video in _videos)
      if (_selected.contains(video.id)) video,
  ];

  void _clearSelection() {
    setState(() {
      _selected.clear();
      _selecting = false;
    });
  }

  Future<void> _openPlayer(int index) async {
    final deleted = await Navigator.push<List<String>>(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          app: app,
          eventId: widget.eventId,
          videos: List.of(_videos),
          initialIndex: index,
        ),
      ),
    );
    if (deleted != null && deleted.isNotEmpty) _removeIds(deleted.toSet());
  }

  Future<void> _deleteVideos(List<Video> targets) async {
    if (targets.isEmpty) return;
    if (!await confirmDelete(context, count: targets.length) || !mounted) {
      return;
    }
    final removed = await deleteVideos(context, app, targets);
    _removeIds(removed);
  }

  Future<void> _airDrop(List<Video> targets) async {
    if (targets.isEmpty) return;
    await sendWithAirDrop(
      context,
      app,
      eventId: widget.eventId,
      videos: targets,
    );
    if (mounted) setState(() {});
  }

  void _showActions(Video video) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.qr_code_2),
              title: const Text('Show QR code'),
              onTap: () {
                Navigator.pop(sheetContext);
                _openQr(video);
              },
            ),
            ListTile(
              leading: const Icon(Icons.ios_share),
              title: const Text('Send with AirDrop'),
              onTap: () {
                Navigator.pop(sheetContext);
                unawaited(_airDrop([video]));
              },
            ),
            ListTile(
              leading: const Icon(Icons.checklist),
              title: const Text('Select videos'),
              onTap: () {
                Navigator.pop(sheetContext);
                setState(() {
                  _selecting = true;
                  _selected.add(video.id);
                });
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: Colors.red.shade700),
              title: Text(
                'Delete',
                style: TextStyle(color: Colors.red.shade700),
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                unawaited(_deleteVideos([video]));
              },
            ),
          ],
        ),
      ),
    );
  }

  void _openQr(Video video) {
    final index = _videos.indexWhere((v) => v.id == video.id);
    _videosNotifier.value = List.of(_videos);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => QrScreen(
          app: app,
          videos: List.of(_videos),
          initialIndex: index < 0 ? 0 : index,
          videosListenable: _videosNotifier,
        ),
      ),
    );
  }

  /// Asks for a date and a time, then scrolls to the most recent video at or
  /// before that moment. All pages are loaded first, so the date range covers the event.
  Future<void> _jumpToTime() async {
    while (_nextToken != null && app.online) {
      final ok = await _loadMore();
      if (!ok || !mounted) break;
    }
    if (!mounted) return;
    final times = [
      for (final video in _videos)
        if (video.recordedAt != null) video.recordedAt!.toLocal(),
    ];
    if (times.isEmpty) return;
    final oldest = times.reduce((a, b) => a.isBefore(b) ? a : b);
    final newest = times.reduce((a, b) => a.isAfter(b) ? a : b);

    final day = await showDatePicker(
      context: context,
      initialDate: DateTime(newest.year, newest.month, newest.day),
      firstDate: DateTime(oldest.year, oldest.month, oldest.day),
      lastDate: DateTime(newest.year, newest.month, newest.day),
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(newest),
    );
    if (time == null || !mounted) return;

    final target = DateTime(
      day.year,
      day.month,
      day.day,
      time.hour,
      time.minute,
    );
    // The list is newest first, so the first video at or before the target is the one to show.
    var index = _videos.indexWhere((video) {
      final recorded = video.recordedAt;
      return recorded != null && !recorded.toLocal().isAfter(target);
    });
    if (index < 0) index = _videos.length - 1;
    _scrollTo(index);
  }

  void _scrollTo(int index) {
    if (!_scroll.hasClients || _gridWidth <= 0 || _videos.isEmpty) return;
    final columns = _columns;
    final tile = (_gridWidth - 2 * _gap - _gap * (columns - 1)) / columns;
    final offset = (index ~/ columns) * (tile + _gap);
    _scroll.animateTo(
      offset.clamp(0.0, _scroll.position.maxScrollExtent).toDouble(),
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeOut,
    );
  }

  Future<void> _clearCache() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        content: const Text(
          'Remove the cached videos of this event from this device? They stay on the server.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Clear cache'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await app.cache.clearEvent(widget.eventId);
      if (!app.online) _loadFromCache();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app.cache,
    builder: (context, _) => Scaffold(
      appBar: _selecting ? _selectionAppBar() : _normalAppBar(),
      body: _body(),
    ),
  );

  PreferredSizeWidget _normalAppBar() => AppBar(
    title: Text(widget.eventName),
    actions: [
      IconButton(
        tooltip: 'Jump to time',
        icon: const Icon(Icons.schedule),
        onPressed: _videos.isEmpty ? null : _jumpToTime,
      ),
      PopupMenuButton<String>(
        onSelected: (choice) {
          if (choice == 'select') {
            setState(() => _selecting = true);
          } else if (choice == 'clear') {
            unawaited(_clearCache());
          }
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'select', child: Text('Select videos')),
          PopupMenuItem(value: 'clear', child: Text('Clear cache')),
        ],
      ),
    ],
  );

  PreferredSizeWidget _selectionAppBar() {
    final hasSelection = _selected.isNotEmpty;
    return AppBar(
      leading: IconButton(
        tooltip: 'Done',
        icon: const Icon(Icons.close),
        onPressed: _clearSelection,
      ),
      title: Text('${_selected.length} selected'),
      actions: [
        IconButton(
          tooltip: 'Send with AirDrop',
          icon: const Icon(Icons.ios_share),
          onPressed: hasSelection ? () => _airDrop(_selectedVideos) : null,
        ),
        IconButton(
          tooltip: 'Delete',
          icon: const Icon(Icons.delete_outline),
          onPressed: hasSelection ? () => _deleteVideos(_selectedVideos) : null,
        ),
      ],
    );
  }

  Widget _body() => Column(
    children: [
      app.online ? const SizedBox.shrink() : BoothConnectionBanner(app: app),
      Expanded(child: _galleryContent()),
    ],
  );

  Widget _galleryContent() {
    if (_loading && _videos.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_videos.isEmpty) {
      final message =
          _error ??
          (app.online
              ? 'No videos in this event yet.'
              : 'No cached videos for this event. Connect to the booth Wi-Fi to load them.');
      return RefreshIndicator(
        onRefresh: _pullToRefresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: 300,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(message, textAlign: TextAlign.center),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              _gridWidth = constraints.maxWidth;
              return RefreshIndicator(
                onRefresh: _pullToRefresh,
                child: GridView.builder(
                  controller: _scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(_gap),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: _columns,
                    crossAxisSpacing: _gap,
                    mainAxisSpacing: _gap,
                  ),
                  itemCount: _videos.length,
                  itemBuilder: (context, index) => _tile(index),
                ),
              );
            },
          ),
        ),
        if (_loadingMore)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
      ],
    );
  }

  Widget _tile(int index) {
    final video = _videos[index];
    final selected = _selected.contains(video.id);
    final cached = app.cache.isCached(video.id);
    final sent = app.cache.isSent(video.id);
    final isNew = _newIds.contains(video.id);
    final duration = durationText(video.duration);
    return InkWell(
      onTap: () {
        if (_selecting) {
          _toggleSelected(video);
        } else {
          _openPlayer(index);
        }
      },
      onLongPress: () {
        if (_selecting) {
          _toggleSelected(video);
        } else {
          _showActions(video);
        }
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          VideoThumb(app: app, url: app.absolute(video.thumbnailUrl)),
          if (selected)
            Container(
              color: Colors.black45,
              child: const Align(
                alignment: Alignment.topLeft,
                child: Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.check_circle, color: Colors.white),
                ),
              ),
            ),
          if (duration.isNotEmpty)
            Positioned(
              left: 4,
              bottom: 4,
              child: TileBadge(text: duration, color: Colors.black54),
            ),
          Positioned(
            right: 4,
            top: 4,
            child: isNew
                ? const TileBadge(text: 'New', color: Color(0xFF1769AA))
                : sent
                ? const TileBadge(text: 'Sent', color: Color(0xFF2E7D32))
                : cached
                ? const TileBadge(text: 'Ready to send', color: Colors.black54)
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}
