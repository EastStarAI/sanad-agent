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
};

String? localReadAloudVoiceName(String voice) {
  for (final row in kLocalReadAloudVoices) {
    if (row.id == voice) return row.name;
  }
  return null;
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
  String? voiceName;
  if (binding != null) {
    for (final offered in binding.models) {
      if (offered.id == model) modelName = offered.name;
    }
    for (final offered in binding.voices) {
      if (offered.id == voice) voiceName = offered.name;
    }
  }
  final reason = instance == null
      ? 'provider_missing'
      : binding == null
      ? 'unsupported_provider'
      : !binding.offers(model: model)
      ? 'unknown_model'
      : !binding.offers(model: model, voice: voice)
      ? 'unknown_voice'
      : readAloudCloudProblem(providerId: providerId, providers: providers!);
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
