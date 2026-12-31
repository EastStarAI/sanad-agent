import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_composer_backdrop.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_level_range.dart';

/// The meter's adaptive dBFS range: a weak desktop microphone and a strong
/// phone microphone must both read speech smoothly, and a loud voice must not
/// pin every bar at full height.
void main() {
  const inputs = <double>[
    -60, -57, -54, -51, -48, -45, -42, -39, -36, -33,
    -30, -27, -24, -21, -18, -15, -12, -9, -6, -3,
  ];

  // Learned steady refs from the study: weak mic floor -55 / peak -20,
  // strong mic floor -40 / peak -3.
  const weakLevels = <double>[
    0.000, 0.000, 0.018, 0.073, 0.127, 0.182, 0.236, 0.291, 0.345, 0.400,
    0.455, 0.509, 0.564, 0.618, 0.673, 0.727, 0.782, 0.836, 0.891, 0.945,
  ];
  const weakHeights = <double>[
    3.0, 3.0, 3.5, 5.0, 6.4, 7.9, 9.4, 10.9, 12.3, 13.8,
    15.3, 16.7, 18.2, 19.7, 21.2, 22.6, 24.1, 25.6, 27.1, 28.5,
  ];
  const strongLevels = <double>[
    0.000, 0.000, 0.000, 0.000, 0.000, 0.000, 0.000, 0.025, 0.100, 0.175,
    0.250, 0.325, 0.400, 0.475, 0.550, 0.625, 0.700, 0.775, 0.850, 0.925,
  ];
  const strongHeights = <double>[
    3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 3.7, 5.7, 7.7,
    9.8, 11.8, 13.8, 15.8, 17.9, 19.9, 21.9, 23.9, 25.9, 28.0,
  ];

  double drawnHeight(double level) =>
      kMeterBaseHeight + (DictationComposerBackdrop.height - kMeterBaseHeight) * level;

  test('every input -60..-3 dBFS draws the table height for both microphones', () {
    final weak = DictationLevelRange(floorDb: -55, peakDb: -20);
    final strong = DictationLevelRange(floorDb: -40, peakDb: -3);
    expect(inputs.length, weakLevels.length);
    for (var i = 0; i < inputs.length; i++) {
      final weakLevel = weak.levelFor(inputs[i]);
      final strongLevel = strong.levelFor(inputs[i]);
      expect(weakLevel, closeTo(weakLevels[i], 0.002), reason: 'weak ${inputs[i]} dBFS');
      expect(strongLevel, closeTo(strongLevels[i], 0.002), reason: 'strong ${inputs[i]} dBFS');
      expect(drawnHeight(weakLevel), closeTo(weakHeights[i], 0.11), reason: 'weak height ${inputs[i]}');
      expect(drawnHeight(strongLevel), closeTo(strongHeights[i], 0.11), reason: 'strong height ${inputs[i]}');
      // Full height is the 30 px strip: loud speech stays below it.
      expect(drawnHeight(weakLevel), lessThan(DictationComposerBackdrop.height));
      expect(drawnHeight(strongLevel), lessThan(DictationComposerBackdrop.height));
    }
  });

  test('a silent room is not amplified and speech learns the range', () {
    for (final roomLevel in <double>[-55, -40]) {
      final range = DictationLevelRange();
      // The first chunk is the room at press time; the slow noise-floor
      // follower settles onto it, and then silence stays at zero instead of
      // staying amplified by a low initial floor.
      for (var i = 0; i < 40; i++) {
        range.update(roomLevel);
      }
      for (var i = 0; i < 80; i++) {
        final level = range.update(roomLevel);
        expect(level, lessThan(0.05), reason: 'room $roomLevel dBFS stays quiet');
      }
      expect(range.update(roomLevel), closeTo(0.0, 0.001), reason: 'steady room $roomLevel dBFS maps to zero');
    }

    // Weak microphone learns floor -55 and speech peak -20: the loud syllable
    // reads smoothly above half height, never pinned at full.
    final weak = DictationLevelRange();
    for (var i = 0; i < 120; i++) {
      weak.update(-55);
    }
    final weakSpeech = weak.update(-20);
    expect(weakSpeech, greaterThan(0.5));
    expect(weakSpeech, lessThan(1.0));

    // Strong phone microphone learns floor -40 and a peak at -3: the loudest
    // speech stays below full height.
    final strong = DictationLevelRange();
    for (var i = 0; i < 120; i++) {
      strong.update(-40);
    }
    final strongSpeech = strong.update(-3);
    expect(strongSpeech, greaterThan(0.8));
    expect(strongSpeech, lessThan(0.97));
  });

  test('ten seconds of constant loud input stays below full height', () {
    final range = DictationLevelRange(floorDb: -40, peakDb: -3);
    for (var i = 0; i < 100; i++) {
      final level = range.update(-3);
      expect(level, lessThan(1.0));
    }
  });
}
