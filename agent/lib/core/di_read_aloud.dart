import 'package:get_it/get_it.dart';

import '../infrastructure/tts/egyptian_tts_worker.dart';
import '../infrastructure/tts/tts_egyptian_config.dart';
import '../interfaces/platforms/sanad_gateway/handlers/read_aloud_command_handler.dart';
import '../interfaces/runtime/read_aloud_session_owner.dart';
import 'constants.dart';

/// Registers read-aloud: the voice worker and the one session owner that both
/// gateway transports share.
void registerReadAloudServices(GetIt getIt) {
  // One Egyptian read-aloud worker per daemon. It starts its helper on the
  // first sentence, keeps it warm for the configured idle time, and closes
  // with the daemon; the helper folder comes from `tts.egyptian_helper_dir`.
  getIt.registerLazySingleton<EgyptianTtsWorker>(
    () => EgyptianTtsWorker(
      config: TtsEgyptianConfig.load(sanadHome: getSanadHome()),
    ),
  );
  getIt.registerLazySingleton<ReadAloudCommandHandler>(
    () => ReadAloudCommandHandler(
      sessions: ReadAloudSessionOwner(engine: () => getIt<EgyptianTtsWorker>()),
    ),
  );
}
