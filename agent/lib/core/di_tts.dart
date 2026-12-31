import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/infrastructure/tts/egyptian_tts_worker.dart';
import 'package:sanad_agent/infrastructure/tts/tts_egyptian_config.dart';

/// Registers the read-aloud services: one lazy Egyptian worker per daemon.
///
/// The worker starts its helper on the first sentence, keeps it warm for the
/// configured idle time, and closes with the daemon; the helper folder comes
/// from `tts.egyptian_helper_dir` in the runtime policy owned by `Config`, so
/// an unconfigured or invalid `tts` block is handled by that single owner.
void registerReadAloudServices(GetIt getIt) {
  getIt.registerLazySingleton<EgyptianTtsWorker>(
    () => EgyptianTtsWorker(
      config: TtsEgyptianConfig(
        helperDir: getIt<Config>().modelAwarePolicy.ttsEgyptianHelperDir,
      ),
    ),
  );
}
