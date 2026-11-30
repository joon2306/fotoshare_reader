import 'dart:convert';

/// Turns the lines of a Server-Sent Events stream into the JSON objects in its
/// `data:` fields. Comment lines (keep-alives) and malformed messages are skipped.
Stream<Map<String, dynamic>> decodeSseMessages(Stream<String> lines) async* {
  final data = <String>[];
  await for (final line in lines) {
    if (line.isEmpty) {
      if (data.isEmpty) continue;
      final payload = data.join('\n');
      data.clear();
      final Object? decoded;
      try {
        decoded = jsonDecode(payload);
      } on FormatException {
        continue;
      }
      if (decoded is Map<String, dynamic>) yield decoded;
    } else if (line.startsWith('data:')) {
      var value = line.substring(5);
      if (value.startsWith(' ')) value = value.substring(1);
      data.add(value);
    }
  }
}

/// Convenience for a raw byte stream from an HTTP response.
Stream<Map<String, dynamic>> decodeSseBytes(Stream<List<int>> bytes) =>
    decodeSseMessages(bytes.transform(utf8.decoder).transform(const LineSplitter()));
