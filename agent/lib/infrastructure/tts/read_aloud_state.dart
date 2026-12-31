/// The wire state of the stored read-aloud choice and the local voice rows.
/// Shared by the voice list commands and the Models and Providers page task
/// row, so both surfaces report one truth.
library;

import '../../core/provider_runtime/provider_abilities.dart';
import '../stt/cloud_provider_directory.dart';
import 'cloud_tts_bindings.dart';
import 'read_aloud_source.dart';

/// Provider id of the built-in local voice in the voice commands.
const String kLocalReadAloudProviderId = 'local';

/// Model id and display name of the one local model row.
const String kLocalReadAloudModelId = 'eghelper';
const String kLocalReadAloudModelName = 'Egyptian Arabic';

/// The two voices the Egyptian helper speaks; the helper states both genders.
const List<CloudTtsVoice> kLocalReadAloudVoices = [
  (id: 'male', name: 'Egyptian Male', languages: ['ar-EG'], gender: 'male'),
  (
    id: 'female',
    name: 'Egyptian Female',
    languages: ['ar-EG'],
    gender: 'female',
  ),
];

/// One voice on the wire: gender only when the source states it.
Map<String, dynamic> readAloudVoiceWire(CloudTtsVoice voice) => {
  'id': voice.id,
  'name': voice.name,
  if (voice.languages.isNotEmpty) 'language': voice.languages.first,
  if (voice.gender != null) 'gender': voice.gender,
};

/// Display name of one local voice id, or null for an unknown id.
String? localReadAloudVoiceName(String voice) {
  for (final row in kLocalReadAloudVoices) {
    if (row.id == voice) return row.name;
  }
  return null;
}

/// The stored choice as the one state every read-aloud surface reports.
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
    final voiceName = voice == null ? null : localReadAloudVoiceName(voice);
    return {
      'source': 'local',
      'provider_id': kLocalReadAloudProviderId,
      'provider_kind': 'sanad',
      'place': ProviderPlace.insideSanad.wireName,
      'model': kLocalReadAloudModelId,
      'model_name': kLocalReadAloudModelName,
      'voice': ?voice,
      'voice_name': ?voiceName,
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
  final String? reason;
  if (instance == null) {
    reason = 'provider_missing';
  } else if (binding == null) {
    reason = 'unsupported_provider';
  } else if (!binding.offers(model: model)) {
    reason = 'unknown_model';
  } else if (!binding.offers(model: model, voice: voice)) {
    reason = 'unknown_voice';
  } else if (providers?.apiKey(providerId) == null) {
    reason = 'missing_key';
  } else {
    reason = null;
  }
  return {
    'source': 'cloud',
    'provider_id': providerId,
    if (instance != null) 'provider_name': instance.displayName,
    if (instance != null) 'template_id': instance.templateId,
    'place': 'cloud',
    'model': model,
    'model_name': ?modelName,
    'voice': voice,
    'voice_name': ?voiceName,
    'ready': reason == null,
    'reason': ?reason,
  };
}
