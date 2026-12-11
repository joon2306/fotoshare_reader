import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'models.dart';
import 'format.dart';
import 'native_platform.dart';
import 'server_client.dart';

/// A video kept on the Reader device so it can be sent by AirDrop at once.
class CachedVideo {
  CachedVideo({
    required this.video,
    required this.eventId,
    required this.fileName,
    required this.bytes,
    this.sentAt,
  });

  final Video video;
  final String eventId;

  /// Name of the file inside the cache folder, for example `<id>.mp4`.
  String fileName;
  final int bytes;

  /// When the video was last sent with AirDrop. Null if never sent.
  DateTime? sentAt;

  factory CachedVideo.fromJson(Map<String, dynamic> json) => CachedVideo(
    video: Video.fromJson(json['video'] as Map<String, dynamic>),
    eventId: json['eventId'] as String,
    fileName: json['fileName'] as String,
    bytes: (json['bytes'] as num).toInt(),
    sentAt: json['sentAt'] == null
        ? null
        : DateTime.parse(json['sentAt'] as String),
  );

  Map<String, dynamic> toJson() => {
    'video': video.toJson(),
    'eventId': eventId,
    'fileName': fileName,
    'bytes': bytes,
    'sentAt': sentAt?.toIso8601String(),
  };
}

class DownloadCancelled implements Exception {
  const DownloadCancelled();
}

class DownloadFailed implements Exception {
  const DownloadFailed(this.statusCode);
  final int statusCode;
  @override
  String toString() => 'Download failed: HTTP $statusCode';
}

class DownloadIncomplete implements Exception {
  const DownloadIncomplete();
}

/// Lets the user stop a download. The partial file is kept, so the next try
/// resumes with an HTTP Range request.
class DownloadCancel {
  http.Client? _client;
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    _client?.close();
  }

  void _attach(http.Client client) {
    _client = client;
    if (_cancelled) client.close();
  }
}

/// Videos kept on the device. Downloads resume after an interruption.
///
/// Automatic caching stops when free space drops below [reserveBytes], and
/// then the oldest videos that were already sent are removed first. No video
/// is ever removed from the server by this class.
class VideoCache extends ChangeNotifier {
  VideoCache({
    required this.root,
    required this.native,
    this.reserveBytes = defaultReserveBytes,
    http.Client Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? http.Client.new;

  static const defaultReserveBytes = 2 * 1024 * 1024 * 1024;

  final Directory root;
  final NativePlatform native;
  final int reserveBytes;
  final http.Client Function() _clientFactory;

  final Map<String, CachedVideo> _entries = {};
  final Map<String, Future<CachedVideo>> _inFlight = {};
  final Map<String, int> _retained = {};
  Future<void> _saving = Future.value();

  Directory get _videoDir => Directory(p.join(root.path, 'videos'));
  File get _indexFile => File(p.join(root.path, 'index.json'));

  /// Reads the index and drops entries whose file has gone missing.
  Future<void> load() async {
    await _videoDir.create(recursive: true);
    _entries.clear();
    var changed = false;
    if (await _indexFile.exists()) {
      try {
        final list =
            jsonDecode(await _indexFile.readAsString()) as List<dynamic>;
        for (final item in list) {
          final entry = CachedVideo.fromJson(item as Map<String, dynamic>);
          final original = fileOf(entry);
          if (!p.isWithin(_videoDir.path, p.normalize(original.path))) {
            changed = true;
            continue;
          }
          if (p.dirname(entry.fileName) == '.') {
            final relative = _fileName(
              entry.video,
              p.extension(entry.fileName),
            );
            final target = File(p.join(_videoDir.path, relative));
            if (!await target.exists() && await original.exists()) {
              await target.parent.create(recursive: true);
              await original.rename(target.path);
            }
            entry.fileName = relative;
            changed = true;
          }
          if (await fileOf(entry).exists()) {
            _entries[entry.video.id] = entry;
          } else {
            changed = true;
          }
        }
      } on FormatException {
        changed = true;
      } on TypeError {
        changed = true;
      }
    }
    if (changed) await _save();
    await _removeOrphans();
    final staging = Directory(p.join(root.path, 'share'));
    if (await staging.exists()) await staging.delete(recursive: true);
    notifyListeners();
  }

  Future<void> _removeOrphans() async {
    final files = {
      for (final entry in _entries.values) p.normalize(fileOf(entry).path),
    };
    final cutoff = DateTime.now().subtract(const Duration(days: 1));
    final directories = <Directory>[];
    await for (final entry in _videoDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entry is Directory) {
        directories.add(entry);
      } else if (!files.contains(p.normalize(entry.path))) {
        final part = entry is File && entry.path.endsWith('.part');
        final metadata = entry is File && entry.path.endsWith('.part.type');
        final partial = metadata
            ? File(entry.path.substring(0, entry.path.length - 5))
            : entry;
        if ((part || metadata) &&
            await partial.exists() &&
            (await partial.stat()).modified.isAfter(cutoff)) {
          continue;
        }
        await entry.delete();
      }
    }
    for (final directory in directories.reversed) {
      if (await directory.list().isEmpty) await directory.delete();
    }
  }

  Iterable<CachedVideo> get entries => _entries.values;

  bool isCached(String videoId) => _entries.containsKey(videoId);

  bool isSent(String videoId) => _entries[videoId]?.sentAt != null;

  CachedVideo? entry(String videoId) => _entries[videoId];

  File fileOf(CachedVideo entry) =>
      File(p.join(_videoDir.path, entry.fileName));

  /// Cached videos of one event, newest first.
  List<CachedVideo> entriesFor(String eventId) =>
      _entries.values.where((e) => e.eventId == eventId).toList()
        ..sort((a, b) => _recordedOf(b).compareTo(_recordedOf(a)));

  static DateTime _recordedOf(CachedVideo e) =>
      e.video.recordedAt ?? DateTime.fromMillisecondsSinceEpoch(0);

  /// Returns the cached copy, downloading it first when needed.
  ///
  /// [source] is required when the video is not cached yet. [onProgress]
  /// reports 0 to 1.
  Future<CachedVideo> ensure(
    Video video,
    String eventId, {
    Uri? source,
    void Function(double fraction)? onProgress,
    DownloadCancel? cancel,
  }) {
    final existing = _entries[video.id];
    if (existing != null) return Future.value(existing);
    final pending = _inFlight[video.id];
    if (pending != null) return pending;
    if (source == null) {
      throw StateError('Cannot download ${video.id} without a server address.');
    }
    // A block body, so the callback returns nothing. An expression body would return
    // the removed future, and whenComplete would wait on the download it belongs to.
    final download = _download(video, eventId, source, onProgress, cancel)
        .whenComplete(() {
          _inFlight.remove(video.id);
        });
    _inFlight[video.id] = download;
    return download;
  }

  Future<CachedVideo> _download(
    Video video,
    String eventId,
    Uri source,
    void Function(double fraction)? onProgress,
    DownloadCancel? cancel,
  ) async {
    await _videoDir.create(recursive: true);
    final partFile = File(
      p.join(_videoDir.path, '${Uri.encodeComponent(video.id)}.part'),
    );
    final typeFile = File('${partFile.path}.type');
    var resumeFrom = await partFile.exists() ? await partFile.length() : 0;
    final client = _clientFactory();
    cancel?._attach(client);
    try {
      Future<http.StreamedResponse> fetch() {
        final request = http.Request('GET', source)
          ..headers.addAll(ServerClient.appHeaders);
        if (resumeFrom > 0) request.headers['Range'] = 'bytes=$resumeFrom-';
        return client.send(request).timeout(const Duration(seconds: 30));
      }

      var response = await fetch();
      if (response.statusCode == 416 && resumeFrom > 0) {
        await response.stream.drain<void>().timeout(
          const Duration(seconds: 30),
        );
        final header = response.headers['content-range'];
        final match = RegExp(r'^bytes \*/(\d+)$').firstMatch(header ?? '');
        final serverSize = match == null ? null : int.tryParse(match[1]!);
        final expected = header == null ? video.size : serverSize;
        if (resumeFrom == expected) {
          final type = await typeFile.exists()
              ? await typeFile.readAsString()
              : await _probeMediaType(client, source);
          return await _finalize(
            video,
            eventId,
            partFile,
            typeFile,
            _extensionFor(type),
          );
        }
        await partFile.delete();
        if (await typeFile.exists()) await typeFile.delete();
        resumeFrom = 0;
        response = await fetch();
      }
      if (response.statusCode != 200 && response.statusCode != 206) {
        await response.stream.drain<void>().timeout(
          const Duration(seconds: 30),
        );
        throw DownloadFailed(response.statusCode);
      }
      final resumed = response.statusCode == 206;
      final start = resumed ? resumeFrom : 0;
      final expectedTotal = _expectedBytes(response, start, video.size);
      final type = response.headers['content-type'];
      if (type != null || !resumed) await typeFile.writeAsString(type ?? '');
      final sink = partFile.openWrite(
        mode: resumed ? FileMode.append : FileMode.write,
      );
      var received = start;
      try {
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 30),
        )) {
          sink.add(chunk);
          received += chunk.length;
          if (expectedTotal != null && expectedTotal > 0) {
            onProgress?.call(received / expectedTotal);
          }
        }
      } finally {
        await sink.close();
      }
      if (cancel?.isCancelled ?? false) throw const DownloadCancelled();
      if (expectedTotal != null && received != expectedTotal) {
        throw const DownloadIncomplete();
      }
      final cachedType =
          type ??
          (await typeFile.exists() ? await typeFile.readAsString() : null);
      return await _finalize(
        video,
        eventId,
        partFile,
        typeFile,
        _extensionFor(cachedType),
      );
    } catch (error) {
      if (cancel?.isCancelled ?? false) throw const DownloadCancelled();
      rethrow;
    } finally {
      client.close();
    }
  }

  int? _expectedBytes(
    http.StreamedResponse response,
    int start,
    int listedSize,
  ) {
    final length = response.contentLength;
    final header = response.headers['content-range'];
    if (response.statusCode != 206 || header == null) {
      return length == null
          ? (listedSize > 0 ? listedSize : null)
          : start + length;
    }
    final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(header);
    final first = match == null ? null : int.tryParse(match[1]!);
    final last = match == null ? null : int.tryParse(match[2]!);
    final total = match == null ? null : int.tryParse(match[3]!);
    if (first != start ||
        last == null ||
        total == null ||
        last < start ||
        last >= total ||
        (length != null && length != last - start + 1)) {
      throw const DownloadIncomplete();
    }
    return total;
  }

  // Older Reader versions recorded no MIME type beside the partial file.
  Future<String?> _probeMediaType(http.Client client, Uri source) async {
    try {
      final request = http.Request('GET', source)
        ..headers.addAll(ServerClient.appHeaders)
        ..headers['Range'] = 'bytes=0-0';
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 3));
      await response.stream.listen((_) {}).cancel();
      if (response.statusCode == 206 || response.statusCode == 200) {
        return response.headers['content-type'];
      }
    } on Exception {
      // The original partial is complete even if the MIME probe fails.
    }
    return null;
  }

  static String _fileName(Video video, String extension) {
    final event = String.fromCharCodes(
      fileSafeName(video.eventName).runes.take(55),
    );
    final when = video.recordedAt;
    final stamp = when == null ? fileSafeName(video.id) : fileStamp(when);
    return 'v-${Uri.encodeComponent(video.id)}/$event $stamp$extension';
  }

  Future<CachedVideo> _finalize(
    Video video,
    String eventId,
    File partial,
    File typeFile,
    String extension,
  ) async {
    final fileName = _fileName(video, extension);
    final finalFile = File(p.join(_videoDir.path, fileName));
    await finalFile.parent.create(recursive: true);
    await partial.rename(finalFile.path);
    if (await typeFile.exists()) await typeFile.delete();
    final entry = CachedVideo(
      video: video,
      eventId: eventId,
      fileName: fileName,
      bytes: await finalFile.length(),
    );
    _entries[video.id] = entry;
    await _save();
    notifyListeners();
    return entry;
  }

  static String _extensionFor(String? contentType) {
    final type = (contentType ?? '').split(';').first.trim().toLowerCase();
    return switch (type) {
      'video/quicktime' => '.mov',
      'video/x-m4v' => '.m4v',
      'video/3gpp' => '.3gp',
      'video/webm' => '.webm',
      _ => '.mp4',
    };
  }

  /// Downloads uncached [videos] in order, for new arrivals while the app is
  /// open. Stops when space runs low, when [keepGoing] returns false, or when
  /// the server cannot be reached.
  Future<void> prefetch(
    String eventId,
    List<Video> videos,
    Uri? Function(Video video) sourceOf, {
    bool Function()? keepGoing,
    void Function(Object error)? onFailure,
  }) async {
    for (final video in videos) {
      if (keepGoing != null && !keepGoing()) return;
      if (isCached(video.id)) continue;
      final source = sourceOf(video);
      if (source == null) return;
      if (!await hasRoomToCache()) return;
      try {
        await ensure(video, eventId, source: source);
      } catch (error) {
        onFailure?.call(error);
        return;
      }
    }
  }

  /// True when there is at least [reserveBytes] free. Removes sent videos,
  /// oldest first, to make room. An unknown amount of free space counts as room.
  Future<bool> hasRoomToCache() async {
    if (await _freeOrUnknown() >= reserveBytes) return true;
    final sent =
        _entries.values
            .where(
              (e) => e.sentAt != null && !_retained.containsKey(e.video.id),
            )
            .toList()
          ..sort((a, b) => a.sentAt!.compareTo(b.sentAt!));
    for (final entry in sent) {
      if (_retained.containsKey(entry.video.id)) continue;
      await _remove([entry]);
      if (await _freeOrUnknown() >= reserveBytes) return true;
    }
    return false;
  }

  /// Keeps files available to the native share sheet while other downloads run.
  Future<T> withRetainedVideos<T>(
    Iterable<String> ids,
    Future<T> Function() share,
  ) async {
    final retained = ids.toSet();
    for (final id in retained) {
      _retained.update(id, (count) => count + 1, ifAbsent: () => 1);
    }
    try {
      return await share();
    } finally {
      for (final id in retained) {
        final count = _retained[id]!;
        if (count == 1) {
          _retained.remove(id);
        } else {
          _retained[id] = count - 1;
        }
      }
    }
  }

  Future<int> _freeOrUnknown() async {
    final free = await native.freeDiskBytes();
    return free < 0 ? reserveBytes : free;
  }

  /// Marks videos as sent, so they are the first to go when space is needed.
  Future<void> markSent(Iterable<String> videoIds) async {
    final now = DateTime.now().toUtc();
    var changed = false;
    for (final id in videoIds) {
      final entry = _entries[id];
      if (entry != null) {
        entry.sentAt = now;
        changed = true;
      }
    }
    if (changed) {
      await _save();
      notifyListeners();
    }
  }

  /// Removes one video from the cache, for example after it was deleted.
  Future<void> forget(String videoId) async {
    final entry = _entries[videoId];
    if (entry != null) await _remove([entry]);
  }

  /// Removes every cached video of one event. The server keeps them.
  Future<void> clearEvent(String eventId) => _remove(entriesFor(eventId));

  Future<void> _remove(List<CachedVideo> victims) async {
    if (victims.isEmpty) return;
    for (final entry in victims) {
      if (!identical(_entries[entry.video.id], entry)) continue;
      _entries.remove(entry.video.id);
      final file = fileOf(entry);
      if (await file.exists()) await file.delete();
    }
    await _save();
    notifyListeners();
  }

  Future<void> _save() {
    final write = _saving.then((_) => _writeIndex());
    _saving = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  Future<void> _writeIndex() async {
    await root.create(recursive: true);
    final temp = File('${_indexFile.path}.tmp');
    await temp.writeAsString(
      jsonEncode([for (final entry in _entries.values) entry.toJson()]),
      flush: true,
    );
    await temp.rename(_indexFile.path);
  }
}
