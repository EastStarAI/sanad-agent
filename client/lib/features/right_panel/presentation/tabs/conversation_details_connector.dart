import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/llm_usage_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/conversation_details_tab.dart';
import 'package:sanad_client/utils/toast_utils.dart';

/// The live conversation data one details rebuild reads.
typedef _LiveDetails = ({
  String? activeId,
  String? requestedId,
  SessionExecutionSnapshot? execution,
  LlmUsageSnapshot? usage,
});

/// Feeds the conversation details tab from the app's live state.
///
/// The tab itself stays presentational; every selector lives here so the
/// details body rebuilds only when one of its four sources changes.
class ConversationDetailsConnector extends StatelessWidget {
  const ConversationDetailsConnector({super.key});

  @override
  Widget build(BuildContext context) {
    final sessionState = context.select<SessionCubit, ({Session? selected, Map<String, List<Session>> all})>(
      (cubit) => (selected: cubit.state.selectedSession, all: cubit.state.agentSessions),
    );
    final selected = sessionState.selected;
    Session? session = selected;
    if (selected != null && selected.isIdentityPlaceholder) {
      final list = selected.deviceId == null ? null : sessionState.all[selected.deviceId];
      final match = list?.where((candidate) => candidate.id == selected.id && !candidate.isIdentityPlaceholder).firstOrNull;
      if (match != null) session = match;
    }
    final deviceState = context.select<DeviceCubit, ({String? activeId, List<DeviceConfig> agents})>(
      (cubit) => switch (cubit.state) {
        DeviceActive(:final activeAgent, :final agents) => (activeId: activeAgent.id, agents: agents),
        _ => (activeId: null, agents: const <DeviceConfig>[]),
      },
    );
    final live = context.select<SessionMessagesCubit, _LiveDetails>(
      (cubit) => (
        activeId: cubit.state.activeSessionId,
        requestedId: cubit.state.requestedSessionId,
        execution: cubit.state.executionSnapshot ?? cubit.state.attentionState?.executionSnapshot,
        usage: latestContextUsage(cubit.state.messages),
      ),
    );
    // ONE identity: the messages-derived execution and usage describe the
    // selected conversation only when the messages cubit works on the same
    // device and conversation and no history request is still hydrating.
    final isSameConversation =
        session != null &&
        deviceState.activeId == session.deviceId &&
        live.requestedId == null &&
        live.activeId == session.id;
    final device = deviceState.agents
        .where((agent) => agent.id == session?.deviceId)
        .firstOrNull;
    // The model row names a route exactly as the composer does, from the one
    // provider display-name projection of this logical device.
    final providerDisplayNames = context
        .select<ProviderUsageCubit, Map<String, String>>(
          (cubit) => cubit.state.displayNamesFor(
            device?.canonicalDeviceKey ?? cubit.localDeviceId,
          ),
        );
    // The switch is only offered when the connected Agent can persist it; an
    // old Agent omits the capability and the row stays hidden.
    final sessionDeviceId = session?.deviceId;
    final supportsSessionNotifications = context
        .select<DeviceCapabilitiesCubit, bool>(
          (cubit) =>
              sessionDeviceId != null &&
              (cubit
                      .state
                      .capabilitiesByAgentId[sessionDeviceId]
                      ?.supportsSessionNotifications ??
                  false),
        );
    final messagesCubit = context.read<SessionMessagesCubit>();

    return ConversationDetailsTab(
      session: session,
      device: device,
      execution: isSameConversation ? live.execution : null,
      usage: isSameConversation ? live.usage : null,
      providerDisplayNames: providerDisplayNames,
      notificationsEnabled: supportsSessionNotifications
          ? session?.notificationsEnabled
          : null,
      onNotificationsChanged: supportsSessionNotifications
          ? (enabled) async {
              final error = await messagesCubit.setNotificationsEnabled(enabled);
              if (error != null && context.mounted) {
                ToastUtils.showError(context, error);
              }
            }
          : null,
    );
  }
}
