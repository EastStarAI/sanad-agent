import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/di_read_aloud.dart';
import 'package:sanad_agent/infrastructure/tts/egyptian_tts_worker.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_source.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_state.dart';

/// Reads the read-aloud state for the page; null when not registered.
Map<String, dynamic>? readReadAloudSettingsSnapshot() {
  final getIt = GetIt.instance;
  if (!getIt.isRegistered<ReadAloudSourceStore>()) return null;
  return readAloudStatePayload(
    state: getIt<ReadAloudSourceStore>().readState(),
    localInstalled:
        getIt.isRegistered<EgyptianTtsWorker>() &&
        getIt<EgyptianTtsWorker>().isInstalled,
    providers: readAloudCloudProviders(getIt),
  );
}
