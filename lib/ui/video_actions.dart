import 'dart:async';

import 'package:flutter/material.dart';

import '../app/app_model.dart';
import '../data/models.dart';
import '../data/native_platform.dart';
import '../data/video_cache.dart';

/// Asks before deleting. Returns true when the user confirms.
Future<bool> confirmDelete(BuildContext context, {required int count}) async {
  final message = count == 1
      ? 'Delete this video? It will be removed from the gallery and its QR code will stop working.'
      : 'Delete $count videos?';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// Deletes on the server, then drops the local copies. Returns the ids that
/// were deleted. Deleting needs the booth server, so nothing is removed offline.
Future<Set<String>> deleteVideos(
  BuildContext context,
  AppModel app,
  List<Video> videos,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final server = app.server;
  if (!app.online || server == null) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'Cannot delete while the server is unreachable. Try again when connected.',
        ),
      ),
    );
    return {};
  }
  final deleted = <String>{};
  var failed = 0;
  for (final video in videos) {
    try {
      await server.deleteVideo(video.id);
      deleted.add(video.id);
      await app.cache.forget(video.id);
    } catch (_) {
      failed++;
    }
  }
  if (failed > 0 && messenger.mounted) {
    messenger.showSnackBar(
      SnackBar(content: Text('Could not delete $failed video(s).')),
    );
  }
  return deleted;
}

/// Makes sure every video is on the device and shares it from the cache.
Future<void> sendWithAirDrop(
  BuildContext context,
  AppModel app, {
  required String eventId,
  required List<Video> videos,
}) => app.cache.withRetainedVideos(
  videos.map((video) => video.id),
  () => _sendWithAirDrop(context, app, eventId: eventId, videos: videos),
);

Future<void> _sendWithAirDrop(
  BuildContext context,
  AppModel app, {
  required String eventId,
  required List<Video> videos,
}) async {
  if (videos.isEmpty) return;
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  final cancel = DownloadCancel();
  final progress = ValueNotifier<double>(0);
  final dialog = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AlertDialog(
      title: const Text('Preparing for AirDrop'),
      content: ValueListenableBuilder<double>(
        valueListenable: progress,
        builder: (context, value, _) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(value: value > 0 ? value : null),
            const SizedBox(height: 8),
            Text(value > 0 ? '${(value * 100).round()}%' : 'Starting...'),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: cancel.cancel, child: const Text('Cancel')),
      ],
    ),
  );
  unawaited(navigator.push(dialog).whenComplete(cancel.cancel));

  final serverId = app.booth.serverId;
  final cached = <CachedVideo>[];
  var source = app.server;
  try {
    for (var i = 0; i < videos.length; i++) {
      if (cancel.isCancelled || !context.mounted) {
        throw const DownloadCancelled();
      }
      final video = videos[i];
      source = app.server;
      cached.add(
        await app.cache.ensure(
          video,
          eventId,
          source: app.absolute(video.downloadUrl),
          onProgress: (fraction) =>
              progress.value = (i + fraction) / videos.length,
          cancel: cancel,
        ),
      );
      progress.value = (i + 1) / videos.length;
    }
  } on DownloadCancelled {
    if (messenger.mounted) {
      messenger.showSnackBar(
        const SnackBar(content: Text('AirDrop cancelled.')),
      );
    }
    return;
  } catch (error) {
    app.reportFailure(error, source: source);
    if (messenger.mounted) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Could not prepare the video. Check the booth Wi-Fi and try again.',
          ),
        ),
      );
    }
    return;
  } finally {
    if (navigator.mounted && dialog.isActive) navigator.removeRoute(dialog);
    unawaited(dialog.completed.then((_) => progress.dispose()));
  }
  if (!context.mounted) return;
  final paths = cached.map((entry) => app.cache.fileOf(entry).path).toList();

  var outcome = await _openShareSheet(messenger, app, paths);
  // "Help" opens the checklist. Trying again reopens the same sheet with the same files.
  while (outcome == ShareOutcome.help) {
    if (!context.mounted || !await showAirDropHelp(context)) {
      outcome = ShareOutcome.notSent;
      break;
    }
    outcome = await _openShareSheet(messenger, app, paths);
  }

  if (outcome == ShareOutcome.sent) {
    final ids = cached.map((entry) => entry.video.id);
    await Future.wait([
      app.reportShared(serverId, ids),
      app.cache.markSent(ids),
    ]);
    if (messenger.mounted) {
      messenger.showSnackBar(const SnackBar(content: Text('Sent')));
    }
  } else if (messenger.mounted) {
    messenger.showSnackBar(const SnackBar(content: Text('Not sent')));
  }
}

Future<ShareOutcome> _openShareSheet(
  ScaffoldMessengerState messenger,
  AppModel app,
  List<String> paths,
) async {
  try {
    return await app.native.shareFiles(paths);
  } catch (_) {
    if (messenger.mounted) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('The share sheet could not be opened on this device.'),
        ),
      );
    }
    return ShareOutcome.notSent;
  }
}

typedef _AirDropStepInfo = ({IconData icon, String title, String detail});

/// The steps staff go through when a guest's iPhone is missing from the AirDrop row.
const _airDropSteps = <_AirDropStepInfo>[
  (
    icon: Icons.lock_open,
    title: "Unlock the guest's iPhone",
    detail: 'Keep it within a few metres of the Reader iPhone.',
  ),
  (
    icon: Icons.wifi,
    title: 'Turn on Wi-Fi and Bluetooth',
    detail: 'On both iPhones. AirDrop works without internet, so mobile data is not needed.',
  ),
  (
    icon: Icons.airplay,
    title: 'Set AirDrop to Everyone',
    detail:
        'On the guest\'s iPhone, swipe down from the top-right corner to open Control Center. '
        'Press and hold the network panel, tap AirDrop, then choose "Everyone for 10 Minutes".',
  ),
  (
    icon: Icons.touch_app,
    title: 'Pick the right iPhone',
    detail: 'Ask the guest for the name shown under their AirDrop, and tap only that iPhone.',
  ),
  (
    icon: Icons.check_circle_outline,
    title: 'Ask the guest to tap Accept',
    detail: 'The video then saves to their Photos app.',
  ),
];

/// The AirDrop checklist for a guest whose iPhone does not appear in the share
/// sheet. Returns true when staff choose "Try again".
Future<bool> showAirDropHelp(BuildContext context) async {
  final again = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text("Guest's iPhone not in the AirDrop row?"),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Check each step with the guest, then try again.'),
            const SizedBox(height: 12),
            for (var i = 0; i < _airDropSteps.length; i++)
              _AirDropStep(number: i + 1, step: _airDropSteps[i]),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Close'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Try again'),
        ),
      ],
    ),
  );
  return again ?? false;
}

class _AirDropStep extends StatelessWidget {
  const _AirDropStep({required this.number, required this.step});

  final int number;
  final _AirDropStepInfo step;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(radius: 20, child: Icon(step.icon)),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$number. ${step.title}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Text(step.detail),
            ],
          ),
        ),
      ],
    ),
  );
}
