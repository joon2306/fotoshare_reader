import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fotoshare_reader/data/models.dart';
import 'package:fotoshare_reader/data/server_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('Video cloud fields', () {
    test('fromJson parses nullable cloudShareUrl and cloudStatus', () {
      final video = Video.fromJson({
        'id': 'vid-1',
        'eventName': 'Smith Wedding',
        'recordedAt': '2026-12-05T19:15:00Z',
        'duration': 15.0,
        'size': 2048,
        'thumbnailUrl': '/api/thumbnail/vid-1',
        'streamUrl': '/api/stream/vid-1',
        'downloadUrl': '/api/download/vid-1',
        'shareUrl': '/s/tok12345',
        'cloudShareUrl': 'https://fotoshare.pertauba.workers.dev/v/tok12345',
        'cloudStatus': 'queued',
      });

      expect(
        video.cloudShareUrl,
        'https://fotoshare.pertauba.workers.dev/v/tok12345',
      );
      expect(video.cloudStatus, 'queued');
    });

    test('fromJson defaults cloudShareUrl and cloudStatus to null when omitted', () {
      final video = Video.fromJson({
        'id': 'vid-2',
        'eventName': 'Gala',
        'size': 1024,
        'streamUrl': '/api/stream/vid-2',
        'downloadUrl': '/api/download/vid-2',
        'shareUrl': '/s/tok99999',
      });

      expect(video.cloudShareUrl, isNull);
      expect(video.cloudStatus, isNull);
    });

    test('toJson round-trips cloudShareUrl and cloudStatus', () {
      final original = Video.fromJson({
        'id': 'vid-3',
        'eventName': 'Party',
        'size': 512,
        'streamUrl': '/api/stream/vid-3',
        'downloadUrl': '/api/download/vid-3',
        'shareUrl': '/s/tok33333',
        'cloudShareUrl': 'https://fotoshare.pertauba.workers.dev/v/tok33333',
        'cloudStatus': 'ready',
      });

      final roundTripped = Video.fromJson(original.toJson());
      expect(roundTripped.cloudShareUrl, original.cloudShareUrl);
      expect(roundTripped.cloudStatus, original.cloudStatus);
    });
  });

  group('ServerClient.prioritizeCloudUpload', () {
    final address = Uri.parse('http://192.168.43.20:8080');

    test('sends POST /api/videos/<id>/prioritize with bearer token', () async {
      late http.Request seen;
      final client = ServerClient(
        address: address,
        token: 'reader-secret',
        httpClient: MockClient((request) async {
          seen = request;
          return http.Response('', 204);
        }),
      );

      await client.prioritizeCloudUpload('clip-42');
      expect(seen.method, 'POST');
      expect(
        seen.url.toString(),
        'http://192.168.43.20:8080/api/videos/clip-42/prioritize',
      );
      expect(seen.headers['Authorization'], 'Bearer reader-secret');
    });

    test('is best-effort and does not throw on 404 or network error', () async {
      final notFoundClient = ServerClient(
        address: address,
        token: 't',
        httpClient: MockClient((_) async => http.Response('not found', 404)),
      );
      await expectLater(
        notFoundClient.prioritizeCloudUpload('missing'),
        completes,
      );

      final offlineClient = ServerClient(
        address: address,
        token: 't',
        httpClient: MockClient((_) async => throw const SocketException('offline')),
      );
      await expectLater(
        offlineClient.prioritizeCloudUpload('clip-42'),
        completes,
      );
    });
  });
}
