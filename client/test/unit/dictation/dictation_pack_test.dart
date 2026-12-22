import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/dictation/presentation/dictation_model_text.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The committed dictation fixtures are driver acceptance inputs, not code.
///
/// Every leg used to synthesise its own PCM, so no two runs used the same audio
/// and none could be compared. These two files are the shared inputs; this test
/// keeps them honest about the shape the seam accepts: raw PCM16LE, 16 kHz mono,
/// even length, and small enough to commit.
void _checkAudioFixtures() {
  const fixtureDir = 'test/fixtures/dictation';
  const maxBytes = 200 * 1024;

  final fixtures = <String, int>{
    // English phrase for a streaming leg (text while speaking).
    'en_streaming_quick_brown_fox.pcm': 1500,
    // Arabic phrase for a batch leg (text on stop).
    'ar_batch_dictation_check.pcm': 3000,
  };

  for (final entry in fixtures.entries) {
    test('${entry.key} is a bounded 16 kHz mono PCM16LE clip', () {
      final file = File('$fixtureDir/${entry.key}');
      expect(
        file.existsSync(),
        isTrue,
        reason: 'the seam documents this fixture; it must be committed',
      );

      final bytes = file.readAsBytesSync();
      expect(
        bytes.length,
        lessThan(maxBytes),
        reason: 'fixtures stay small enough to live in the repository',
      );
      expect(bytes.length.isEven, isTrue, reason: 'PCM16LE is two bytes a frame');
      // 16 kHz mono PCM16LE is 32 000 bytes per second.
      final seconds = bytes.length / 32000;
      expect(seconds, greaterThan(entry.value / 1000));
      expect(seconds, lessThan(6.25), reason: 'a leg is a short utterance');

      // Not digital silence: a fixture of zeros proves nothing about decoding.
      final samples = Int16List.sublistView(bytes);
      final peak = samples.fold<int>(0, (max, s) => s.abs() > max ? s.abs() : max);
      expect(peak, greaterThan(1000));
    });
  }
}

/// A channel refusal is the one reason the model sheet may state on its own.
///
/// These codes are raised by the transport boundary before a command reaches the
/// daemon, so the catalog is unknown rather than empty. Every one of them must
/// own a distinct localized sentence in both locales, and every other code must
/// map to nothing here — its surface is the notice, the readiness banner, or the
/// sheet's install sentence.
void _checkChannelReasons() {
  const channelCodes = <String>[
    'dictation_unavailable',
    'relay_unavailable',
    'relay_forbidden',
    'relay_invalid_request',
    'update_required',
  ];

  const otherCodes = <String>[
    'model_not_installed',
    'native_runtime_missing',
    'native_runtime_preparing',
    'sherpa_runtime_missing',
    'dictation_disabled',
    'unsupported_platform',
    'dictation_busy',
    'no_speech',
    'session_limit',
    'microphone_denied',
    'connect_failed',
    'start_failed',
    '',
  ];

  for (final locale in const [Locale('en'), Locale('ar')]) {
    test('every channel refusal owns a sentence in ${locale.languageCode}', () async {
      final l10n = await AppLocalizations.delegate.load(locale);
      final sentences = <String>{};
      for (final code in channelCodes) {
        final label = dictationChannelRefusalLabel(l10n, code);
        expect(label, isNotNull, reason: code);
        expect(label, isNotEmpty, reason: code);
        sentences.add(label!);
      }
      // Distinct copy: "malformed" is not "cannot relay", and neither is "update".
      expect(sentences, hasLength(channelCodes.length));
    });

    test('a non-channel code never borrows the channel reason', () async {
      final l10n = await AppLocalizations.delegate.load(locale);
      for (final code in otherCodes) {
        expect(dictationChannelRefusalLabel(l10n, code), isNull, reason: code);
      }
      expect(dictationChannelRefusalLabel(l10n, null), isNull);
    });
  }
}

void main() {
  _checkAudioFixtures();
  _checkChannelReasons();
}
