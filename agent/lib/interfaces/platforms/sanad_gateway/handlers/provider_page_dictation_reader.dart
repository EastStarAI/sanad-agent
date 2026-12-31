import 'package:get_it/get_it.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';

/// Reads the current dictation snapshot for the Models and Providers page.
///
/// The page still answers when dictation is not registered in this runtime;
/// it then sees no selected or installed dictation model.
Map<String, dynamic>? readDictationSettingsSnapshot() {
  final getIt = GetIt.instance;
  if (!getIt.isRegistered<DictationService>()) return null;
  return getIt<DictationService>().settingsSnapshot();
}
