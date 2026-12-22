/// Linear, bounded classification of encoded media payloads.
///
/// No regular expression is evaluated over payload text: data-URI prefixes are
/// matched inside a bounded prefix window and base64 bodies are validated with
/// one iterative code-unit scan, so stack depth stays constant for
/// multi-megabyte payloads.
abstract final class EncodedMediaClassifier {
  /// Longest prefix inspected for an embedded `data:` URI and its header.
  static const int maxDataUriPrefix = 512;

  /// Legacy long-base64 minimum length (after trimming whitespace).
  static const int minLongBase64Length = 500;

  /// Byte count of the encoded media body, or null when [value] is text.
  static int? encodedBytes(String value) {
    final dataUri = dataUriEncodedBytes(value);
    if (dataUri != null) return dataUri;
    return longBlobEncodedBytes(value);
  }

  static bool isEncodedMedia(String value) => encodedBytes(value) != null;

  /// Bytes carried by a `data:<mime>;base64,<body>` substring in the bounded
  /// prefix, or null without one.
  static int? dataUriEncodedBytes(String value) {
    final length = value.length;
    if (length < 13) return null;
    final prefixLimit = length < maxDataUriPrefix
        ? length
        : maxDataUriPrefix;
    var searchFrom = 0;
    while (searchFrom + 5 <= prefixLimit) {
      final dataAt = _indexOfCaseInsensitive(
        value,
        'data:',
        searchFrom,
        prefixLimit,
      );
      if (dataAt < 0) return null;
      final headerStart = dataAt + 5;
      final separator = _indexOfCaseInsensitive(
        value,
        ';base64,',
        headerStart,
        prefixLimit,
      );
      if (separator > headerStart) {
        final matched = _scanBase64Body(value, separator + 8);
        if (matched != null) {
          return (matched.nonWhitespace * 3) ~/ 4;
        }
      }
      searchFrom = dataAt + 5;
    }
    return null;
  }

  /// Bytes carried by a long, marker-bearing base64 blob, or null.
  static int? longBlobEncodedBytes(String value) {
    final trimmed = value.trim();
    if (trimmed.length < minLongBase64Length) return null;
    var nonWhitespace = 0;
    var hasMarker = false;
    var endsWithPadding = false;
    for (var i = 0; i < trimmed.length; i++) {
      final unit = trimmed.codeUnitAt(i);
      if (_isWhitespace(unit)) continue;
      if (_isBase64Unit(unit)) {
        nonWhitespace++;
        if (unit == 0x2b || unit == 0x2f) hasMarker = true; // '+' '/'
        if (i == trimmed.length - 1 && unit == 0x3d) {
          endsWithPadding = true; // '='
        }
        continue;
      }
      return null;
    }
    if (nonWhitespace == 0 || (!hasMarker && !endsWithPadding)) return null;
    return (nonWhitespace * 3) ~/ 4;
  }

  static ({int nonWhitespace})? _scanBase64Body(String value, int start) {
    if (start >= value.length) return null;
    final first = value.codeUnitAt(start);
    if (!_isBase64Unit(first) && !_isWhitespace(first)) return null;
    var nonWhitespace = 0;
    var i = start;
    while (i < value.length) {
      final unit = value.codeUnitAt(i);
      if (_isWhitespace(unit)) {
        i++;
        continue;
      }
      if (!_isBase64Unit(unit)) break;
      nonWhitespace++;
      i++;
    }
    return (nonWhitespace: nonWhitespace);
  }

  static int _indexOfCaseInsensitive(
    String value,
    String needle,
    int start,
    int limit,
  ) {
    final lastStart = limit - needle.length;
    for (var i = start; i <= lastStart; i++) {
      var matched = true;
      for (var j = 0; j < needle.length; j++) {
        final a = value.codeUnitAt(i + j);
        final b = needle.codeUnitAt(j);
        final lowerA = (a >= 0x41 && a <= 0x5a) ? a + 0x20 : a;
        final lowerB = (b >= 0x41 && b <= 0x5a) ? b + 0x20 : b;
        if (lowerA != lowerB) {
          matched = false;
          break;
        }
      }
      if (matched) return i;
    }
    return -1;
  }

  static bool _isBase64Unit(int unit) =>
      (unit >= 0x41 && unit <= 0x5a) || // A-Z
      (unit >= 0x61 && unit <= 0x7a) || // a-z
      (unit >= 0x30 && unit <= 0x39) || // 0-9
      unit == 0x2b || // +
      unit == 0x2f || // /
      unit == 0x3d; // =

  static bool _isWhitespace(int unit) =>
      (unit >= 0x09 && unit <= 0x0d) ||
      unit == 0x20 ||
      unit == 0x85 ||
      unit == 0xa0 ||
      unit == 0x1680 ||
      (unit >= 0x2000 && unit <= 0x200a) ||
      unit == 0x2028 ||
      unit == 0x2029 ||
      unit == 0x202f ||
      unit == 0x205f ||
      unit == 0x3000 ||
      unit == 0xfeff;
}
