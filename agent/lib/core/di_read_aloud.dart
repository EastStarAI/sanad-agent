import 'package:get_it/get_it.dart';

import '../infrastructure/tts/egyptian_tts_worker.dart';
import '../infrastructure/tts/tts_egyptian_config.dart';
import '../infrastructure/tts/tts_voice_catalog.dart';
import '../interfaces/platforms/sanad_gateway/handlers/read_aloud_command_handler.dart';
import '../interfaces/runtime/read_aloud_session_owner.dart';
import 'config.dart';
import 'constants.dart';

/// Registers read-aloud: the voice worker and the one session owner that both
/// gateway transports share.
void registerReadAloudServices(GetIt getIt) {
  // One Egyptian read-aloud worker per daemon. It starts its helper on the
  // first sentence, keeps it warm for the configured idle time, and closes
  // with the daemon. A typed `tts.egyptian_helper_dir` wins; without it the
  // worker reads the folder the voice package installs into, so an installed
  // package is found without editing `config.yaml`.
  getIt.registerLazySingleton<EgyptianTtsWorker>(
    () => EgyptianTtsWorker(
      config: TtsEgyptianConfig(
        helperDir: _egyptianHelperDir(getIt<Config>()),
      ),
    ),
  );
  getIt.registerLazySingleton<ReadAloudCommandHandler>(
    () => ReadAloudCommandHandler(
      sessions: ReadAloudSessionOwner(engine: () => getIt<EgyptianTtsWorker>()),
    ),
  );
}

/// The typed `tts.egyptian_helper_dir`, else the folder the voice package for
/// this device installs into; null on a target the Agent ships no package for.
String? _egyptianHelperDir(Config config) {
  final typed = config.modelAwarePolicy.ttsEgyptianHelperDir;
  if (typed != null) return typed;
  final package = currentTtsVoicePackage();
  return package == null ? null : ttsVoiceHelperDir(getSanadHome(), package);
}
