import 'dart:convert';

/// Plain values read from the Fotoshare server.
///
/// URLs stay relative (for example `/api/stream/<id>`). The booth server's
/// address can change between events, so the UI resolves them against the
/// address that is current when it draws them.

DateTime? _time(Object? value) => value is String ? DateTime.tryParse(value) : null;

class ServerEvent {
  const ServerEvent({
    required this.id,
    required this.name,
    required this.videoCount,
    this.latestVideoAt,
    this.coverThumbnailUrl,
  });

  /// The server's folder key. Use it in URL paths.
  final String id;
  final String name;
  final int videoCount;
  final DateTime? latestVideoAt;
  final String? coverThumbnailUrl;

  factory ServerEvent.fromJson(Map<String, dynamic> json) => ServerEvent(
    id: json['id'] as String,
    name: json['name'] as String,
    videoCount: (json['videoCount'] as num).toInt(),
    latestVideoAt: _time(json['latestVideoAt']),
    coverThumbnailUrl: json['coverThumbnailUrl'] as String?,
  );
}

class Video {
  const Video({
    required this.id,
    required this.eventName,
    required this.size,
    required this.streamUrl,
    required this.downloadUrl,
    required this.shareUrl,
    this.recordedAt,
    this.duration,
    this.thumbnailUrl,
    this.cloudShareUrl,
    this.cloudStatus,
  });

  final String id;
  final String eventName;
  final DateTime? recordedAt;
  final double? duration;
  final int size;
  final String? thumbnailUrl;
  final String streamUrl;
  final String downloadUrl;
  final String shareUrl;
  final String? cloudShareUrl;
  final String? cloudStatus;

  Video copyWith({
    String? cloudShareUrl,
    String? cloudStatus,
  }) => Video(
    id: id,
    eventName: eventName,
    recordedAt: recordedAt,
    duration: duration,
    size: size,
    thumbnailUrl: thumbnailUrl,
    streamUrl: streamUrl,
    downloadUrl: downloadUrl,
    shareUrl: shareUrl,
    cloudShareUrl: cloudShareUrl ?? this.cloudShareUrl,
    cloudStatus: cloudStatus ?? this.cloudStatus,
  );

  factory Video.fromJson(Map<String, dynamic> json) => Video(
    id: json['id'] as String,
    eventName: json['eventName'] as String,
    recordedAt: _time(json['recordedAt']),
    duration: (json['duration'] as num?)?.toDouble(),
    size: (json['size'] as num?)?.toInt() ?? 0,
    thumbnailUrl: json['thumbnailUrl'] as String?,
    streamUrl: json['streamUrl'] as String,
    downloadUrl: json['downloadUrl'] as String,
    shareUrl: json['shareUrl'] as String,
    cloudShareUrl: json['cloudShareUrl'] as String?,
    cloudStatus: json['cloudStatus'] as String?,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'eventName': eventName,
    'recordedAt': recordedAt?.toIso8601String(),
    'duration': duration,
    'size': size,
    'thumbnailUrl': thumbnailUrl,
    'streamUrl': streamUrl,
    'downloadUrl': downloadUrl,
    'shareUrl': shareUrl,
    'cloudShareUrl': cloudShareUrl,
    'cloudStatus': cloudStatus,
  };
}

class VideoPage {
  const VideoPage({required this.videos, this.nextPageToken});

  final List<Video> videos;

  /// Pass to the next request as `offset`. Null when this is the last page.
  final String? nextPageToken;
}

/// One Saver device as the server reports it.
class RecorderStatus {
  const RecorderStatus({
    required this.deviceId,
    required this.name,
    required this.status,
    this.lastSeen,
    this.currentEvent,
    this.windowStart,
    this.pendingUploads = 0,
  });

  final String deviceId;
  final String name;

  /// One of: reporting, not_reporting, waiting, idle.
  final String status;
  final DateTime? lastSeen;
  final String? currentEvent;
  final DateTime? windowStart;
  final int pendingUploads;

  factory RecorderStatus.fromJson(Map<String, dynamic> json) => RecorderStatus(
    deviceId: json['deviceId'] as String,
    name: json['name'] as String? ?? 'Recorder',
    status: json['status'] as String,
    lastSeen: _time(json['lastSeen']),
    currentEvent: json['currentEvent'] as String?,
    windowStart: _time(json['windowStart']),
    pendingUploads: (json['pendingUploads'] as num?)?.toInt() ?? 0,
  );
}

/// The contents of the pairing QR code shown on the booth PC.
class PairingCode {
  const PairingCode({required this.address, required this.token, this.serverId});

  final Uri address;
  final String token;
  final String? serverId;

  static PairingCode parse(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const FormatException('This is not a Fotoshare pairing code.');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('This is not a Fotoshare pairing code.');
    }
    final address = decoded['address'];
    final token = decoded['pairingToken'];
    final uri = address is String ? Uri.tryParse(address) : null;
    if (uri == null || !uri.hasScheme || !uri.hasAuthority || token is! String || token.isEmpty) {
      throw const FormatException('This is not a Fotoshare pairing code.');
    }
    final serverId = decoded['serverId'];
    return PairingCode(address: uri, token: token, serverId: serverId is String ? serverId : null);
  }
}
