/// Wire state of the stored choice, shared by the voice commands and page row.
library;

import '../stt/cloud_provider_directory.dart';
import 'cloud_tts_bindings.dart';
import 'read_aloud_source.dart';

const String kLocalReadAloudProviderId = 'local';
const String kLocalReadAloudModelId = 'eghelper';
const String kLocalReadAloudModelName = 'Egyptian Arabic';

/// The two voices the Egyptian helper speaks; the helper states both genders.
const List<CloudTtsVoice> kLocalReadAloudVoices = [
  (id: 'male', name: 'Egyptian Male', languages: [], gender: 'male'),
  (id: 'female', name: 'Egyptian Female', languages: [], gender: 'female'),
];

Map<String, dynamic> readAloudVoiceWire(CloudTtsVoice voice) => {
  'id': voice.id,
  'name': voice.name,
  if (voice.gender != null) 'gender': voice.gender,
  // The provider-stated language tokens (tags such as `ar-SA`/`en-us` and
  // names such as `Egyptian`); omitted when the source states none, so the
  // Client can ask a sample in a language this voice actually lists.
  if (voice.languages.isNotEmpty) 'languages': voice.languages,
};

String? localReadAloudVoiceName(String voice) {
  final rows = kLocalReadAloudVoices.where((row) => row.id == voice);
  return rows.isEmpty ? null : rows.first.name;
}

Map<String, dynamic> readAloudStatePayload({
  required ReadAloudSourceState state,
  required bool localInstalled,
  CloudProviderDirectory? providers,
}) {
  if (state.invalid) {
    return const {'ready': false, 'reason': 'invalid_choice'};
  }
  final choice = state.choice;
  if (choice == null || !choice.isCloud) {
    final voice = choice?.voice;
    return {
      'provider_id': kLocalReadAloudProviderId,
      'model': kLocalReadAloudModelId,
      'model_name': kLocalReadAloudModelName,
      'voice': ?voice,
      'voice_name': ?(voice == null ? null : localReadAloudVoiceName(voice)),
      'ready': localInstalled,
      if (!localInstalled) 'reason': 'not_installed',
    };
  }
  final providerId = choice.providerId!;
  final model = choice.model!;
  final voice = choice.voice!;
  final instance = providers?.find(providerId);
  final binding = instance == null
      ? null
      : boundCloudTtsBinding(instance.templateId);
  String? modelName;
  if (binding != null) {
    for (final offered in binding.models) {
      if (offered.id == model) modelName = offered.name;
    }
  }
  final voiceName = binding == null || binding.listsAccountVoices
      ? null
      : voice;
  final reason = switch ((instance, binding)) {
    (null, _) => 'provider_missing',
    (_, null) => 'unsupported_provider',
    (_, final CloudTtsBinding b) when !b.offers(model: model) =>
      'unknown_model',
    (_, final CloudTtsBinding b) when !b.offers(model: model, voice: voice) =>
      'unknown_voice',
    _ => readAloudCloudProblem(providerId: providerId, providers: providers!),
  };
  return {
    'provider_id': providerId,
    if (instance != null) 'provider_name': instance.displayName,
    'model': model,
    'model_name': ?modelName,
    'voice': voice,
    'voice_name': ?voiceName,
    'ready': reason == null,
    'reason': ?reason,
  };
}
