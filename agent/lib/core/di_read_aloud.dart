import 'package:get_it/get_it.dart';

import '../infrastructure/stt/cloud_provider_directory.dart';
import '../infrastructure/tts/egyptian_tts_worker.dart';
import '../infrastructure/tts/read_aloud_sample_cache.dart';
import '../infrastructure/tts/read_aloud_source.dart';
import '../infrastructure/tts/read_aloud_state.dart';
import '../infrastructure/tts/tts_egyptian_config.dart';
import '../infrastructure/tts/tts_voice_catalog.dart';
import '../infrastructure/tts/tts_voice_store.dart';
import '../interfaces/platforms/sanad_gateway/handlers/read_aloud_command_handler.dart';
import '../interfaces/runtime/read_aloud_session_owner.dart';
import 'config.dart';
import 'constants.dart';
import 'provider_runtime/provider_instance.dart';
import 'provider_runtime/provider_instance_repository.dart';
import 'provider_runtime/secret_store.dart';

/// The provider directory of the running container, or null when the provider
/// runtime is not registered in this runtime.
CloudProviderDirectory? readAloudCloudProviders(GetIt getIt) =>
    getIt.isRegistered<ProviderInstanceRepository>() &&
        getIt.isRegistered<SecretStore>()
    ? ProviderRuntimeCloudDirectory(
        getIt<ProviderInstanceRepository>(),
        getIt<SecretStore>(),
      )
    : null;

/// The Models and Providers page read-aloud snapshot; null when unregistered.
Map<String, dynamic>? readReadAloudSettingsSnapshot(GetIt getIt) {
  if (!getIt.isRegistered<ReadAloudSourceStore>()) return null;
  return readAloudStatePayload(
    state: getIt<ReadAloudSourceStore>().readState(),
    localInstalled:
        getIt.isRegistered<EgyptianTtsWorker>() &&
        getIt<EgyptianTtsWorker>().isInstalled,
    providers: readAloudCloudProviders(getIt),
  );
}

/// Whether this Agent can read aloud now with the chosen voice: the installed
/// local helper, or the chosen cloud connection with a key and a bound voice.
bool readAloudReady(GetIt getIt) {
  final localInstalled =
      getIt.isRegistered<EgyptianTtsWorker>() &&
      getIt<EgyptianTtsWorker>().isInstalled;
  final state = getIt.isRegistered<ReadAloudSourceStore>()
      ? getIt<ReadAloudSourceStore>().readState()
      : const ReadAloudSourceState(null);
  return readAloudVoiceReady(
    state: state,
    localInstalled: localInstalled,
    providers: readAloudCloudProviders(getIt),
  );
}

/// Registers read-aloud: the voice worker, the stored voice choice and the one
/// session owner that both gateway transports share.
void registerReadAloudServices(GetIt getIt) {
  // One Egyptian read-aloud worker per daemon. It starts its helper on the
  // first sentence, keeps it warm for the configured idle time, and closes
  // with the daemon. A typed `tts.egyptian_helper_dir` wins; without it the
  // worker reads the folder the voice package installs into, so an installed
  // package is found without editing `config.yaml`.
  getIt.registerLazySingleton<EgyptianTtsWorker>(() {
    final typed = getIt<Config>().modelAwarePolicy.ttsEgyptianHelperDir;
    final package = typed == null ? currentTtsVoicePackage() : null;
    return EgyptianTtsWorker(
      packageManaged: package != null,
      config: TtsEgyptianConfig(
        helperDir: package == null
            ? typed
            : ttsVoiceHelperDir(getSanadHome(), package),
      ),
    );
  });
  getIt.registerLazySingleton<ReadAloudSourceStore>(
    () => ReadAloudSourceStore(sanadHome: getSanadHome()),
  );
  getIt.registerLazySingleton<TtsVoiceStore>(
    () => TtsVoiceStore(sanadHome: getSanadHome()),
  );
  getIt.registerLazySingleton<ReadAloudCommandHandler>(
    () => ReadAloudCommandHandler(
      sessions: ReadAloudSessionOwner(
        // The stored default names the engine for each sentence; with no
        // choice it stays the local Egyptian voice, installed or not.
        engine: () => readAloudEngineFor(
          state: getIt<ReadAloudSourceStore>().readState(),
          local: getIt<EgyptianTtsWorker>(),
          providers: readAloudCloudProviders(getIt),
        ),
      ),
      available: () => readAloudReady(getIt),
      source: getIt<ReadAloudSourceStore>(),
      localInstalled: () =>
          getIt.isRegistered<EgyptianTtsWorker>() &&
          getIt<EgyptianTtsWorker>().isInstalled,
      instances: () => getIt.isRegistered<ProviderInstanceRepository>()
          ? getIt<ProviderInstanceRepository>().findAll()
          : const <ProviderInstance>[],
      providers: readAloudCloudProviders(getIt),
      voiceStore: getIt<TtsVoiceStore>(),
      localEngine: () => getIt<EgyptianTtsWorker>(),
      sampleCache: ReadAloudSampleCache(sanadHome: getSanadHome()),
    ),
  );
}
