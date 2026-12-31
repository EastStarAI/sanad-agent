import 'dart:math' as math;

/// Adaptive dBFS range for the dictation meter.
///
/// The range separates the background from speech: the floor follows the
/// quietest chunk of the last 2 seconds (speech has dips, a steady fan does
/// not) and the top is the 90th percentile of the last 4 seconds of chunks
/// well above the floor, so one knock does not move it and a shout is forgotten
/// after 4 seconds. Chunks arrive about every 100 ms.
class DictationLevelRange {
  DictationLevelRange();

  static const double chunkSeconds = 0.1;
  static const int quietWindowChunks = 20; // 2 s
  static const int topWindowChunks = 40; // 4 s
  static const int initialChunks = 3;

  static const double minFloorDb = -60;
  static const double initialFloorMaxDb = -40;
  static const double floorCeilingDb = -30;
  static const double floorRiseDbPerSecond = 2;
  static const double speechGateOverFloorDb = 6;
  static const double minimumTopSpanDb = 22;
  static const double topCeilingDb = 0;
  static const double silenceMarginDb = 4;
  static const double peakHeadroomDb = 3;

  /// Attack/release smoothing of the published level.
  static const double releaseRetain = 0.55;
  static const double releaseFeed = 0.45;

  final List<double> _chunks = <double>[];
  double? _floorDb;
  double _smoothed = 0;

  double get floorDb => _floorDb ?? minFloorDb;

  /// Current top of the range in dBFS.
  double get topDb {
    final floor = floorDb;
    final thresholds = floor + speechGateOverFloorDb;
    final qualifying = <double>[
      for (final chunk in _chunks)
        if (chunk > thresholds) chunk,
    ]..sort();
    var top = floor + minimumTopSpanDb;
    if (qualifying.isNotEmpty) {
      final index = ((qualifying.length - 1) * 0.9).floor();
      top = math.max(top, qualifying[index]);
    }
    return math.min(top, topCeilingDb);
  }

  void reset() {
    _chunks.clear();
    _floorDb = null;
    _smoothed = 0;
  }

  /// Learns from one measured chunk and returns the smoothed level 0..1.
  double update(double db) {
    if (db.isNaN || db.isInfinite) return _smoothed;
    _chunks.add(db);
    final overlaps = _chunks.length - topWindowChunks;
    if (overlaps > 0) _chunks.removeRange(0, overlaps);

    final floor = _floorDb;
    if (floor == null || _chunks.length <= initialChunks) {
      // Starts as the lowest of the first 3 chunks, limited to -60..-40 dBFS.
      final lowest = _chunks.reduce(math.min);
      _floorDb = lowest.clamp(minFloorDb, initialFloorMaxDb);
    } else {
      final quiet = _chunks
          .sublist(math.max(0, _chunks.length - quietWindowChunks))
          .reduce(math.min);
      if (quiet < floor) {
        // Falls to the quiet level at once.
        _floorDb = math.max(quiet, minFloorDb);
      } else {
        // Rises towards quiet by at most 2 dB per second, never above -30.
        final risen = math.min(quiet, floor + floorRiseDbPerSecond * chunkSeconds);
        _floorDb = math.min(risen, floorCeilingDb);
      }
    }

    final currentFloor = _floorDb!;
    final top = topDb;
    final denominator = top + peakHeadroomDb - currentFloor - silenceMarginDb;
    final instant = denominator <= 0
        ? 0.0
        : ((db - currentFloor - silenceMarginDb) / denominator).clamp(0.0, 1.0);
    final level = instant >= _smoothed
        ? instant
        : _smoothed * releaseRetain + instant * releaseFeed;
    _smoothed = level;
    return level;
  }
}
