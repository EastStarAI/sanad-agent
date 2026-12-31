/// Wire protocol of the Egyptian voice helper: bounded byte lines and frame
/// validation. The helper writes `stdin`/`stdout` JSON lines described in
/// `docs/technical/read_aloud.md`; this owner decodes them without trusting
/// field types or line size, so a malformed helper can only produce a
/// [TtsProtocolException] and never an arbitrary runtime error.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'tts_egyptian_config.dart';
import 'tts_engine.dart';

/// A line or frame that breaks the protocol contract.
class TtsProtocolException implements Exception {
  const TtsProtocolException(this.message);

  final String message;

  @override
  String toString() => 'TtsProtocolException: $message';
}

/// A decoded helper frame.
sealed class TtsFrame {
  const TtsFrame();
}

class TtsReadyFrame extends TtsFrame {
  const TtsReadyFrame();
}

class TtsSoundFrame extends TtsFrame {
  const TtsSoundFrame(this.id, this.bytes);

  final String id;
  final Uint8List bytes;
}

class TtsDoneFrame extends TtsFrame {
  const TtsDoneFrame(this.id, {required this.cancelled});

  final String id;
  final bool cancelled;
}

class TtsCancelledFrame extends TtsFrame {
  const TtsCancelledFrame(this.id);

  final String id;
}

class TtsErrorFrame extends TtsFrame {
  const TtsErrorFrame({
    required this.id,
    required this.code,
    required this.message,
  });

  final String? id;
  final String code;
  final String message;
}

/// Splits raw stdout chunks on newlines while capping every line's bytes
/// before any UTF-8 or JSON decoding happens.
class TtsLineBuffer {
  final List<int> _partial = <int>[];

  /// Complete lines contained in [chunk]; throws [TtsProtocolException] when a
  /// line, terminated or not, exceeds [egyptianTtsMaxLineBytes].
  List<List<int>> feed(List<int> chunk) {
    final lines = <List<int>>[];
    var start = 0;
    for (var i = 0; i < chunk.length; i++) {
      if (chunk[i] != 10) continue;
      final line = _partial.isEmpty
          ? chunk.sublist(start, i)
          : <int>[..._partial, ...chunk.sublist(start, i)];
      _partial.clear();
      if (line.length > egyptianTtsMaxLineBytes) {
        throw const TtsProtocolException(
          'a stdout line exceeded the byte limit',
        );
      }
      lines.add(line);
      start = i + 1;
    }
    if (start < chunk.length) {
      final pending = chunk.length - start;
      if (_partial.length + pending > egyptianTtsMaxLineBytes) {
        throw const TtsProtocolException(
          'a stdout line exceeded the byte limit',
        );
      }
      _partial.addAll(chunk.sublist(start));
    }
    return lines;
  }

  void clear() => _partial.clear();
}

/// Decodes one line. Returns null for a blank line, ignored garbage, or an
/// unknown frame type; throws [TtsProtocolException] for anything that is not
/// a valid frame of the protocol.
TtsFrame? decodeTtsFrame(List<int> bytes) {
  var end = bytes.length;
  while (end > 0 && (bytes[end - 1] == 13 || bytes[end - 1] == 32)) {
    end--;
  }
  if (end == 0) return null;
  final String text;
  try {
    text = utf8.decode(bytes.sublist(0, end));
  } on FormatException {
    throw const TtsProtocolException('a stdout line was not UTF-8');
  }
  if (text.trim().isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    return null; // Short garbage never breaks a sentence.
  }
  if (decoded is! Map) {
    throw const TtsProtocolException('a stdout line was not a JSON object');
  }
  final type = decoded['type'];
  if (type is! String) {
    throw const TtsProtocolException('a frame had no string type');
  }
  return switch (type) {
    'ready' => _ready(decoded),
    'sound' => _sound(decoded),
    'done' => _done(decoded),
    'cancelled' => TtsCancelledFrame(_requiredId(decoded, 'a cancelled frame')),
    'error' => _error(decoded),
    _ => null,
  };
}

TtsFrame _ready(Map frame) {
  final protocol = frame['protocol'];
  final sampleRate = frame['sample_rate'];
  final voices = frame['voices'];
  final valid =
      protocol is int &&
      protocol == 1 &&
      sampleRate is int &&
      sampleRate == kTtsSampleRate &&
      voices is Map &&
      voices['male'] is int &&
      voices['male'] == 0 &&
      voices['female'] is int &&
      voices['female'] == 1;
  if (!valid) {
    throw const TtsProtocolException(
      'the helper announced an unsupported protocol',
    );
  }
  return const TtsReadyFrame();
}

TtsFrame _sound(Map frame) {
  final id = _id(frame['id']);
  final pcm = frame['pcm'];
  final seq = frame['seq'];
  if (id == null || pcm is! String || (seq != null && seq is! int)) {
    throw const TtsProtocolException('a sound frame had wrong field types');
  }
  final List<int> bytes;
  try {
    bytes = base64Decode(pcm);
  } on FormatException {
    throw const TtsProtocolException('a sound frame was not base64');
  }
  if (bytes.isEmpty ||
      bytes.length.isOdd ||
      bytes.length > egyptianTtsMaxChunkBytes) {
    throw const TtsProtocolException('a sound frame had an invalid chunk size');
  }
  return TtsSoundFrame(id, Uint8List.fromList(bytes));
}

TtsFrame _done(Map frame) {
  final id = _requiredId(frame, 'a done frame');
  final cancelled = frame['cancelled'];
  if (cancelled != null && cancelled is! bool) {
    throw const TtsProtocolException('a done frame had wrong field types');
  }
  return TtsDoneFrame(id, cancelled: cancelled == true);
}

TtsFrame _error(Map frame) {
  final idValue = frame['id'];
  final code = frame['code'];
  final message = frame['message'];
  final id = idValue == null ? null : _id(idValue);
  if (code is! String ||
      (message != null && message is! String) ||
      (idValue != null && id == null)) {
    throw const TtsProtocolException('an error frame had wrong field types');
  }
  return TtsErrorFrame(
    id: id,
    code: code,
    message: message is String ? message : code,
  );
}

String _requiredId(Map frame, String what) {
  final id = _id(frame['id']);
  if (id == null) {
    throw TtsProtocolException('$what had an invalid id');
  }
  return id;
}

String? _id(Object? value) {
  if (value is String) return value;
  if (value is int) return value.toString();
  return null;
}
