import 'dart:io';

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/app_config.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/secret_store.dart';
import 'package:sanad_agent/core/update/agent_update_service.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';

void registerDictationServices(GetIt getIt) {
  // One dictation owner per daemon: the local socket channel, the hosted relay,
  // the capability projection, and the Device settings projection all resolve
  // this instance, so the session lease, engine residency, and catalog state can
  // never diverge.
  //
  // The runtime re-install retry is injected from the update layer: a failed
  // `agent-runtime` download or verification disables dictation only, and the
  // readiness reason is what the owner retries from the Client.
  getIt.registerLazySingleton<DictationService>(
    () => DictationService(
      sanadHome: getSanadHome(),
      // A cloud transcription source names a provider connection and reads its
      // key from the provider runtime's store (746h).
      cloudProviders: ProviderRuntimeCloudDirectory(
        getIt<ProviderInstanceRepository>(),
        getIt<SecretStore>(),
      ),
      runtimeInstaller: () => AgentUpdateService(
        currentVersion: getIt<Config>().version,
        executablePath: Platform.resolvedExecutable,
        isSourceManaged: AppConfig.isSourceRun,
      ).refreshRuntime(),
    ),
  );
}
