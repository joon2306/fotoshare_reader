import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fotoshare_reader/data/native_platform.dart';
import 'package:fotoshare_reader/data/settings_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('NativePlatform.shareFiles', () {
    const channel = MethodChannel('com.fotoshare.reader/platform');
    late Object? reply;

    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          expect(call.method, 'shareFiles');
          expect(call.arguments, {'paths': ['/tmp/a.mp4']});
          return reply;
        },
      );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('a completed share is sent', () async {
      reply = {'completed': true, 'activity': 'com.apple.UIKit.activity.AirDrop'};
      expect(await NativePlatform().shareFiles(['/tmp/a.mp4']), ShareOutcome.sent);
    });

    test('a dismissed sheet is not sent', () async {
      reply = {'completed': false, 'activity': ''};
      expect(await NativePlatform().shareFiles(['/tmp/a.mp4']), ShareOutcome.notSent);
    });

    test('choosing Help is reported as help, even though the share did not complete', () async {
      reply = {'completed': false, 'activity': NativePlatform.helpActivityType};
      expect(await NativePlatform().shareFiles(['/tmp/a.mp4']), ShareOutcome.help);
    });

    test('a missing result counts as not sent', () async {
      reply = null;
      expect(await NativePlatform().shareFiles(['/tmp/a.mp4']), ShareOutcome.notSent);
    });
  });

  group('SettingsStore', () {
    test('the token and hotspot password are read back from secure storage', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final store = SettingsStore();

      await store.savePairing(
        address: 'http://192.168.43.20:8080',
        token: 'device-token',
        serverId: 'sid',
      );
      final saved = await store.saveHotspot(name: 'Fotoshare Booth', password: 'pa55');

      expect(saved.isPaired, isTrue);
      expect(saved.token, 'device-token');
      expect(saved.serverId, 'sid');
      expect(saved.hotspotName, 'Fotoshare Booth');
      expect(saved.hotspotPassword, 'pa55');
    });

    test('the token is not written to preferences', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      await SettingsStore().savePairing(
        address: 'http://192.168.43.20:8080',
        token: 'device-token',
        serverId: 'sid',
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), isNot(contains('server.token')));
      expect(prefs.getString('server.address'), 'http://192.168.43.20:8080');
    });
  });
}
