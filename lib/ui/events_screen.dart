import 'dart:async';

import 'package:flutter/material.dart';

import '../app/app_model.dart';
import '../data/format.dart';
import '../data/models.dart';
import 'gallery_screen.dart';
import 'qr_screen.dart';
import 'setup_screen.dart';
import 'widgets.dart';

/// The home screen: events as cards. When the booth server is unreachable it
/// lists the events that have videos on this device.
class EventsScreen extends StatefulWidget {
  const EventsScreen({super.key, required this.app});

  final AppModel app;

  @override
  State<EventsScreen> createState() => _EventsScreenState();
}

class _EventsScreenState extends State<EventsScreen> {
  List<ServerEvent> _events = [];
  bool _loading = false;
  String? _error;
  String _query = '';
  int _request = 0;
  late LinkState _lastState = widget.app.state;

  AppModel get app => widget.app;

  @override
  void initState() {
    super.initState();
    app.addListener(_onAppChanged);
    unawaited(_reload());
  }

  @override
  void dispose() {
    app.removeListener(_onAppChanged);
    super.dispose();
  }

  void _onAppChanged() {
    if (app.state == _lastState) return;
    _lastState = app.state;
    if (app.state != LinkState.connecting) unawaited(_reload());
  }

  Future<void> _reload() async {
    final request = ++_request;
    final server = app.server;
    if (!app.online || server == null) {
      if (!mounted) return;
      setState(() {
        _events = _eventsFromCache();
        _loading = false;
        _error = null;
      });
      return;
    }
    if (mounted) setState(() => _loading = true);
    try {
      final events = await server.listEvents();
      if (mounted && request == _request && identical(server, app.server)) {
        setState(() {
          _events = events;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted && request == _request && identical(server, app.server)) {
        setState(() => _error = 'Could not load events.');
      }
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  /// Events built from the videos kept on this device.
  List<ServerEvent> _eventsFromCache() {
    final groups = <String, List<Video>>{};
    for (final entry in app.cache.entries) {
      groups.putIfAbsent(entry.eventId, () => []).add(entry.video);
    }
    final events =
        [
          for (final group in groups.entries)
            ServerEvent(
              id: group.key,
              name: group.value.first.eventName,
              videoCount: group.value.length,
              latestVideoAt: group.value
                  .map((video) => video.recordedAt)
                  .whereType<DateTime>()
                  .fold<DateTime?>(
                    null,
                    (latest, time) =>
                        latest == null || time.isAfter(latest) ? time : latest,
                  ),
            ),
        ]..sort(
          (a, b) => (b.latestVideoAt ?? DateTime(0)).compareTo(
            a.latestVideoAt ?? DateTime(0),
          ),
        );
    return events;
  }

  Future<void> _pullToRefresh() async {
    if (!app.online || _error != null) await app.connect();
    if (mounted) await _reload();
  }

  void _openEvent(ServerEvent event) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            GalleryScreen(app: app, eventId: event.id, eventName: event.name),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) {
      final visible = _events
          .where(
            (e) => e.name.toLowerCase().contains(_query.trim().toLowerCase()),
          )
          .toList();
      return Scaffold(
        appBar: AppBar(
          title: const Text('Events'),
          actions: [
            PopupMenuButton<String>(
              onSelected: (_) => unawaited(scanPairingAgain(context, app)),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'pair', child: Text('Pair again')),
              ],
            ),
            IconButton(
              tooltip: 'Booth Wi-Fi QR',
              icon: const Icon(Icons.wifi),
              onPressed: () => showBoothWifi(context, app),
            ),
          ],
        ),
        body: Column(
          children: [
            if (!app.online) BoothConnectionBanner(app: app),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Search events',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (value) => setState(() => _query = value),
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _pullToRefresh,
                child: _loading && _events.isEmpty
                    ? const Center(child: CircularProgressIndicator())
                    : visible.isEmpty
                    ? _emptyState()
                    : ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                        itemCount: visible.length,
                        itemBuilder: (context, index) =>
                            _eventCard(visible[index]),
                      ),
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _emptyState() {
    final message =
        _error ??
        (app.online
            ? (_events.isEmpty
                  ? 'No events yet.'
                  : 'No event matches "$_query".')
            : 'No videos on this device yet.');
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        SizedBox(
          height: 240,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(message, textAlign: TextAlign.center),
            ),
          ),
        ),
      ],
    );
  }

  Widget _eventCard(ServerEvent event) {
    final latest = event.latestVideoAt;
    final cover = app.absolute(event.coverThumbnailUrl);
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(bottom: 14),
      child: InkWell(
        onTap: () => _openEvent(event),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: VideoThumb(app: app, url: cover),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    event.name,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (latest != null) dayAndTime(latest),
                      '${event.videoCount} ${event.videoCount == 1 ? 'video' : 'videos'}',
                    ].join(' · '),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
