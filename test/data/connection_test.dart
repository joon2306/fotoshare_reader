import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fotoshare_reader/app/app_model.dart';
import 'package:fotoshare_reader/data/native_platform.dart';
import 'package:fotoshare_reader/data/recorder_monitor.dart';
import 'package:fotoshare_reader/data/server_client.dart';
import 'package:fotoshare_reader/data/settings_store.dart';
import 'package:fotoshare_reader/data/video_cache.dart';
import 'package:fotoshare_reader/ui/gallery_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const original = 'http://192.168.43.20:8080';
  const relocated = 'http://192.168.43.57:8080';
  late SettingsStore settings;
  late _Discovery native;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    settings = SettingsStore();
    native = _Discovery();
    await settings.savePairing(
      address: original,
      token: 'reader',
      serverId: 'booth',
    );
  });

  AppModel model(
    FutureOr<http.Response> Function(http.Request) respond, {
    Stream<Map<String, dynamic>> Function()? live,
  }) {
    return AppModel(
      settings: settings,
      native: native,
      monitor: _QuietMonitor(),
      cache: VideoCache(root: Directory('D:/temp'), native: native),
      clientFactory: (address, token, onFailure) => _Client(
        address: address,
        token: token,
        onFailure: onFailure,
        httpClient: MockClient((request) async => await respond(request)),
        live: live,
      ),
    );
  }

  test('retried share reports stay queued across Reader restarts', () async {
    await settings.enqueueShares('booth', ['clip-a', 'clip-b']);
    await settings.enqueueShares('another-booth', ['clip-other']);

    var available = false;
    final sent = <String>[];
    http.Response respond(http.Request request) {
      if (request.url.path.endsWith('/shared')) {
        if (!available) return http.Response('', 503);
        expect(request.method, 'POST');
        expect(request.headers['Authorization'], 'Bearer reader');
        sent.add(request.url.pathSegments[2]);
        return http.Response('', 204);
      }
      return http.Response('{"recorders":[]}', 200);
    }

    final first = model(respond);
    await first.start();
    await Future<void>.delayed(Duration.zero);
    expect(await settings.pendingShares('booth'), unorderedEquals(['clip-a', 'clip-b']));
    first.dispose();

    available = true;
    final second = model(respond);
    addTearDown(second.dispose);
    await second.start();
    await Future<void>.delayed(Duration.zero);
    expect(sent, unorderedEquals(['clip-a', 'clip-b']));
    expect(await settings.pendingShares('booth'), isEmpty);
    expect(await settings.pendingShares('another-booth'), ['clip-other']);
  });

  test('failure bursts share one discovery and move guest links to the new address', () async {
    var unavailable = false;
    final discovery = Completer<String?>();
    final discovering = Completer<void>();
    native.find = () {
      discovering.complete();
      return discovery.future;
    };
    final app = model((request) {
      if (unavailable && request.url.host == Uri.parse(original).host) {
        throw const SocketException('booth left network');
      }
      return http.Response('{"recorders":[]}', 200);
    });
    addTearDown(app.dispose);
    await app.start();
    final previous = app.server!;
    unavailable = true;
    await expectLater(previous.listEvents(), throwsA(isA<SocketException>()));
    await discovering.future;
    expect(app.state, LinkState.connecting);
    final first = app.connect();
    final second = app.connect();
    expect(identical(first, second), isTrue);
    expect(app.absolute('/s/guest'), isNull);
    discovery.complete(relocated);
    await first;
    expect(native.attempts, 1);
    expect(app.absolute('/s/guest').toString(), '$relocated/s/guest');
    expect((await settings.load()).address, relocated);
    app.reportFailure(const SocketException('old failure'), source: previous);
    expect(app.online, isTrue);
  });

  test('401 on the old IP can recover by finding the paired PC', () async {
    native.find = () async => relocated;
    final app = model(
      (request) => request.url.host == Uri.parse(original).host
          ? http.Response('{}', 401)
          : http.Response('{"recorders":[]}', 200),
    );
    addTearDown(app.dispose);
    await app.start();
    expect(app.server?.address.toString(), relocated);
    expect(app.booth.token, 'reader');
  });

  test(
    'a revoked device returns to setup and retains hotspot settings',
    () async {
      await settings.saveHotspot(name: 'Booth', password: 'wifi');
      final app = model((_) => http.Response('{"error":"unauthorized"}', 401));
      addTearDown(app.dispose);
      await app.start();
      expect(app.state, LinkState.unpaired);
      expect(app.pairingLost, isTrue);
      final saved = await settings.load();
      expect(saved.address, isNull);
      expect(saved.serverId, isNull);
      expect(saved.token, isNull);
      expect(saved.hotspotPassword, 'wifi');
    },
  );

  test(
    'foreground and manual checks keep a healthy client and its listeners',
    () async {
      var probes = 0;
      final app = model((_) {
        probes++;
        return http.Response('{"recorders":[]}', 200);
      });
      addTearDown(app.dispose);
      await app.start();
      final current = app.server;
      final monitor = app.monitor as _QuietMonitor;
      final attached = monitor.attachments;
      var notifications = 0;
      app.addListener(() => notifications++);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await app.connect();
      expect(probes, 2);
      await app.connect();
      expect(probes, 3);
      expect(identical(app.server, current), isTrue);
      expect(monitor.attachments, attached);
      expect(notifications, 0);
      expect(native.attempts, 0);
    },
  );

  testWidgets(
    'a same-address reconnect keeps fetched pages and scroll position',
    (tester) async {
      var available = true;
      final offsets = <String?>[];
      final messages = StreamController<Map<String, dynamic>>.broadcast();
      final app = model((request) {
        if (!available) throw const SocketException('offline');
        if (request.url.path == '/api/devices/status') {
          return http.Response('{}', 200);
        }
        final offset = request.url.queryParameters['offset'];
        offsets.add(offset);
        final start = offset == null ? 0 : int.parse(offset);
        return http.Response(
          jsonEncode({
            'videos': [
              for (var i = start; i < start + 30; i++)
                {
                  'id': 'video-$i',
                  'eventName': 'Wedding',
                  'size': 4,
                  'streamUrl': '/api/stream/video-$i',
                  'downloadUrl': '/api/download/video-$i',
                  'shareUrl': '/s/video-$i',
                },
            ],
            'nextPageToken': offset == null ? '30' : null,
          }),
          200,
        );
      }, live: () => messages.stream);
      await app.start();
      await tester.pumpWidget(
        MaterialApp(
          home: GalleryScreen(app: app, eventId: 'event', eventName: 'Wedding'),
        ),
      );
      await tester.pumpAndSettle();
      GridView grid() => tester.widget<GridView>(find.byType(GridView));
      final scroll = grid().controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent - 20);
      await tester.pumpAndSettle();
      expect(grid().childrenDelegate.estimatedChildCount, 60);
      final previousOffset = scroll.offset;
      expect(previousOffset, greaterThan(0));

      available = false;
      await app.connect();
      await tester.pumpAndSettle();
      expect(app.state, LinkState.offline);
      available = true;
      await app.connect();
      await tester.pumpAndSettle();
      expect(app.online, isTrue);
      expect(grid().childrenDelegate.estimatedChildCount, 60);
      expect(scroll.offset, closeTo(previousOffset, 1));
      expect(offsets, [null, '30', null]);

      await tester.pumpWidget(const SizedBox());
      app.dispose();
      await messages.close();
    },
  );

  testWidgets(
    'an open offline gallery reloads and subscribes when the PC returns',
    (tester) async {
      var available = false;
      var subscriptions = 0;
      var galleryRequests = 0;
      final seen = <String>[];
      final messages = StreamController<Map<String, dynamic>>.broadcast();
      final app = model(
        (request) {
          seen.add(request.url.toString());
          if (!available) throw const SocketException('offline');
          if (request.url.path == '/api/devices/status') {
            return http.Response('{}', 200);
          }
          galleryRequests++;
          return http.Response(
            jsonEncode({'videos': [], 'nextPageToken': null}),
            200,
          );
        },
        live: () {
          subscriptions++;
          return messages.stream;
        },
      );
      await app.start();
      await tester.pumpWidget(
        MaterialApp(
          home: GalleryScreen(app: app, eventId: 'event', eventName: 'Wedding'),
        ),
      );
      expect(find.textContaining('No cached videos'), findsOneWidget);
      expect(subscriptions, 0);
      available = true;
      await app.connect();
      await tester.pumpAndSettle();
      expect(app.state, LinkState.online);
      expect(subscriptions, 1);
      expect(galleryRequests, 1, reason: seen.join(' | '));
      expect(seen.last, '$original/api/events/event?limit=50');
      expect(
        find.text('No videos in this event yet.'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((text) => text.data)
            .join(' | '),
      );
      messages.add({'type': 'added', 'videoId': 'new'});
      await tester.pump();
      expect(galleryRequests, 2);

      await tester.pumpWidget(const SizedBox());
      app.dispose();
      await messages.close();
    },
  );
}

class _Discovery extends NativePlatform {
  Future<String?> Function() find = () async => null;
  int attempts = 0;

  @override
  Future<String?> discoverServer(String serverId) {
    expect(serverId, 'booth');
    attempts++;
    return find();
  }
}

class _QuietMonitor extends RecorderMonitor {
  int attachments = 0;

  @override
  void attach(ServerClient? client) => attachments++;
}

class _Client extends ServerClient {
  _Client({
    required super.address,
    super.token,
    super.onFailure,
    super.httpClient,
    this.live,
  });
  final Stream<Map<String, dynamic>> Function()? live;

  @override
  Stream<Map<String, dynamic>> eventUpdates(String eventId) => live!();
}
