import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/llm_usage_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/conversation_details_tab.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';

/// Feeds the conversation details tab from the app's live state.
///
/// The tab itself stays presentational; every selector lives here so the
/// details body rebuilds only when one of its four sources changes.
class ConversationDetailsConnector extends StatelessWidget {
  const ConversationDetailsConnector({super.key});

  @override
  Widget build(BuildContext context) {
    final session = context.select<SessionCubit, Session?>(
      (cubit) => cubit.state.selectedSession,
    );
    final device = context.select<DeviceCubit, DeviceConfig?>(
      (cubit) => switch (cubit.state) {
        DeviceActive(:final activeAgent) => activeAgent,
        _ => null,
      },
    );
    final execution = context.select<SessionMessagesCubit, SessionExecutionSnapshot?>(
      (cubit) => cubit.state.executionSnapshot ?? cubit.state.attentionState?.executionSnapshot,
    );
    final usage = context.select<SessionMessagesCubit, LlmUsageSnapshot?>(
      (cubit) => latestContextUsage(cubit.state.messages),
    );
    final permissionMode = context.select<SessionMessagesCubit, WorkspacePermissionMode>(
      (cubit) => cubit.state.permissionMode,
    );

    return ConversationDetailsTab(
      session: session,
      device: device,
      execution: execution,
      usage: usage,
      permissionMode: permissionMode,
    );
  }
}
