import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fotoshare_reader/data/format.dart';
import 'package:fotoshare_reader/data/models.dart';
import 'package:fotoshare_reader/data/native_platform.dart';
import 'package:fotoshare_reader/data/server_client.dart';
import 'package:fotoshare_reader/data/video_cache.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

/// Reports whatever free space the test sets.
class FakeNative extends NativePlatform {
  int free = 10 * 1024 * 1024 * 1024;

  @override
  Future<int> freeDiskBytes() async => free;
}

Video videoNamed(String id, {DateTime? at}) => Video(
  id: id,
  eventName: 'Smith Wedding',
  recordedAt: at ?? DateTime.utc(2026, 12, 5, 17, 15),
  size: 4,
  streamUrl: '/api/stream/$id',
  downloadUrl: '/api/download/$id',
  shareUrl: '/s/$id',
);

void main() {
  late Directory root;
  late FakeNative native;

  setUp(() {
    // Test scratch folders live under D:/temp, per the project's temp-file rule.
    final base = Directory('D:/temp')..createSync(recursive: true);
    root = base.createTempSync('reader_cache_test_');
    native = FakeNative();
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  VideoCache cacheWith(http.Client Function() factory, {int? reserve}) =>
      VideoCache(
        root: root,
        native: native,
        reserveBytes: reserve ?? VideoCache.defaultReserveBytes,
        clientFactory: factory,
      );

  test('downloads a video once and reuses the copy', () async {
    var requests = 0;
    final cache = cacheWith(
      () => MockClient((request) async {
        requests++;
        return http.Response.bytes(
          Uint8List.fromList([1, 2, 3, 4]),
          200,
          headers: {'content-type': 'video/mp4'},
        );
      }),
    );
    await cache.load();
    final video = videoNamed('a');
    final source = Uri.parse('http://192.168.43.20:8080/api/download/a');

    final first = await cache.ensure(video, 'smith wedding', source: source);
    final second = await cache.ensure(video, 'smith wedding', source: source);

    expect(requests, 1);
    expect(
      p.basename(first.fileName),
      'Smith Wedding ${fileStamp(video.recordedAt!)}.mp4',
    );
    expect(second.bytes, 4);
    expect(cache.isCached('a'), isTrue);
    expect(await cache.fileOf(first).readAsBytes(), [1, 2, 3, 4]);
  });

  test(
    'the index survives a restart and drops entries whose file is gone',
    () async {
      final cache = cacheWith(
        () => MockClient((_) async => http.Response.bytes([9, 9, 9, 9], 200)),
      );
      await cache.load();
      await cache.ensure(
        videoNamed('keep'),
        'smith wedding',
        source: Uri.parse('http://x/d'),
      );
      await cache.ensure(
        videoNamed('lost'),
        'smith wedding',
        source: Uri.parse('http://x/d'),
      );
      await cache.markSent(['keep']);
      await cache.fileOf(cache.entry('lost')!).delete();

      final reopened = cacheWith(
        () => MockClient((_) async => http.Response('', 500)),
      );
      await reopened.load();
      expect(reopened.isCached('keep'), isTrue);
      expect(reopened.isSent('keep'), isTrue);
      expect(reopened.isCached('lost'), isFalse);
    },
  );

  test('a partial download resumes with a Range request', () async {
    String? range;
    final cache = cacheWith(
      () => MockClient((request) async {
        range = request.headers['Range'];
        return http.Response.bytes(
          [3, 4],
          206,
          headers: {'content-type': 'video/quicktime'},
        );
      }),
    );
    await cache.load();
    await File(p.join(root.path, 'videos', 'r.part')).writeAsBytes([1, 2]);

    final entry = await cache.ensure(
      videoNamed('r'),
      'smith wedding',
      source: Uri.parse('http://x/d'),
    );

    expect(range, 'bytes=2-');
    expect(p.extension(entry.fileName), '.mov');
    expect(await cache.fileOf(entry).readAsBytes(), [1, 2, 3, 4]);
  });

  test(
    'cancelling reports DownloadCancelled and keeps the partial file',
    () async {
      final cache = cacheWith(
        () => MockClient((_) async => throw http.ClientException('closed')),
      );
      await cache.load();
      final cancel = DownloadCancel()..cancel();

      await expectLater(
        cache.ensure(
          videoNamed('c'),
          'smith wedding',
          source: Uri.parse('http://x/d'),
          cancel: cancel,
        ),
        throwsA(isA<DownloadCancelled>()),
      );
      expect(cache.isCached('c'), isFalse);
    },
  );

  test('prefetch stops caching when free space is below the reserve', () async {
    var requests = 0;
    final cache = cacheWith(
      () => MockClient((_) async {
        requests++;
        return http.Response.bytes([1], 200);
      }),
      reserve: 1000,
    );
    await cache.load();
    native.free = 500;

    await cache.prefetch('smith wedding', [
      videoNamed('n1'),
      videoNamed('n2'),
    ], (video) => Uri.parse('http://x/${video.id}'));

    expect(requests, 0);
    expect(cache.entries, isEmpty);
  });

  test(
    'when space is low, sent videos are removed oldest first and nothing else',
    () async {
      // Free space: 500 before anything is removed, then 1500 after the first removal.
      final scripted = FakeNativeWithStep(steps: [500, 1500]);
      final cache = VideoCache(
        root: root,
        native: scripted,
        reserveBytes: 1000,
        clientFactory: () =>
            MockClient((_) async => http.Response.bytes([1, 2, 3, 4], 200)),
      );
      await cache.load();
      for (final id in ['old', 'newer', 'unsent']) {
        await cache.ensure(
          videoNamed(id),
          'smith wedding',
          source: Uri.parse('http://x/$id'),
        );
      }
      cache.entry('old')!.sentAt = DateTime.utc(2026, 12, 5, 19);
      cache.entry('newer')!.sentAt = DateTime.utc(2026, 12, 5, 20);

      expect(await cache.hasRoomToCache(), isTrue);
      expect(cache.isCached('old'), isFalse);
      expect(cache.isCached('newer'), isTrue);
      expect(cache.isCached('unsent'), isTrue);
    },
  );

  test('clearEvent removes only that event copies from the device', () async {
    final cache = cacheWith(
      () => MockClient((_) async => http.Response.bytes([1, 2, 3, 4], 200)),
    );
    await cache.load();
    await cache.ensure(
      videoNamed('x'),
      'smith wedding',
      source: Uri.parse('http://x/x'),
    );
    await cache.ensure(
      videoNamed('y'),
      'corporate gala',
      source: Uri.parse('http://x/y'),
    );

    final removedFile = cache.fileOf(cache.entry('x')!);
    await cache.clearEvent('smith wedding');

    expect(cache.isCached('x'), isFalse);
    expect(cache.isCached('y'), isTrue);
    expect(removedFile.existsSync(), isFalse);
  });

  test('concurrent downloads and sent marks leave a complete index', () async {
    final cache = cacheWith(
      () => MockClient((_) async => http.Response.bytes([1, 2, 3, 4], 200)),
    );
    await cache.load();
    final source = Uri.parse('http://x/download');
    await cache.ensure(videoNamed('sent'), 'event', source: source);
    await Future.wait([
      for (var i = 0; i < 12; i++)
        cache.ensure(videoNamed('$i'), 'event', source: source),
      cache.markSent(['sent']),
    ]);
    final reopened = cacheWith(
      () => MockClient((_) async => http.Response('', 500)),
    );
    await reopened.load();
    expect(reopened.entries, hasLength(13));
    expect(reopened.isSent('sent'), isTrue);
  });

  test('keeps fresh partials and removes abandoned files on load', () async {
    final dir = await Directory(p.join(root.path, 'videos')).create();
    final orphan = await File(p.join(dir.path, 'old.mp4')).writeAsBytes([1]);
    final partial = await File(p.join(dir.path, 'fresh.part'))
        .writeAsBytes([1]);
    final stale = await File(p.join(dir.path, 'stale.part')).writeAsBytes([1]);
    await stale.setLastModified(
      DateTime.now().subtract(const Duration(days: 2)),
    );
    final cache = cacheWith(
      () => MockClient((_) async => http.Response('', 500)),
    );
    await cache.load();
    expect(await orphan.exists(), isFalse);
    expect(await partial.exists(), isTrue);
    expect(await stale.exists(), isFalse);
  });

  test('migrates a flat cache entry without losing its sent marker', () async {
    final original = CachedVideo(
      video: videoNamed('old'),
      eventId: 'event',
      fileName: 'old.mov',
      bytes: 4,
      sentAt: DateTime.utc(2026, 12, 5, 20),
    );
    final dir = await Directory(p.join(root.path, 'videos')).create();
    final oldFile = await File(p.join(dir.path, original.fileName))
        .writeAsBytes([1, 2, 3, 4]);
    await File(p.join(root.path, 'index.json'))
        .writeAsString(jsonEncode([original.toJson()]));
    final cache = cacheWith(
      () => MockClient((_) async => http.Response('', 500)),
    );
    await cache.load();
    final migrated = cache.entry('old')!;
    expect(p.basename(migrated.fileName), startsWith('Smith Wedding '));
    expect(p.extension(migrated.fileName), '.mov');
    expect(migrated.sentAt, original.sentAt);
    expect(await cache.fileOf(migrated).readAsBytes(), [1, 2, 3, 4]);
    expect(await oldFile.exists(), isFalse);
  });

  for (final complete in [true, false]) {
    test(
      'handles 416 when the partial file is ${complete ? 'complete' : 'invalid'}',
      () async {
        final ranges = <String?>[];
        final cache = cacheWith(
          () => MockClient((request) async {
            final range = request.headers['Range'];
            ranges.add(range);
            if (range != null) return http.Response('', 416);
            return http.Response.bytes(
              [1, 2, 3, 4],
              200,
              headers: {'content-type': 'video/mp4'},
            );
          }),
        );
        await cache.load();
        final partial = File(p.join(root.path, 'videos', 'video.part'));
        await partial.writeAsBytes(complete ? [1, 2, 3, 4] : [9, 9]);
        if (complete) {
          await File('${partial.path}.type').writeAsString('video/quicktime');
        }
        final entry = await cache.ensure(
          videoNamed('video'),
          'event',
          source: Uri.parse('http://x/d'),
        );
        expect(ranges, complete ? ['bytes=4-'] : ['bytes=2-', null]);
        expect(p.extension(entry.fileName), complete ? '.mov' : '.mp4');
        expect(await cache.fileOf(entry).readAsBytes(), [1, 2, 3, 4]);
        expect(await partial.exists(), isFalse);
      },
    );
  }

  test(
    'a fresh download trusts the response length over the catalogue size',
    () async {
      final cache = cacheWith(
        () => MockClient(
          (_) async => http.Response.bytes(
            [1, 2, 3, 4, 5],
            200,
            headers: {'content-length': '5'},
          ),
        ),
      );
      await cache.load();
      final entry = await cache.ensure(
        videoNamed('fresh'),
        'event',
        source: Uri.parse('http://x/d'),
      );
      expect(entry.bytes, 5);
    },
  );

  test(
    'a resumed download trusts the full content range over the catalogue size',
    () async {
      final cache = cacheWith(
        () => MockClient(
          (_) async => http.Response.bytes(
            [3, 4, 5],
            206,
            headers: {'content-range': 'bytes 2-4/5', 'content-length': '3'},
          ),
        ),
      );
      await cache.load();
      await File(p.join(root.path, 'videos', 'resume.part'))
          .writeAsBytes([1, 2]);
      final entry = await cache.ensure(
        videoNamed('resume'),
        'event',
        source: Uri.parse('http://x/d'),
      );
      expect(await cache.fileOf(entry).readAsBytes(), [1, 2, 3, 4, 5]);
    },
  );

  test(
    'a 416 confirms a complete partial even when the catalogue size is stale',
    () async {
      final ranges = <String?>[];
      final cache = cacheWith(
        () => MockClient((request) async {
          ranges.add(request.headers['Range']);
          return http.Response(
            '',
            416,
            headers: {'content-range': 'bytes */5'},
          );
        }),
      );
      await cache.load();
      final part = await File(p.join(root.path, 'videos', 'complete.part'))
          .writeAsBytes([1, 2, 3, 4, 5]);
      await File('${part.path}.type').writeAsString('video/quicktime');
      final entry = await cache.ensure(
        videoNamed('complete'),
        'event',
        source: Uri.parse('http://x/d'),
      );
      expect(ranges, ['bytes=5-']);
      expect(entry.bytes, 5);
      expect(p.extension(entry.fileName), '.mov');
    },
  );

  test(
    'a truncated range is a download error and keeps the partial file',
    () async {
      final cache = cacheWith(
        () => MockClient(
          (_) async => http.Response.bytes(
            [3, 4],
            206,
            headers: {'content-range': 'bytes 2-3/5', 'content-length': '2'},
          ),
        ),
      );
      await cache.load();
      final part = await File(p.join(root.path, 'videos', 'truncated.part'))
          .writeAsBytes([1, 2]);
      await expectLater(
        cache.ensure(
          videoNamed('truncated'),
          'event',
          source: Uri.parse('http://x/d'),
        ),
        throwsA(
          isA<DownloadIncomplete>().having(
            isConnectionFailure,
            'connection failure',
            isFalse,
          ),
        ),
      );
      expect(await part.length(), 4);
      expect(cache.isCached('truncated'), isFalse);
    },
  );
  test(
    'a 416 restarts if the partial matches the catalogue but not the server',
    () async {
      final ranges = <String?>[];
      final cache = cacheWith(
        () => MockClient((request) async {
          final range = request.headers['Range'];
          ranges.add(range);
          return range != null
              ? http.Response('', 416, headers: {'content-range': 'bytes */3'})
              : http.Response.bytes(
                  [1, 2, 3],
                  200,
                  headers: {'content-length': '3'},
                );
        }),
      );
      await cache.load();
      await File(p.join(root.path, 'videos', 'oversized.part'))
          .writeAsBytes([9, 9, 9, 9]);
      final entry = await cache.ensure(
        videoNamed('oversized'),
        'event',
        source: Uri.parse('http://x/d'),
      );
      expect(ranges, ['bytes=4-', null]);
      expect(await cache.fileOf(entry).readAsBytes(), [1, 2, 3]);
    },
  );
}

/// Returns free-space readings from a list, one per call (the last repeats).
class FakeNativeWithStep extends NativePlatform {
  FakeNativeWithStep({required this.steps});

  final List<int> steps;
  int _calls = 0;

  @override
  Future<int> freeDiskBytes() async {
    final value = steps[_calls < steps.length ? _calls : steps.length - 1];
    _calls++;
    return value;
  }
}
