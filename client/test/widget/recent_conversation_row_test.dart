import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/recent_conversation.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_state_indicator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/recent/recent_conversation_row.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/utils/device_ui_mapper.dart';
import 'package:sanad_client/features/devices/presentation/widgets/device_identity.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../helpers/pump_app.dart';

/// The cross-device window row.
///
/// Two facts are pinned here and nowhere else: the device segment is the same
/// identity the sidebar header renders (operating-system glyph, name, and the
/// online/offline colour), and the leading slot is the sidebar's conversation
/// state vocabulary rather than a static chat glyph.
void main() {
  DeviceConfig device({
    String id = 'device-1',
    String name = 'Sanad Desktop',
    String platform = 'macos',
    bool isOnline = true,
  }) => DeviceConfig(
    id: id,
    name: name,
    metadata: {'platform': platform},
    isOnline: isOnline,
  );

  Session session({String id = 's1'}) => Session(
    id: id,
    title: 'Plan the migration',
    deviceId: 'device-1',
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
    lastMessageAt: DateTime(2026, 1, 1),
  );

  RecentConversation entry(DeviceConfig owner, {String? workspace}) =>
      RecentConversation(
        session: session(),
        device: owner,
        registeredWorkspaceName: workspace,
      );

  Future<void> pumpRow(
    WidgetTester tester, {
    required RecentConversation entry,
    SessionAttentionState? attention,
    VoidCallback? onTap,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(480, 240);
    addTearDown(tester.view.reset);
    await pumpTestApp(
      tester,
      child: RecentConversationRow(
        entry: entry,
        showDeviceName: true,
        attention: attention,
        onTap: onTap,
      ),
    );
  }

  Color statusDotColour(WidgetTester tester, String deviceId) {
    final dot = tester.widget<Container>(
      find.descendant(
        of: find.byKey(ValueKey('recent_device_status_dot:$deviceId')),
        matching: find.byType(Container),
      ),
    );
    return (dot.decoration! as BoxDecoration).color!;
  }

  group('device identity', () {
    testWidgets('the row names the device with its operating-system glyph, name and online colour', (tester) async {
      await pumpRow(tester, entry: entry(device()));

      expect(find.byType(DeviceIdentity), findsOneWidget);
      expect(find.byIcon(Icons.apple), findsOneWidget, reason: 'macOS keeps its own glyph');
      expect(find.text('Sanad Desktop'), findsOneWidget);
      expect(statusDotColour(tester, 'device-1'), kDeviceOnlineStatusColor);
    });

    testWidgets('a Windows device keeps the platform glyph, not a generic computer', (tester) async {
      await pumpRow(tester, entry: entry(device(platform: 'windows')));

      expect(find.byIcon(Icons.window), findsOneWidget);
      expect(find.byIcon(Icons.computer), findsNothing, reason: 'the platform decides the glyph');
    });

    testWidgets('an offline device keeps the offline colour and cannot be opened', (tester) async {
      var opened = false;
      await pumpRow(
        tester,
        entry: entry(device(isOnline: false)),
        onTap: () => opened = true,
      );

      expect(
        statusDotColour(tester, 'device-1'),
        kDeviceOfflineColor,
        reason: 'offline is a colour, not only an absent action',
      );
      final l10n = AppLocalizations.of(tester.element(find.byType(RecentConversationRow)))!;
      expect(find.text(l10n.deviceOffline), findsOneWidget);

      final inkWell = tester.widget<InkWell>(find.byType(InkWell));
      expect(inkWell.onTap, isNull, reason: 'an offline conversation stays unopenable');
      await tester.tap(find.byType(RecentConversationRow));
      expect(opened, isFalse);
    });
  });

  group('conversation state', () {
    testWidgets('a question for the user renders the primary help icon at sidebar size', (tester) async {
      await pumpRow(
        tester,
        entry: entry(device()),
        attention: _attention(SessionExecutionState.running, request: _request('system_ask_user')),
      );

      expect(find.byType(ConversationStateIndicator), findsOneWidget);
      final icon = tester.widget<Icon>(find.byIcon(Icons.help_outline));
      final scheme = Theme.of(tester.element(find.byType(RecentConversationRow))).colorScheme;
      expect(icon.color, scheme.primary);
      expect(icon.size, 14, reason: 'the window uses the sidebar icon size');
    });

    testWidgets('a permission request renders the tertiary pending icon', (tester) async {
      await pumpRow(
        tester,
        entry: entry(device()),
        attention: _attention(SessionExecutionState.running, request: _request('shell')),
      );

      final icon = tester.widget<Icon>(find.byIcon(Icons.pending_actions_outlined));
      final scheme = Theme.of(tester.element(find.byType(RecentConversationRow))).colorScheme;
      expect(icon.color, scheme.tertiary);
      expect(icon.size, 14);
      expect(find.byIcon(Icons.help_outline), findsNothing, reason: 'a permission is not a question');
    });

    testWidgets('a running session renders the activity dot', (tester) async {
      await ActivityAnimationPolicy.withContinuousActivityAnimationOverrideAsync(false, () async {
        await pumpRow(
          tester,
          entry: entry(device()),
          attention: _attention(SessionExecutionState.running),
        );

        final dot = tester.widget<Container>(find.byKey(const Key('conversation_state_busy_dot_static')));
        expect((dot.decoration! as BoxDecoration).color, const Color(0xFF22C55E));
      });
    });

    testWidgets('blocked, waiting, stopping and queued each render their own icon and theme role', (tester) async {
      final cases = <(
        SessionExecutionState,
        IconData,
        Color Function(ColorScheme),
      )>[
        (SessionExecutionState.blocked, Icons.error_outline, (scheme) => scheme.error),
        (SessionExecutionState.waiting, Icons.schedule_outlined, (scheme) => scheme.tertiary),
        (SessionExecutionState.stopping, Icons.stop_circle_outlined, (scheme) => scheme.error),
        (SessionExecutionState.queued, Icons.queue_outlined, (scheme) => scheme.secondary),
      ];

      for (final (state, icon, colourOf) in cases) {
        await pumpRow(
          tester,
          entry: entry(device()),
          attention: _attention(state),
        );

        final visual = tester.widget<Icon>(find.byIcon(icon));
        final scheme = Theme.of(tester.element(find.byType(RecentConversationRow))).colorScheme;
        expect(visual.color, colourOf(scheme), reason: '$state keeps its theme role');
        expect(visual.size, 14, reason: '$state keeps the sidebar icon size');
      }
    });

    testWidgets('a normal session renders no state and no static glyph', (tester) async {
      await pumpRow(tester, entry: entry(device()));

      expect(find.byType(ConversationStateIndicator), findsOneWidget);
      expect(find.byIcon(Icons.help_outline), findsNothing);
      expect(find.byIcon(Icons.pending_actions_outlined), findsNothing);
      expect(find.byKey(const Key('conversation_state_busy_dot_static')), findsNothing);
      expect(find.byKey(const Key('conversation_state_busy_dot_animated')), findsNothing);
    });
  });
}

SessionAttentionState _attention(SessionExecutionState state, {DeviceSuspendedRequest? request}) =>
    SessionAttentionState(
      sessionId: 's1',
      executionSnapshot: SessionExecutionSnapshot(
        sessionId: 's1',
        state: state,
        workItemId: state == SessionExecutionState.idle ? null : 'work-s1',
        requestId: state == SessionExecutionState.idle ? null : 'request-s1',
        revision: 1,
        updatedAt: null,
      ),
      runtimeNotice: null,
      pendingSuspendedRequest: request,
    );

DeviceSuspendedRequest _request(String toolName) => DeviceSuspendedRequest(
  requestId: 'suspended-s1',
  sessionId: 's1',
  toolName: toolName,
  permissionClass: 'workspace_write',
  scope: 'workspace',
  workspaceId: null,
  workspaceName: null,
  workspacePath: null,
  toolInput: const {},
  tool: const {},
);
