import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fotoshare_reader/data/models.dart';
import 'package:fotoshare_reader/data/server_client.dart';
import 'package:fotoshare_reader/data/sse.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('decodeSseMessages', () {
    test(
      'yields one JSON object per blank-line-terminated data block',
      () async {
        final lines = Stream.fromIterable([
          ': connected',
          'data: {"type":"added","videoId":"a"}',
          '',
          ': keepalive',
          'data: {"type":"deleted","videoId":"b"}',
          '',
        ]);
        final messages = await decodeSseMessages(lines).toList();
        expect(messages, [
          {'type': 'added', 'videoId': 'a'},
          {'type': 'deleted', 'videoId': 'b'},
        ]);
      },
    );

    test('skips malformed payloads without ending the stream', () async {
      final lines = Stream.fromIterable([
        'data: not json',
        '',
        'data: {"type":"recorderStatus"}',
        '',
      ]);
      expect(await decodeSseMessages(lines).toList(), [
        {'type': 'recorderStatus'},
      ]);
    });
  });

  group('ServerClient', () {
    final address = Uri.parse('http://192.168.43.20:8080');

    test('listEvents sends the bearer token and parses events', () async {
      late http.Request seen;
      final client = ServerClient(
        address: address,
        token: 'secret',
        httpClient: MockClient((request) async {
          seen = request;
          return http.Response(
            jsonEncode({
              'events': [
                {
                  'id': 'smith wedding',
                  'name': 'Smith Wedding',
                  'videoCount': 3,
                  'latestVideoAt': '2026-12-05T19:15:00+02:00',
                  'coverThumbnailUrl': '/api/thumbnail/a',
                },
              ],
            }),
            200,
          );
        }),
      );
      final events = await client.listEvents();
      expect(seen.url.toString(), 'http://192.168.43.20:8080/api/events');
      expect(seen.headers['Authorization'], 'Bearer secret');
      expect(events.single.name, 'Smith Wedding');
      expect(events.single.videoCount, 3);
    });

    test(
      'listVideos encodes the event id and passes the page offset',
      () async {
        late Uri seen;
        final client = ServerClient(
          address: address,
          token: 't',
          httpClient: MockClient((request) async {
            seen = request.url;
            return http.Response(
              jsonEncode({'videos': [], 'nextPageToken': null}),
              200,
            );
          }),
        );
        await client.listVideos('smith wedding', pageToken: '50');
        expect(seen.path, '/api/events/smith%20wedding');
        expect(seen.queryParameters, {'limit': '50', 'offset': '50'});
      },
    );

    test(
      'deleteVideo treats 404 as already deleted and throws on 401',
      () async {
        final gone = ServerClient(
          address: address,
          token: 't',
          httpClient: MockClient(
            (_) async => http.Response('{"error":"not_found"}', 404),
          ),
        );
        await gone.deleteVideo('x');

        final unauthorised = ServerClient(
          address: address,
          token: 'wrong',
          httpClient: MockClient(
            (_) async => http.Response('{"error":"unauthorized"}', 401),
          ),
        );
        expect(
          () => unauthorised.deleteVideo('x'),
          throwsA(isA<UnauthorizedException>()),
        );
      },
    );

    test(
      'playback probe asks for one byte and only 404 means missing',
      () async {
        var status = 206;
        final client = ServerClient(
          address: address,
          httpClient: MockClient((request) async {
            expect(request.method, 'GET');
            expect(request.url.path, '/api/stream/x');
            expect(request.headers['Range'], 'bytes=0-0');
            return http.Response('', status);
          }),
        );
        addTearDown(client.close);
        expect(await client.videoIsMissing('/api/stream/x'), isFalse);
        status = 503;
        expect(await client.videoIsMissing('/api/stream/x'), isFalse);
        status = 404;
        expect(await client.videoIsMissing('/api/stream/x'), isTrue);
      },
    );

    test('isReachable checks the health endpoint', () async {
      final ok = await ServerClient.isReachable(
        address,
        httpClient: MockClient((request) async {
          expect(request.url.path, '/api/health');
          return http.Response('{}', 200);
        }),
      );
      expect(ok, isTrue);

      final down = await ServerClient.isReachable(
        address,
        httpClient: MockClient(
          (_) async => throw http.ClientException('no route'),
        ),
      );
      expect(down, isFalse);
    });

    test(
      'pair exchanges the code for a device token and checks the server id',
      () async {
        final code = PairingCode.parse(
          '{"address":"http://192.168.43.20:8080","pairingToken":"pt","serverId":"sid"}',
        );
        late Map<String, dynamic> sent;
        final device = await ServerClient.pair(
          code: code,
          deviceName: 'Reader iOS',
          httpClient: MockClient((request) async {
            expect(request.headers['X-Fotoshare-App'], startsWith('fotoshare_reader/'));
            sent = jsonDecode(request.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'deviceId': 'd',
                'deviceToken': 'dt',
                'serverId': 'sid',
              }),
              201,
            );
          }),
        );
        expect(sent, {
          'app': 'fotoshare_reader',
          'deviceName': 'Reader iOS',
          'pairingToken': 'pt',
        });
        expect(device.token, 'dt');
        expect(device.serverId, 'sid');
      },
    );

    test('pair refuses a server whose id does not match the code', () async {
      final code = PairingCode.parse(
        '{"address":"http://192.168.43.20:8080","pairingToken":"pt","serverId":"expected"}',
      );
      expect(
        () => ServerClient.pair(
          code: code,
          deviceName: 'Reader',
          httpClient: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'deviceId': 'd',
                'deviceToken': 'dt',
                'serverId': 'other',
              }),
              201,
            ),
          ),
        ),
        throwsFormatException,
      );
    });
  });
}
