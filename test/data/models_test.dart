import 'package:flutter_test/flutter_test.dart';
import 'package:fotoshare_reader/data/format.dart';
import 'package:fotoshare_reader/data/models.dart';
import 'package:fotoshare_reader/data/recorder_monitor.dart';

void main() {
  group('Video.fromJson', () {
    test('reads the catalogue fields and keeps URLs relative', () {
      final video = Video.fromJson({
        'id': 'abc',
        'eventName': 'Smith Wedding',
        'recordedAt': '2026-12-05T19:15:00+02:00',
        'duration': 12.4,
        'size': 1024,
        'thumbnailUrl': '/api/thumbnail/abc',
        'streamUrl': '/api/stream/abc',
        'downloadUrl': '/api/download/abc',
        'shareUrl': '/s/tok',
      });
      expect(video.eventName, 'Smith Wedding');
      expect(video.recordedAt?.toUtc(), DateTime.utc(2026, 12, 5, 17, 15));
      expect(video.duration, 12.4);
      expect(video.thumbnailUrl, '/api/thumbnail/abc');
      expect(video.shareUrl, '/s/tok');
    });

    test('tolerates missing recording time and thumbnail', () {
      final video = Video.fromJson({
        'id': 'x',
        'eventName': 'E',
        'recordedAt': null,
        'duration': null,
        'size': 5,
        'thumbnailUrl': null,
        'streamUrl': '/api/stream/x',
        'downloadUrl': '/api/download/x',
        'shareUrl': '/s/x',
      });
      expect(video.recordedAt, isNull);
      expect(video.thumbnailUrl, isNull);
      expect(durationText(video.duration), isEmpty);
    });

    test('round-trips through toJson', () {
      final original = Video.fromJson({
        'id': 'r',
        'eventName': 'Gala',
        'recordedAt': '2026-12-05T19:15:00Z',
        'duration': 3.0,
        'size': 9,
        'thumbnailUrl': '/api/thumbnail/r',
        'streamUrl': '/api/stream/r',
        'downloadUrl': '/api/download/r',
        'shareUrl': '/s/r',
      });
      final copy = Video.fromJson(original.toJson());
      expect(copy.id, original.id);
      expect(copy.recordedAt, original.recordedAt);
      expect(copy.shareUrl, original.shareUrl);
    });
  });

  group('PairingCode.parse', () {
    test('reads address, token and server id from the PC QR code', () {
      final code = PairingCode.parse(
        '{"address":"http://192.168.43.20:8080","pairingToken":"tok","serverId":"sid"}',
      );
      expect(code.address, Uri.parse('http://192.168.43.20:8080'));
      expect(code.token, 'tok');
      expect(code.serverId, 'sid');
    });

    test('rejects text that is not a pairing code', () {
      expect(() => PairingCode.parse('hello'), throwsFormatException);
      expect(() => PairingCode.parse('[]'), throwsFormatException);
      expect(() => PairingCode.parse('{"address":"nope","pairingToken":"t"}'), throwsFormatException);
      expect(() => PairingCode.parse('{"address":"http://a:1","pairingToken":""}'), throwsFormatException);
    });
  });

  group('recorderWarning', () {
    RecorderStatus recorder({
      required String status,
      DateTime? lastSeen,
      DateTime? windowStart,
      String? event,
    }) =>
        RecorderStatus(
          deviceId: 'd',
          name: 'Saver ios',
          status: status,
          lastSeen: lastSeen,
          windowStart: windowStart,
          currentEvent: event,
        );

    test('no warning while reporting, waiting or idle', () {
      for (final status in ['reporting', 'waiting', 'idle']) {
        expect(recorderWarning(recorder(status: status)), isNull);
      }
    });

    test('not reporting since the last heartbeat', () {
      final text = recorderWarning(recorder(
        status: 'not_reporting',
        lastSeen: DateTime(2026, 12, 5, 19, 54),
        windowStart: DateTime(2026, 12, 5, 18),
      ));
      expect(text, startsWith('Recorder phone not reporting since 19:54.'));
      expect(text, endsWith('Open Fotoshare Saver on the booth iPhone.'));
    });

    test('never started for the event when there was no heartbeat in the window', () {
      final text = recorderWarning(recorder(
        status: 'not_reporting',
        lastSeen: null,
        windowStart: DateTime(2026, 12, 5, 18),
        event: 'Smith Wedding',
      ));
      expect(text, startsWith('Recorder phone has not started for Smith Wedding.'));
    });

    test('a heartbeat from before this window also counts as not started', () {
      final text = recorderWarning(recorder(
        status: 'not_reporting',
        lastSeen: DateTime(2026, 12, 4, 23, 0),
        windowStart: DateTime(2026, 12, 5, 18),
        event: 'Corporate Gala',
      ));
      expect(text, startsWith('Recorder phone has not started for Corporate Gala.'));
    });
  });

  group('formatting', () {
    test('durationText', () {
      expect(durationText(65), '1:05');
      expect(durationText(3723), '1:02:03');
      expect(durationText(null), '');
      expect(durationText(-1), '');
    });

    test('fileSafeName removes characters Windows and iOS reject', () {
      expect(fileSafeName('Ana & José: 30th / Party?'), 'Ana & José_ 30th _ Party_');
      expect(fileSafeName('  '), 'Video');
    });

    test('wifiQrPayload escapes separators', () {
      expect(wifiQrPayload('Fotoshare Booth', 'pa;ss:1'), r'WIFI:T:WPA;S:Fotoshare Booth;P:pa\;ss\:1;;');
      expect(wifiQrPayload('Open', ''), 'WIFI:T:nopass;S:Open;;');
    });
  });
}
