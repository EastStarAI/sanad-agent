import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_state_indicator.dart';

SessionAttentionState _attention(
  SessionExecutionState state, {
  DeviceSuspendedRequest? request,
}) => SessionAttentionState(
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

/// The one conversation-state vocabulary.
///
/// The sidebar rows and the cross-device window must read the same mapping, so
/// this suite pins the mapping itself and then fails if either surface starts
/// declaring its own icons again.
void main() {
  group('conversationVisualStateOf', () {
    test('a user question is a question, any other suspension is a permission', () {
      expect(
        conversationVisualStateOf(
          _attention(
            SessionExecutionState.running,
            request: _request('system_ask_user'),
          ),
        ),
        ConversationVisualState.question,
      );
      expect(
        conversationVisualStateOf(
          _attention(SessionExecutionState.running, request: _request('shell')),
        ),
        ConversationVisualState.permission,
      );
    });

    test('every execution state maps to exactly one visual', () {
      expect(
        conversationVisualStateOf(_attention(SessionExecutionState.running)),
        ConversationVisualState.running,
      );
      expect(
        conversationVisualStateOf(_attention(SessionExecutionState.resuming)),
        ConversationVisualState.running,
      );
      expect(
        conversationVisualStateOf(_attention(SessionExecutionState.queued)),
        ConversationVisualState.queued,
      );
      expect(
        conversationVisualStateOf(_attention(SessionExecutionState.waiting)),
        ConversationVisualState.waiting,
      );
      expect(
        conversationVisualStateOf(_attention(SessionExecutionState.stopping)),
        ConversationVisualState.stopping,
      );
      expect(
        conversationVisualStateOf(_attention(SessionExecutionState.blocked)),
        ConversationVisualState.blocked,
      );
      expect(
        conversationVisualStateOf(_attention(SessionExecutionState.idle)),
        ConversationVisualState.normal,
      );
      expect(conversationVisualStateOf(null), ConversationVisualState.normal);
    });
  });

  group('one vocabulary, one implementation', () {
    const stateIcons = [
      'Icons.help_outline',
      'Icons.pending_actions_outlined',
      'Icons.error_outline',
      'Icons.schedule_outlined',
      'Icons.stop_circle_outlined',
      'Icons.queue_outlined',
    ];

    test('the state icons are declared only in the shared indicator', () {
      final indicator = File(
        'lib/features/conversations/presentation/widgets/conversation_state_indicator.dart',
      ).readAsStringSync();
      for (final icon in stateIcons) {
        expect(indicator, contains(icon), reason: '$icon belongs to the shared indicator');
      }

      for (final surface in const [
        'lib/features/conversations/presentation/widgets/sidebar/sidebar_conversation_row.dart',
        'lib/features/conversations/presentation/widgets/recent/recent_conversation_row.dart',
      ]) {
        final source = File(surface).readAsStringSync();
        expect(source, contains('ConversationStateIndicator'), reason: '$surface must reuse the shared indicator');
        for (final icon in stateIcons) {
          expect(source, isNot(contains(icon)), reason: '$surface must not redeclare $icon');
        }
      }
    });

    test('the device identity is declared once and reused, never rebuilt', () {
      final identity = File(
        'lib/features/devices/presentation/widgets/device_identity.dart',
      ).readAsStringSync();
      expect(identity, contains('class DeviceIdentity'));

      for (final surface in const [
        'lib/features/conversations/presentation/widgets/sidebar/sidebar_device_header_bar.dart',
        'lib/features/conversations/presentation/widgets/conversation_app_bar.dart',
        'lib/features/conversations/presentation/widgets/recent/recent_conversation_row.dart',
      ]) {
        final source = File(surface).readAsStringSync();
        expect(source, contains('DeviceIdentity('), reason: '$surface must reuse the shared identity');
        expect(source, isNot(contains('buildIcon(')), reason: '$surface must not build its own glyph');
      }
    });
  });
}
