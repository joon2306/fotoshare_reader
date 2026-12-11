import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../data/models.dart';
import '../data/native_platform.dart';
import '../data/recorder_monitor.dart';
import '../data/server_client.dart';
import '../data/settings_store.dart';
import '../data/video_cache.dart';

enum LinkState { starting, unpaired, connecting, online, offline }

/// Holds the pairing, the connection to the booth server and the shared
/// services. Screens read it and call its methods.
class AppModel extends ChangeNotifier {
  AppModel({
    required this.settings,
    required this.native,
    required this.cache,
    required this.monitor,
    ServerClient Function(Uri, String?, void Function(Object))? clientFactory,
  }) : _clientFactory = clientFactory ?? _createClient;

  final SettingsStore settings;
  final NativePlatform native;
  final VideoCache cache;
  final RecorderMonitor monitor;
  final ServerClient Function(Uri, String?, void Function(Object))
  _clientFactory;

  BoothSettings _booth = const BoothSettings();
  ServerClient? _server;
  LinkState _state = LinkState.starting;
  Future<void>? _connection;
  AppLifecycleListener? _lifecycle;
  Timer? _retry;
  Timer? _shareRetry;
  bool _foreground = true;
  bool _reportingShares = false;
  bool _shareFlushRequested = false;
  bool _disposed = false;
  bool _pairingLost = false;

  BoothSettings get booth => _booth;
  LinkState get state => _state;
  bool get pairingLost => _pairingLost;

  /// The live client, or null while offline.
  ServerClient? get server => _server;

  bool get online => _state == LinkState.online && _server != null;

  /// Resolves a server path such as `/api/thumbnail/<id>` against the current
  /// address. Null when the device is not paired.
  Uri? absolute(String? path) {
    if (!online || path == null) return null;
    return _server!.address.resolve(path);
  }

  /// The guest's share page for a video, at the PC's current address.
  Uri? shareUri(Video video) => absolute(video.shareUrl);

  Future<void> start() async {
    _booth = await settings.load();
    if (_disposed) return;
    _lifecycle = AppLifecycleListener(
      onResume: () {
        _foreground = true;
        unawaited(connect());
      },
      onHide: () {
        _foreground = false;
        _retry?.cancel();
        _shareRetry?.cancel();
        if (_booth.isPaired) {
          _replaceClient(null);
          _setState(LinkState.offline);
        }
      },
    );
    if (!_booth.isPaired) {
      _setState(LinkState.unpaired);
      return;
    }
    await connect();
  }

  /// Finds the server and makes it the live connection.
  Future<void> connect() {
    if (_disposed || !_foreground) return Future.value();
    final active = _connection;
    return active ?? _runConnection(_connect);
  }

  Future<void> _runConnection(Future<void> Function() attempt) {
    final connection = Completer<void>();
    _connection = connection.future;
    connection.complete(
      attempt().whenComplete(() {
        _connection = null;
      }),
    );
    return connection.future;
  }

  Future<void> _connect() async {
    if (_disposed || !_foreground || _state == LinkState.starting && !_booth.isPaired) return;
    if (!_booth.isPaired) {
      _setState(LinkState.unpaired);
      return;
    }
    _retry?.cancel();
    final live = _server;
    final checkedSaved =
        online &&
        live?.address == Uri.tryParse(_booth.address ?? '') &&
        live?.token == _booth.token;
    UnauthorizedException? rejected;
    if (checkedSaved) {
      try {
        await live!.checkConnection();
        unawaited(_flushShares());
        return;
      } on UnauthorizedException catch (error) {
        rejected = error;
      } catch (_) {
        // The existing connection no longer answers; locate the paired PC.
      }
      if (_disposed || !_foreground) return;
    }
    _replaceClient(null);
    _setState(LinkState.connecting);
    ServerClient? client;
    try {
      client = await _locate(rejected: rejected);
      if (_disposed) {
        client?.close();
        return;
      }
      if (client != null) {
        if (client.address.toString() != _booth.address) {
          _booth = await settings.saveAddress(client.address.toString());
        }
        if (_disposed || !_foreground) {
          client.close();
          return;
        }
        _replaceClient(client);
        _setState(LinkState.online);
        unawaited(_flushShares());
        return;
      }
    } on UnauthorizedException {
      await _forgetPairing();
      return;
    } catch (_) {
      client?.close();
    }
    if (!_disposed && _foreground) {
      _setState(LinkState.offline);
      _retry = Timer(const Duration(seconds: 15), () {
        if (WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed) {
          unawaited(connect());
        }
      });
    }
  }

  /// Queues completed sends even when the booth PC is unreachable.
  Future<void> reportShared(String? serverId, Iterable<String> ids) async {
    if (serverId == null) return;
    try {
      await settings.enqueueShares(serverId, ids);
    } catch (error) {
      debugPrint('Reader could not save a share report: $error');
    }
    unawaited(_flushShares());
  }

  Future<void> _flushShares() async {
    final client = _server;
    final serverId = _booth.serverId;
    if (!_foreground || _disposed || client == null || serverId == null) return;
    if (_reportingShares) {
      _shareFlushRequested = true;
      return;
    }
    _shareRetry?.cancel();
    _reportingShares = true;
    var retry = false;
    try {
      final pending = await settings.pendingShares(serverId);
      for (var offset = 0; offset < pending.length && identical(client, _server); offset += 8) {
        await Future.wait(pending.skip(offset).take(8).map((id) async {
          try {
            await client.markShared(id);
            await settings.removeShare(serverId, id);
          } catch (_) {
            retry = true;
          }
        }));
        if (retry) break;
      }
      retry = retry || (await settings.pendingShares(serverId)).isNotEmpty;
    } catch (error) {
      debugPrint('Reader could not update its share queue: $error');
      retry = true;
    } finally {
      _reportingShares = false;
    }
    final flushRequested = _shareFlushRequested;
    _shareFlushRequested = false;
    if (_disposed || !_foreground || _server == null) return;
    if (flushRequested || !identical(client, _server)) {
      unawaited(_flushShares());
    } else if (retry) {
      _shareRetry = Timer(
        const Duration(seconds: 3),
        () => unawaited(_flushShares()),
      );
    }
  }

  /// A burst of failures from the same connection shares one discovery.
  /// Late errors from a connection that has already been replaced are ignored.
  void reportFailure(
    Object error, {
    required ServerClient? source,
    bool recheck = false,
  }) {
    if (!online || !identical(source, _server)) return;
    if (recheck ||
        error is UnauthorizedException ||
        isConnectionFailure(error)) {
      unawaited(connect());
    }
  }

  Future<void> _forgetPairing() async {
    if (_disposed) return;
    _retry?.cancel();
    _replaceClient(null);
    _pairingLost = true;
    final previous = _booth;
    _booth = BoothSettings(
      hotspotName: previous.hotspotName,
      hotspotPassword: previous.hotspotPassword,
    );
    try {
      await settings.clearPairing();
    } catch (error) {
      debugPrint('Reader could not clear saved pairing: $error');
    }
    _setState(LinkState.unpaired);
  }

  /// Pairs with the PC using the text of its pairing QR code.
  Future<void> pair(String rawCode) async {
    final code = PairingCode.parse(rawCode);
    final device = await ServerClient.pair(code: code, deviceName: _deviceName);
    await _connection;
    if (_disposed) return;
    await _runConnection(() async {
      _booth = await settings.savePairing(
        address: device.address.toString(),
        token: device.token,
        serverId: device.serverId,
      );
      _pairingLost = false;
      await _connect();
    });
  }

  /// Saves the hotspot name and password used for the Wi-Fi join QR code.
  Future<void> saveHotspot({
    required String name,
    required String password,
  }) async {
    _booth = await settings.saveHotspot(name: name, password: password);
    notifyListeners();
  }

  /// The saved address if it answers. Otherwise the PC is looked for by its
  /// server id, because its IP address changes between hotspot sessions.
  Future<ServerClient?> _locate({UnauthorizedException? rejected}) async {
    final saved = Uri.tryParse(_booth.address ?? '');
    if (rejected == null && saved != null && saved.hasAuthority) {
      try {
        final client = await _probe(saved);
        if (client != null) return client;
      } on UnauthorizedException catch (error) {
        // A different PC may have taken the old IP. Check the paired server's
        // Bonjour identity before assuming the pairing was removed.
        rejected = error;
      }
    }
    final serverId = _booth.serverId;
    final found = serverId == null
        ? null
        : await native.discoverServer(serverId);
    final discovered = found == null ? null : Uri.tryParse(found);
    if (discovered != null && discovered.hasAuthority && discovered != saved) {
      return _probe(discovered);
    }
    if (rejected != null) throw rejected;
    return null;
  }

  Future<ServerClient?> _probe(Uri address) async {
    late final ServerClient client;
    client = _clientFactory(
      address,
      _booth.token,
      (error) => reportFailure(error, source: client),
    );
    try {
      await client.checkConnection();
      return client;
    } catch (error) {
      client.close();
      if (error is UnauthorizedException) rethrow;
      return null;
    }
  }

  static ServerClient _createClient(
    Uri address,
    String? token,
    void Function(Object) onFailure,
  ) => ServerClient(address: address, token: token, onFailure: onFailure);

  void _replaceClient(ServerClient? client) {
    final previous = _server;
    _server = client;
    monitor.attach(client);
    previous?.close();
  }

  String get _deviceName => Platform.isIOS ? 'Reader iOS' : 'Reader';

  void _setState(LinkState next) {
    _state = next;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _lifecycle?.dispose();
    _retry?.cancel();
    _shareRetry?.cancel();
    _server?.close();
    monitor.dispose();
    super.dispose();
  }
}
