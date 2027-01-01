import 'package:sanad_client/features/read_aloud/domain/read_aloud_catalogue.dart';

/// One provider, model or voice row of the read-aloud voice window,
/// computed once per build.
sealed class ReadAloudRowSpec {
  const ReadAloudRowSpec();
}

class ReadAloudModelRowSpec extends ReadAloudRowSpec {
  const ReadAloudModelRowSpec({
    required this.providerId,
    required this.model,
    required this.isLocal,
    required this.voices,
    this.voiceCount,
    this.packageSize,
    this.accountVoices = false,
    this.expanded = false,
    this.showArrow = true,
    this.singleVoice,
  });

  final String providerId;
  final ReadAloudModel model;
  final bool isLocal;
  final List<ReadAloudVoice>? voices;
  final int? voiceCount;
  final String? packageSize;
  final bool accountVoices;
  final bool expanded;
  final bool showArrow;

  /// Non-null when the model offers exactly one voice: its play button sits
  /// in this row and there is no arrow.
  final ReadAloudVoice? singleVoice;
}

class ReadAloudVoiceRowSpec extends ReadAloudRowSpec {
  const ReadAloudVoiceRowSpec({
    required this.providerId,
    required this.isLocal,
    required this.model,
    required this.voice,
  });

  final String providerId;
  final bool isLocal;
  final ReadAloudModel model;
  final ReadAloudVoice voice;
}

class ReadAloudStatusRowSpec extends ReadAloudRowSpec {
  const ReadAloudStatusRowSpec({required this.providerId, required this.model, this.errorCode});

  final String providerId;
  final ReadAloudModel model;

  /// Null while the voices are still being read.
  final String? errorCode;
}
