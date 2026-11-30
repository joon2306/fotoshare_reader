import 'dart:async';

import 'package:flutter/foundation.dart';

import 'format.dart';
import 'models.dart';
import 'server_client.dart';

/// The warning shown for one recorder, or null when it is fine.
///
/// The server's status is `not_reporting` once five minutes have passed in a
/// window without a heartbeat. If the last heartbeat is missing or older than
/// the window's start, the recorder never started for that event.
String? recorderWarning(RecorderStatus recorder) {
  if (recorder.status != 'not_reporting') return null;
  const openSaver = 'Open Fotoshare Saver on the booth iPhone.';
  final seen = recorder.lastSeen;
  final start = recorder.windowStart;
  final notStarted = seen == null || (start != null && seen.isBefore(start));
  if (notStarted) {
    final event = recorder.currentEvent;
    return event == null
        ? 'Recorder phone has not started. $openSaver'
        : 'Recorder phone has not started for $event. $openSaver';
  }
  return 'Recorder phone not reporting since ${clockTime(seen)}. $openSaver';
}

/// Keeps the recorder status current while a server is reachable.
///
/// It polls every [pollInterval] and also listens to the server's live status
/// stream, so banners appear within seconds of a transition.
class RecorderMonitor extends ChangeNotifier {
  RecorderMonitor({this.pollInterval = const Duration(seconds: 30)});

  final Duration pollInterval;

  List<RecorderStatus> _recorders = const [];
  ServerClient? _client;
  Timer? _poll;
  Timer? _retry;
  StreamSubscription<Map<String, dynamic>>? _updates;
  bool _disposed = false;

  List<RecorderStatus> get recorders => _recorders;

  /// The first warning to show on every screen, or null.
  String? get warning {
    for (final recorder in _recorders) {
      final text = recorderWarning(recorder);
      if (text != null) return text;
    }
    return null;
  }

  void attach(ServerClient? client) {
    _detach();
    _client = client;
    if (client == null) {
      _recorders = const [];
      _notify();
      return;
    }
    unawaited(refresh());
    _poll = Timer.periodic(pollInterval, (_) => unawaited(refresh()));
    _listen();
  }

  /// Fetches the snapshot. On failure the last known statuses stay.
  Future<void> refresh() async {
    final client = _client;
    if (client == null) return;
    try {
      final next = await client.recorderStatuses();
      if (!identical(client, _client)) return;
      _recorders = next;
      _notify();
    } catch (_) {
      // Unreachable server: keep showing the last known status.
    }
  }

  void _listen() {
    final client = _client;
    if (client == null || _disposed) return;
    _updates = client.recorderUpdates().listen(
      (_) => unawaited(refresh()),
      onError: (_) => _scheduleRetry(client),
      onDone: () => _scheduleRetry(client),
      cancelOnError: true,
    );
  }

  void _scheduleRetry(ServerClient client) {
    if (!identical(client, _client) || _disposed) return;
    _updates = null;
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 10), () {
      if (_client != null && !_disposed) _listen();
    });
  }

  void _detach() {
    _poll?.cancel();
    _retry?.cancel();
    _updates?.cancel();
    _poll = null;
    _retry = null;
    _updates = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _detach();
    super.dispose();
  }
}
