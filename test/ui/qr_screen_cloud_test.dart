import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fotoshare_reader/app/app_model.dart';
import 'package:fotoshare_reader/data/models.dart';
import 'package:fotoshare_reader/data/native_platform.dart';
import 'package:fotoshare_reader/data/recorder_monitor.dart';
import 'package:fotoshare_reader/data/server_client.dart';
import 'package:fotoshare_reader/data/settings_store.dart';
import 'package:fotoshare_reader/data/video_cache.dart';
import 'package:fotoshare_reader/ui/gallery_screen.dart';
import 'package:fotoshare_reader/ui/qr_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestNative extends NativePlatform {
  @override
  Future<void> setBoostBrightness(bool enabled) async {}
}

class _QuietMonitor extends RecorderMonitor {
  @override
  void attach(ServerClient? client) {}
}

class _SpyClient extends ServerClient {
  _SpyClient({
    required super.address,
    super.token,
    super.onFailure,
    required super.httpClient,
    this.onPrioritize,
    this.liveStream,
  });

  final void Function(String videoId)? onPrioritize;
  final Stream<Map<String, dynamic>>? liveStream;

  @override
  Future<void> prioritizeCloudUpload(String videoId) async {
    onPrioritize?.call(videoId);
    return super.prioritizeCloudUpload(videoId);
  }

  @override
  Stream<Map<String, dynamic>> eventUpdates(String eventId) =>
      liveStream ?? const Stream.empty();
}

Video _makeVideo({
  required String id,
  String? cloudShareUrl,
  String? cloudStatus,
}) =>
    Video(
      id: id,
      eventName: 'Smith Wedding',
      size: 1024,
      streamUrl: '/api/stream/$id',
      downloadUrl: '/api/download/$id',
      shareUrl: '/s/$id',
      cloudShareUrl: cloudShareUrl,
      cloudStatus: cloudStatus,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SettingsStore settings;
  late _TestNative native;
  late Directory testCacheDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    settings = SettingsStore();
    native = _TestNative();
    testCacheDir = Platform.isWindows
        ? (Directory(
            'D:/temp/fotoshare_qr_test_${DateTime.now().microsecondsSinceEpoch}',
          )..createSync(recursive: true))
        : Directory.systemTemp.createTempSync('fotoshare_qr_test_');
    await settings.savePairing(
      address: 'http://192.168.43.20:8080',
      token: 'reader',
      serverId: 'booth',
    );
  });

  tearDown(() async {
    if (testCacheDir.existsSync()) {
      testCacheDir.deleteSync(recursive: true);
    }
  });

  AppModel buildApp({
    void Function(String videoId)? onPrioritize,
    Stream<Map<String, dynamic>>? liveStream,
    FutureOr<http.Response> Function(http.Request)? respond,
  }) {
    return AppModel(
      settings: settings,
      native: native,
      monitor: _QuietMonitor(),
      cache: VideoCache(root: testCacheDir, native: native),
      clientFactory: (address, token, onFailure) => _SpyClient(
        address: address,
        token: token,
        onFailure: onFailure,
        onPrioritize: onPrioritize,
        liveStream: liveStream,
        httpClient: MockClient((req) async {
          if (respond != null) return await respond(req);
          if (req.url.path == '/api/devices/status') {
            return http.Response(jsonEncode({'recorders': []}), 200);
          }
          if (req.url.path == '/api/health') return http.Response('ok', 200);
          return http.Response('', 204);
        }),
      ),
    );
  }

  group('QrScreen Instant Cloud QR', () {
    testWidgets(
      'renders cloud QR immediately, fires prioritize on open and swipe, and shows helper caption',
      (tester) async {
        final prioritized = <String>[];
        var slowChecks = false;
        final app = buildApp(
          onPrioritize: prioritized.add,
          // Keep connection check slow after app.start() to verify QR renders without waiting for _checkConnection()
          respond: (req) async {
            if (req.url.path == '/api/devices/status') {
              if (slowChecks) {
                await Future<void>.delayed(const Duration(seconds: 2));
              }
              return http.Response(jsonEncode({'recorders': []}), 200);
            }
            if (req.url.path == '/api/health') return http.Response('ok', 200);
            return http.Response('', 204);
          },
        );
        await app.start();
        slowChecks = true;

        final v1 = _makeVideo(
          id: 'v1',
          cloudShareUrl: 'https://fotoshare.pertauba.workers.dev/v/tok11111',
          cloudStatus: 'queued',
        );
        final v2 = _makeVideo(
          id: 'v2',
          cloudShareUrl: 'https://fotoshare.pertauba.workers.dev/v/tok22222',
          cloudStatus: 'ready',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: QrScreen(app: app, videos: [v1, v2], initialIndex: 0),
          ),
        );
        await tester.pump();

        // QR renders immediately on first frame
        expect(find.byType(QrImageView), findsOneWidget);
        expect(
          find.textContaining('using their own mobile data'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Syncing to cloud'),
          findsOneWidget,
        );
        expect(prioritized, ['v1']);

        // Swiping to second video prioritizes v2 and shows Ready online
        await tester.drag(find.byType(PageView), const Offset(-400, 0));
        await tester.pumpAndSettle();

        expect(prioritized, ['v1', 'v2']);
        expect(find.textContaining('Ready online'), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        await tester.pumpWidget(const SizedBox());
        app.dispose();
      },
    );

    testWidgets('shows PC offline status pill when cloudStatus is failed', (
      tester,
    ) async {
      final app = buildApp();
      await app.start();

      final failedVideo = _makeVideo(
        id: 'v-fail',
        cloudShareUrl: 'https://fotoshare.pertauba.workers.dev/v/tokfail1',
        cloudStatus: 'failed',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: QrScreen(app: app, videos: [failedVideo], initialIndex: 0),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('PC offline'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      app.dispose();
    });

    testWidgets(
      'AppBar fallback toggle switches between Cloud QR and Booth Wi-Fi QR',
      (tester) async {
        final app = buildApp();
        await app.start();

        final video = _makeVideo(
          id: 'v1',
          cloudShareUrl: 'https://fotoshare.pertauba.workers.dev/v/tok11111',
          cloudStatus: 'ready',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: QrScreen(app: app, videos: [video], initialIndex: 0),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('using their own mobile data'),
          findsOneWidget,
        );

        final toggle = find.textContaining('Booth Wi-Fi');
        expect(toggle, findsOneWidget);
        await tester.tap(toggle);
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Guests join the booth Wi-Fi'),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox());
        app.dispose();
      },
    );
  });

  group('GalleryScreen SSE cloudStatus updates', () {
    testWidgets(
      'updates video cloudStatus live on cloudStatus SSE event without reloading gallery',
      (tester) async {
        final sseController = StreamController<Map<String, dynamic>>();
        addTearDown(sseController.close);

        int listCalls = 0;
        final app = buildApp(
          liveStream: sseController.stream,
          respond: (req) async {
            if (req.url.path == '/api/devices/status') {
              return http.Response(jsonEncode({'recorders': []}), 200);
            }
            if (req.url.path == '/api/events/e1') {
              listCalls++;
              return http.Response(
                jsonEncode({
                  'videos': [
                    {
                      'id': 'v1',
                      'eventName': 'Wedding',
                      'size': 1024,
                      'streamUrl': '/api/stream/v1',
                      'downloadUrl': '/api/download/v1',
                      'shareUrl': '/s/tok11111',
                      'cloudShareUrl':
                          'https://fotoshare.pertauba.workers.dev/v/tok11111',
                      'cloudStatus': 'queued',
                    },
                  ],
                  'nextPageToken': null,
                }),
                200,
              );
            }
            return http.Response('ok', 200);
          },
        );
        await app.start();
        await app.connect();

        await tester.pumpWidget(
          MaterialApp(
            home: GalleryScreen(
              app: app,
              eventId: 'e1',
              eventName: 'Wedding',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(listCalls, 1);

        // Long-press the gallery tile and tap 'Show QR code' while still queued -> shows Syncing to cloud
        await tester.longPress(find.byType(InkWell).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Show QR code'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Syncing to cloud'), findsOneWidget);

        // Emit cloudStatus SSE transition while QrScreen is ALREADY open -> chip updates live!
        sseController.add({
          'type': 'cloudStatus',
          'videoId': 'v1',
          'cloudStatus': 'ready',
          'cloudShareUrl': 'https://fotoshare.pertauba.workers.dev/v/tok11111',
        });
        await tester.pumpAndSettle();

        // Gallery did NOT reload from server, and open QrScreen flipped to Ready online
        expect(listCalls, 1);
        expect(find.textContaining('Ready online'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        app.dispose();
      },
    );
  });
}
