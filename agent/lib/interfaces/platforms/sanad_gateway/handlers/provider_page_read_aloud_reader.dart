import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/di_read_aloud.dart';
import 'package:sanad_agent/infrastructure/tts/egyptian_tts_worker.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_source.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_state.dart';

/// Reads the current read-aloud state for the Models and Providers page.
///
/// The page still answers when read-aloud is not registered in this runtime;
/// it then keeps its pre-choice `not_ready` row.
Map<String, dynamic>? readReadAloudSettingsSnapshot() {
  final getIt = GetIt.instance;
  if (!getIt.isRegistered<ReadAloudSourceStore>()) return null;
  final state = getIt<ReadAloudSourceStore>().readState();
  final localInstalled =
      getIt.isRegistered<EgyptianTtsWorker>() &&
      getIt<EgyptianTtsWorker>().isInstalled;
  return readAloudStatePayload(
    state: state,
    localInstalled: localInstalled,
    providers: readAloudCloudProviders(getIt),
  );
}
