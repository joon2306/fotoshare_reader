import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'sse.dart';

class ServerException implements Exception {
  const ServerException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'Server error $statusCode: $message';
}

class UnauthorizedException extends ServerException {
  const UnauthorizedException(String message) : super(401, message);
}

bool isConnectionFailure(Object error) =>
    error is SocketException ||
    error is HttpException ||
    error is TimeoutException ||
    error is http.ClientException;

/// A device that has just been paired with the booth server.
class PairedDevice {
  const PairedDevice({
    required this.address,
    required this.token,
    required this.serverId,
  });

  final Uri address;
  final String token;
  final String serverId;
}

/// HTTP client for the Saver and Reader API (see server/README.md).
///
/// The booth network has no internet, so every call is a plain HTTP request
/// to the PC's current address.
class ServerClient {
  ServerClient({
    required this.address,
    this.token,
    http.Client? httpClient,
    this.onFailure,
  }) : _http = httpClient ?? http.Client();

  static const _timeout = Duration(seconds: 15);
  static const _appId = 'fotoshare_reader';
  static Map<String, String> _appHeaders = const {
    'X-Fotoshare-App': '$_appId/unknown',
  };

  static Map<String, String> get appHeaders => _appHeaders;

  static void setAppVersion(String version) {
    _appHeaders = Map.unmodifiable({'X-Fotoshare-App': '$_appId/$version'});
  }

  final Uri address;

  /// Paired device token. Needed for everything except guest links, thumbnails
  /// and the health check.
  final String? token;
  final http.Client _http;
  final void Function(Object error)? onFailure;

  /// True when the server answers its health check at [address].
  static Future<bool> isReachable(
    Uri address, {
    http.Client? httpClient,
  }) async {
    final client = httpClient ?? http.Client();
    try {
      final response = await client
          .get(
            address.replace(pathSegments: ['api', 'health']),
            headers: appHeaders,
          )
          .timeout(const Duration(seconds: 3));
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      if (httpClient == null) client.close();
    }
  }

  /// Exchanges the pairing code for a device token.
  static Future<PairedDevice> pair({
    required PairingCode code,
    required String deviceName,
    http.Client? httpClient,
  }) async {
    final client = httpClient ?? http.Client();
    try {
      final response = await client
          .post(
            code.address.replace(pathSegments: ['api', 'pair']),
            headers: {...appHeaders, 'Content-Type': 'application/json'},
            body: jsonEncode({
              'app': _appId,
              'deviceName': deviceName,
              'pairingToken': code.token,
            }),
          )
          .timeout(_timeout);
      final body = _decode(response, expected: 201);
      final serverId = body['serverId'] as String;
      if (code.serverId != null && code.serverId != serverId) {
        throw const FormatException(
          'The server did not match its pairing code.',
        );
      }
      return PairedDevice(
        address: code.address,
        token: body['deviceToken'] as String,
        serverId: serverId,
      );
    } finally {
      if (httpClient == null) client.close();
    }
  }

  Uri _api(List<String> segments, [Map<String, String>? query]) => address
      .replace(pathSegments: ['api', ...segments], queryParameters: query);

  Map<String, String> get _authHeaders => {
    ...appHeaders,
    if (token != null) 'Authorization': 'Bearer $token',
  };

  Future<T> _observe<T>(Future<T> Function() request) async {
    try {
      return await request();
    } catch (error) {
      _report(error);
      rethrow;
    }
  }

  void _report(Object error) {
    if (error is UnauthorizedException || isConnectionFailure(error)) {
      onFailure?.call(error);
    }
  }

  Future<Map<String, dynamic>> _get(Uri uri, {Duration timeout = _timeout}) =>
      _observe(
        () async => _decode(
          await _http.get(uri, headers: _authHeaders).timeout(timeout),
        ),
      );

  /// Checks reachability and whether the current pairing still works.
  Future<void> checkConnection() async {
    await _get(
      _api(['devices', 'status']),
      timeout: const Duration(seconds: 3),
    );
  }

  Future<List<ServerEvent>> listEvents() async {
    final body = await _get(_api(['events']));
    return [
      for (final item in body['events'] as List<dynamic>)
        ServerEvent.fromJson(item as Map<String, dynamic>),
    ];
  }

  /// One page of an event, newest first. Pass [pageToken] from the previous page.
  Future<VideoPage> listVideos(
    String eventId, {
    String? pageToken,
    int limit = 50,
  }) async {
    final body = await _get(
      _api(['events', eventId], {'limit': '$limit', 'offset': ?pageToken}),
    );
    return VideoPage(
      videos: [
        for (final item in body['videos'] as List<dynamic>)
          Video.fromJson(item as Map<String, dynamic>),
      ],
      nextPageToken: body['nextPageToken'] as String?,
    );
  }

  /// Deletes a video. A video that is already gone counts as deleted.
  Future<void> deleteVideo(String videoId) => _observe(() async {
    final response = await _http
        .delete(_api(['videos', videoId]), headers: _authHeaders)
        .timeout(_timeout);
    if (response.statusCode == 204 || response.statusCode == 404) return;
    throw _responseError(response.statusCode, _errorText(response));
  });

  /// Reports a completed share. If the video is gone, there is nothing to update.
  Future<void> markShared(String videoId) => _observe(() async {
    final response = await _http
        .post(_api(['videos', videoId, 'shared']), headers: _authHeaders)
        .timeout(const Duration(seconds: 3));
    if (response.statusCode == 204 || response.statusCode == 404) return;
    throw _responseError(response.statusCode, _errorText(response));
  });

  /// Asks the PC to move [videoId] to the front of the cloud upload queue.
  /// Best-effort and non-blocking so QR rendering never waits on it.
  Future<void> prioritizeCloudUpload(String videoId) async {
    try {
      await _http
          .post(_api(['videos', videoId, 'prioritize']), headers: _authHeaders)
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      // Best-effort only.
    }
  }

  Future<List<RecorderStatus>> recorderStatuses() async {
    final body = await _get(_api(['devices', 'status']));
    return [
      for (final item in body['recorders'] as List<dynamic>)
        RecorderStatus.fromJson(item as Map<String, dynamic>),
    ];
  }

  /// Live `added` and `deleted` messages for one event. Stays open until cancelled.
  Stream<Map<String, dynamic>> eventUpdates(String eventId) =>
      _sse(_api(['subscribe', eventId]));

  /// Live recorder status changes. Stays open until cancelled.
  Stream<Map<String, dynamic>> recorderUpdates() =>
      _sse(_api(['status', 'subscribe']));

  Stream<Map<String, dynamic>> _sse(Uri uri) async* {
    try {
      final request = http.Request('GET', uri)
        ..headers.addAll({..._authHeaders, 'Accept': 'text/event-stream'});
      final response = await _http.send(request).timeout(_timeout);
      if (response.statusCode != 200) {
        await response.stream.drain<void>().timeout(_timeout);
        throw _responseError(
          response.statusCode,
          'Live updates are unavailable.',
        );
      }
      // The server sends a keepalive every 15 seconds.
      await for (final message in decodeSseBytes(
        response.stream.timeout(const Duration(seconds: 40)),
      )) {
        yield message;
      }
      _report(http.ClientException('Live update stream closed', uri));
    } catch (error) {
      _report(error);
      rethrow;
    }
  }

  /// Probes one byte so a playback error only counts as missing on HTTP 404.
  Future<bool> videoIsMissing(String streamPath) => _observe(() async {
    final request = http.Request('GET', address.resolve(streamPath))
      ..headers.addAll(appHeaders)
      ..headers['Range'] = 'bytes=0-0';
    final response = await _http.send(request).timeout(_timeout);
    // Cancel rather than downloading the video if the server ignores Range.
    await response.stream.listen((_) {}).cancel();
    return response.statusCode == 404;
  });

  void close() => _http.close();

  static Map<String, dynamic> _decode(
    http.Response response, {
    int expected = 200,
  }) {
    if (response.statusCode != expected) {
      throw _responseError(response.statusCode, _errorText(response));
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  static ServerException _responseError(int status, String message) =>
      status == 401
      ? UnauthorizedException(message)
      : ServerException(status, message);

  static String _errorText(http.Response response) {
    try {
      final body = jsonDecode(response.body);
      if (body is Map && body['error'] is String) {
        return body['error'] as String;
      }
    } catch (_) {
      // Not JSON; fall through to the status code.
    }
    return 'HTTP ${response.statusCode}';
  }
}
