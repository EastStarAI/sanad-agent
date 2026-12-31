import 'dart:math' as math;

/// Adaptive dBFS range for the dictation meter.
///
/// A fixed -50..-25 dBFS window was calibrated on one weak desktop microphone,
/// so a phone microphone pinned every bar at full height and a quiet room could
/// fill the meter. The bottom follows the room's noise floor and the top adds
/// headroom over the recent speech peak, with fixed limits so neither a weak
/// nor a strong microphone pins the meter and a silent room stays at zero.
class DictationLevelRange {
  DictationLevelRange({
    double? floorDb,
    double? peakDb,
  })  : floorDb = floorDb ?? initialFloorDb,
        peakDb = peakDb ?? initialPeakDb;

  static const double minFloorDb = -60;
  static const double maxFloorDb = -30;
  static const double minPeakDb = -35;
  static const double maxPeakDb = -3;
  static const double minimumSpanDb = 18;

  /// Reference before any speech: a silent room down to -60 dBFS and a weak
  /// voice peaking at -25 dBFS.
  static const double initialFloorDb = -60;
  static const double initialPeakDb = -25;

  /// Per-chunk follower rates (~10 chunks per second on the audio path).
  static const double floorRiseFactor = 0.1;
  static const double peakDecayDb = 0.5;

  /// Slow recent minimum of the room noise, clamped to [-60, -30] dBFS.
  double floorDb;

  /// Recent speech peak with slow decay, clamped to [-35, -3] dBFS.
  double peakDb;

  void reset() {
    floorDb = initialFloorDb;
    peakDb = initialPeakDb;
  }

  /// Current top of the range in dBFS (never above the 0 dBFS ceiling and
  /// always at least [minimumSpanDb] above the floor).
  double get topDb {
    final headroom = math.max(
      8.0,
      0.6 * (peakDb - floorDb),
    );
    final top = math.min(peakDb + headroom, 0.0);
    return math.max(top, floorDb + minimumSpanDb);
  }

  /// Maps [db] to 0..1 against the current range without adapting it.
  double levelFor(double db) {
    final top = topDb;
    final span = top - floorDb;
    if (span <= 0) return 0;
    return ((db - floorDb) / span).clamp(0.0, 1.0);
  }

  /// Learns from one measured chunk and returns its mapped level.
  double update(double db) {
    if (db.isNaN || db.isInfinite) return 0;
    if (db < floorDb) {
      // Instant fall toward a quieter room: a pause must not leave the meter
      // mapped against an old loud floor.
      floorDb = db;
    } else {
      floorDb += (db - floorDb) * floorRiseFactor;
    }
    if (db > peakDb) {
      peakDb = db;
    } else {
      peakDb -= peakDecayDb;
    }
    floorDb = floorDb.clamp(minFloorDb, maxFloorDb);
    peakDb = peakDb.clamp(minPeakDb, maxPeakDb);
    return levelFor(db);
  }
}
