// Text helpers shared by the screens. Everything shown to staff uses local time.

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _two(int value) => value.toString().padLeft(2, '0');

/// `19:15`
String clockTime(DateTime time) {
  final local = time.toLocal();
  return '${_two(local.hour)}:${_two(local.minute)}';
}

/// `5 Dec 2026, 19:15`
String dayAndTime(DateTime time) {
  final local = time.toLocal();
  return '${local.day} ${_months[local.month - 1]} ${local.year}, ${clockTime(local)}';
}

/// `2026-12-05 19-15`, used in file names.
String fileStamp(DateTime time) {
  final local = time.toLocal();
  return '${local.year}-${_two(local.month)}-${_two(local.day)} ${_two(local.hour)}-${_two(local.minute)}';
}

/// `1:05` or `1:02:03`. Empty when the length is unknown.
String durationText(double? seconds) {
  if (seconds == null || !seconds.isFinite || seconds < 0) return '';
  final total = seconds.round();
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final secs = total % 60;
  return hours > 0 ? '$hours:${_two(minutes)}:${_two(secs)}' : '$minutes:${_two(secs)}';
}

/// Removes characters that are not allowed in file names on iOS or Windows.
String fileSafeName(String name) {
  final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  return cleaned.isEmpty ? 'Video' : cleaned;
}

/// The payload of a Wi-Fi join QR code, which iPhone and Android cameras read.
String wifiQrPayload(String ssid, String password) {
  String escape(String value) => value.replaceAllMapped(RegExp(r'[\\;,:"]'), (m) => '\\${m[0]}');
  final auth = password.isEmpty ? 'nopass' : 'WPA';
  final pass = password.isEmpty ? '' : 'P:${escape(password)};';
  return 'WIFI:T:$auth;S:${escape(ssid)};$pass;';
}
