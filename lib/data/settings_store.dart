import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pairing details and booth Wi-Fi details kept on the Reader device.
class BoothSettings {
  const BoothSettings({
    this.address,
    this.token,
    this.serverId,
    this.hotspotName,
    this.hotspotPassword,
  });

  /// Last known address of the PC, for example `http://192.168.43.20:8080`.
  final String? address;

  /// Paired device token. Kept in the Keychain.
  final String? token;
  final String? serverId;

  /// Name and password of the booth hotspot, used for the Wi-Fi join QR code.
  /// The password is kept in the Keychain.
  final String? hotspotName;
  final String? hotspotPassword;

  bool get isPaired => address != null && token != null;
}

/// Stores the address and names in preferences, and the device token and the
/// hotspot password in the iOS Keychain (readable after the first unlock).
class SettingsStore {
  SettingsStore({FlutterSecureStorage? secure})
    : _secure =
          secure ??
          const FlutterSecureStorage(
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.first_unlock,
            ),
          );

  static const _addressKey = 'server.address';
  static const _serverIdKey = 'server.id';
  static const _hotspotNameKey = 'booth.wifiName';
  static const _tokenKey = 'server.token';
  static const _hotspotPasswordKey = 'booth.wifiPassword';

  final FlutterSecureStorage _secure;

  Future<BoothSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return BoothSettings(
      address: prefs.getString(_addressKey),
      serverId: prefs.getString(_serverIdKey),
      hotspotName: prefs.getString(_hotspotNameKey),
      token: await _secure.read(key: _tokenKey),
      hotspotPassword: await _secure.read(key: _hotspotPasswordKey),
    );
  }

  Future<BoothSettings> savePairing({
    required String address,
    required String token,
    required String serverId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_addressKey, address);
    await prefs.setString(_serverIdKey, serverId);
    await _secure.write(key: _tokenKey, value: token);
    return load();
  }

  Future<BoothSettings> saveAddress(String address) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_addressKey, address);
    return load();
  }

  // Separate entries keep an enqueue from overwriting acknowledgements for other videos.
  String _sharePrefix(String serverId) => 'share.pending.${Uri.encodeComponent(serverId)}.';

  Future<void> enqueueShares(String serverId, Iterable<String> videoIds) async {
    final prefs = await SharedPreferences.getInstance();
    final prefix = _sharePrefix(serverId);
    await Future.wait(videoIds.toSet().map((id) async {
      if (!await prefs.setBool('$prefix$id', true)) {
        throw StateError('Could not save a share report.');
      }
    }));
  }

  Future<List<String>> pendingShares(String serverId) async {
    final prefs = await SharedPreferences.getInstance();
    final prefix = _sharePrefix(serverId);
    return [
      for (final key in prefs.getKeys())
        if (key.startsWith(prefix)) key.substring(prefix.length),
    ];
  }

  Future<void> removeShare(String serverId, String videoId) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove('${_sharePrefix(serverId)}$videoId')) {
      throw StateError('Could not remove a sent share report.');
    }
  }

  Future<BoothSettings> clearPairing() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_addressKey);
    await prefs.remove(_serverIdKey);
    await _secure.delete(key: _tokenKey);
    return load();
  }

  Future<BoothSettings> saveHotspot({
    required String name,
    required String password,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_hotspotNameKey, name);
    await _secure.write(key: _hotspotPasswordKey, value: password);
    return load();
  }
}
