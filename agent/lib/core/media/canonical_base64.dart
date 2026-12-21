/// Strict canonical base64 validation with iterative code-unit scans.
///
/// Strict wire validation is intentionally separate from estimator heuristics
/// and diagnostic redaction: it accepts only the standard alphabet, a length
/// divisible by four, terminal padding, and zero pad bits.
abstract final class CanonicalBase64 {
  static bool isCanonical(String value) =>
      isCanonicalRange(value, 0, value.length);

  static bool isCanonicalRange(String value, int start, int end) {
    final length = end - start;
    if (length <= 0 || length % 4 != 0) return false;
    var padding = 0;
    for (var i = end - 1; i >= start; i--) {
      if (value.codeUnitAt(i) == 0x3d) {
        padding++;
        if (padding > 2) return false;
      } else {
        break;
      }
    }
    final dataEnd = end - padding;
    if (dataEnd <= start) return false;
    for (var i = start; i < dataEnd; i++) {
      if (!isBase64Alphabet(value.codeUnitAt(i))) return false;
    }
    if (padding == 1) {
      final third = _sextet(value.codeUnitAt(end - 2));
      if ((third & 0x03) != 0) return false;
    } else if (padding == 2) {
      final second = _sextet(value.codeUnitAt(end - 3));
      if ((second & 0x0f) != 0) return false;
    }
    return true;
  }

  static bool isBase64Alphabet(int unit) =>
      (unit >= 0x41 && unit <= 0x5a) ||
      (unit >= 0x61 && unit <= 0x7a) ||
      (unit >= 0x30 && unit <= 0x39) ||
      unit == 0x2b ||
      unit == 0x2f;

  static int _sextet(int unit) {
    if (unit >= 0x41 && unit <= 0x5a) return unit - 0x41;
    if (unit >= 0x61 && unit <= 0x7a) return unit - 0x61 + 26;
    if (unit >= 0x30 && unit <= 0x39) return unit - 0x30 + 52;
    if (unit == 0x2b) return 62;
    if (unit == 0x2f) return 63;
    return -1;
  }
}
