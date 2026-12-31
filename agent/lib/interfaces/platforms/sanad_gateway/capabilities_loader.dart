import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/core/appearance/appearance_store.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/di_read_aloud.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/infrastructure/stt/hosted_dictation_channel.dart';
import 'package:sanad_agent/infrastructure/tts/egyptian_tts_worker.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_source.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';

import 'capabilities.dart';
import 'protocol/canonical_events.dart';

final _logger = Logger('SanadCapabilitiesLoader');

Future<AgentCapabilities> loadSanadCapabilities({
  AppearanceStore? appearanceStore,
  DictationService? dictation,
}) async {
  final runtimeService = getIt<LocalWorkspaceRuntimeService>();
  final slashCommands = await _searchSlashCommands(runtimeService);
  final store =
      appearanceStore ??
      (getIt.isRegistered<AppearanceStore>()
          ? getIt<AppearanceStore>()
          : const AppearanceStore());
  final appearance = await store.readAppearance();
  _logger.fine(
    'Building device capabilities without provider-backed model discovery.',
  );

  // A capability advertisement is optional context for registration, so a
  // missing or failing source degrades that one capability instead of aborting
  // the whole registration: an unadvertised dictation relay is the correct
  // fail-closed outcome, while an unregistered device loses everything.
  final dictationService =
      dictation ??
      (getIt.isRegistered<DictationService>()
          ? getIt<DictationService>()
          : null);
  final dictationReadiness = dictationService?.readiness();

  return AgentCapabilities(
    displayName: 'Sanad Agent',
    agentVersion: loadAgentVersion(),
    thinkingModes: const [],
    thinkingModeSource: 'model',
    supportsDictation: dictationReadiness?.isSupported ?? false,
    supportsReadAloud: _readAloudReady(),
    supportsDictationSourceSelection: dictationService != null,
    // The Gateway accepts a refusal code only for a device that cannot dictate
    // at all. A supported-but-not-ready device (missing model or native
    // runtime) keeps that typed reason on the live dictation status path, so
    // registration never fails on transient readiness.
    dictationUnavailableReason: dictationReadiness == null ||
            dictationReadiness.isSupported
        ? null
        : dictationReadiness.reason,
    // Advertised only when this Agent can dictate: a device that cannot open a
    // session must not invite a relay route it would have to refuse.
    dictationRelay: dictationReadiness != null && dictationReadiness.isSupported
        ? const DictationRelayLimits().toCapability()
        : null,
    modelSelectionScope: 'message',
    thinkingModeScope: 'message',
    backgroundTools: _backgroundToolsCapability(),
    appearance: appearance,
    slashCommands: slashCommands
        .map(
          (command) => SlashCommandOption(
            command: command['command'] as String,
            description: command['description'] as String,
          ),
        )
        .toList(growable: false),
  );
}

/// The advertised read-aloud capability follows the chosen voice: the local
/// helper is installed, or the chosen cloud connection has a key and a bound
/// model. Nothing here switches or falls back to another voice.
bool _readAloudReady() {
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

/// Build-static names of tools whose call may move to the background or be
/// cancelled by request.
///
/// The per-turn catalog builds `shell_execute` into each session's registry
/// copy, so the daemon-wide registry holds only core tools at capability time.
/// The waiting question and secret cards are background-capable too. Each
/// tool's `backgroundCapable` stays the runtime gate, and the contract test
/// pins this list to it.
const List<String> backgroundCapableToolNames = [
  'shell_execute',
  'system_ask_user',
  'system_secrets',
  // Older Clients look for the Plan 84 name when drawing the secret form's
  // background controls; the request action still keeps that tool name.
  'system_request_secret',
];

/// The tools this Agent can move to the background or cancel by request.
///
/// A host with no capable tool advertises nothing: the Client then shows no
/// control and an older peer stays indistinguishable.
Map<String, dynamic>? _backgroundToolsCapability() {
  final names = <String>{
    ...backgroundCapableToolNames,
    if (getIt.isRegistered<ToolsRegistry>())
      ...getIt<ToolsRegistry>()
          .allTools
          .where((tool) => tool.backgroundCapable)
          .map((tool) => tool.schema.name),
  };
  if (names.isEmpty) return null;
  return {
    'version': 1,
    'tools': names.toList(growable: false),
    // Task 927: the Client may read this Agent's live and finished background
    // tasks, one task's output, and its live per-session counts.
    BackgroundTaskSourceWire.capabilityMember:
        BackgroundTaskSourceWire.capabilityVersion,
  };
}

/// Slash commands are a discovery convenience: a runtime that cannot enumerate
/// them must not cost the device its registration.
Future<List<Map<String, dynamic>>> _searchSlashCommands(
  LocalWorkspaceRuntimeService runtimeService,
) async {
  try {
    return await runtimeService.searchSlashCommands();
  } on Object catch (error) {
    _logger.warning(
      'Slash command discovery failed; advertising none: ${error.runtimeType}',
    );
    return const [];
  }
}
