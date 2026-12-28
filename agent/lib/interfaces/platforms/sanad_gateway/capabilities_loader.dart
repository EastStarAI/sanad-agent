import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/core/appearance/appearance_store.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/infrastructure/stt/dictation_service.dart';
import 'package:sanad_agent/infrastructure/stt/hosted_dictation_channel.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';

import 'capabilities.dart';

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
    backgroundTools: await _backgroundToolsCapability(runtimeService),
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
  'system_request_secret',
];

/// The tools this Agent can move to the background or cancel by request.
///
/// A host with no capable tool advertises nothing: the Client then shows no
/// control and an older peer stays indistinguishable.
Future<Map<String, dynamic>?> _backgroundToolsCapability(
  LocalWorkspaceRuntimeService runtimeService,
) async {
  // Switching the background group off withdraws the capability so the Client
  // stops offering background controls; the Agent enforces the same switch on
  // every turn and on every move request.
  final policy = await runtimeService.readGlobalToolGroupPolicy();
  if (!policy.isGroupEnabled(ToolGroups.backgroundTasks)) return null;
  final names = <String>{
    ...backgroundCapableToolNames,
    if (getIt.isRegistered<ToolsRegistry>())
      ...getIt<ToolsRegistry>()
          .allTools
          .where((tool) => tool.backgroundCapable)
          .map((tool) => tool.schema.name),
  };
  if (names.isEmpty) return null;
  return {'version': 1, 'tools': names.toList(growable: false)};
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
