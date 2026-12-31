import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_composer_backdrop.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_level_range.dart';

/// Sequence tests for the meter's adaptive dBFS range: real chunk sequences
/// (~100 ms chunks) including the first second, with the drawn bar height.
/// Speech always has syllable dips; a constant tone is not speech.
void main() {
  double drawnHeight(double level) =>
      kMeterBaseHeight +
      (DictationComposerBackdrop.height - kMeterBaseHeight) * level;

  List<double> repeat(List<double> pattern, int count, {List<double> prefix = const []}) {
    final chunks = <double>[...prefix];
    for (var i = 0; chunks.length < count; i++) {
      chunks.add(pattern[i % pattern.length]);
    }
    return chunks;
  }

  test('silence stays at the resting tick for the first second and beyond', () {
    final range = DictationLevelRange();
    for (var i = 0; i < 30; i++) {
      final level = range.update(-160);
      expect(level, 0, reason: 'silent chunk $i');
      expect(drawnHeight(level), closeTo(kMeterBaseHeight, 0.001));
    }
  });

  test('a fan at -35 dBFS from the first chunk stays under 7 px, first second included', () {
    final range = DictationLevelRange();
    for (var i = 0; i < 30; i++) {
      final height = drawnHeight(range.update(-35));
      expect(height, lessThan(7), reason: 'fan chunk $i (${i < 10 ? 'first second' : 'later'})');
      expect(height, greaterThanOrEqualTo(kMeterBaseHeight));
    }
  });

  test('weak desktop speech around -38 with dips to -52 stays >= 8 px at syllables for 10 s', () {
    final range = DictationLevelRange();
    final speech = repeat(const [-52, -38, -39, -52, -40, -38], 100);
    final heights = <double>[];
    for (var i = 0; i < speech.length; i++) {
      final height = drawnHeight(range.update(speech[i]));
      heights.add(height);
      if (speech[i] >= -42) {
        expect(height, greaterThanOrEqualTo(8), reason: 'syllable chunk $i (${speech[i]} dBFS, first second=${i < 10})');
      }
    }
    expect(heights.reduce((a, b) => a > b ? a : b), greaterThan(12));
  });

  test('phone speech -20..-6 moves over a wide range and is rarely full', () {
    final range = DictationLevelRange();
    final speech = repeat(const [-20, -10, -8, -6, -20, -9, -7, -20, -6], 100);
    final heights = <double>[];
    var full = 0;
    for (final db in speech) {
      final height = drawnHeight(range.update(db));
      heights.add(height);
      expect(height, greaterThanOrEqualTo(kMeterBaseHeight));
      expect(height, lessThanOrEqualTo(DictationComposerBackdrop.height));
      if (height >= DictationComposerBackdrop.height - 0.2) full++;
    }
    final min = heights.reduce((a, b) => a < b ? a : b);
    final max = heights.reduce((a, b) => a > b ? a : b);
    expect(max - min, greaterThan(10), reason: 'phone speech moves');
    expect(full, lessThanOrEqualTo(speech.length ~/ 20), reason: 'rarely full');
  });

  test('one knock does not make the following -45 dBFS speech look silent', () {
    final range = DictationLevelRange();
    final chunks = repeat(
      const [-55, -45, -45, -55, -46, -45],
      60,
      prefix: const [-8],
    );
    expect(chunks.first, -8);
    for (var i = 0; i < chunks.length; i++) {
      final db = chunks[i];
      final height = drawnHeight(range.update(db));
      if (i > 0 && db >= -47) {
        expect(height, greaterThanOrEqualTo(8), reason: 'speech chunk $i after one knock');
      }
    }
  });

  test('a 4 s shout is forgotten so a -48 dBFS whisper is visible again', () {
    final range = DictationLevelRange();
    const shoutChunks = 40;
    const whisperChunks = 60;
    final shout = <double>[];
    for (var i = 0; i < shoutChunks; i++) {
      shout.add(const <double>[-6, -7, -10][i % 3]);
    }
    final whisper = repeat(const [-56, -48, -48, -56, -48, -48], whisperChunks);
    var maxShoutHeight = 0.0;
    for (final db in shout) {
      final height = drawnHeight(range.update(db));
      if (height > maxShoutHeight) maxShoutHeight = height;
    }
    expect(maxShoutHeight, greaterThan(20));

    final whisperHeights = <double>[];
    for (var i = 0; i < whisper.length; i++) {
      final db = whisper[i];
      final height = drawnHeight(range.update(db));
      whisperHeights.add(height);
      if (db == -48) {
        expect(height, greaterThan(kMeterBaseHeight + 1), reason: 'whisper chunk $i after shout');
        if (i >= 40) {
          // The shout has left the 4 s top window.
          expect(height, greaterThanOrEqualTo(8), reason: 'whisper chunk $i once shout is forgotten');
        }
      }
    }
    expect(whisperHeights.length, whisperChunks);
  });
}
