import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/runtime/workspace_path_resolver.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_tool_path_identity.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/evolution/compaction/model_context_projection.dart';
import 'package:sanad_agent/evolution/db/session_message_repository.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_history/session_history_projector.dart';
import 'package:test/test.dart';

OriginatingToolCallContext? _noToolOrigin(
  String sessionId, {
  required String toolCallId,
  String? turnId,
}) => null;

void main() {
  group('SessionHistoryProjector workspace identity replay', () {
    late Directory temp;
    late Directory realRoot;
    late Directory otherRoot;
    late String aliasPath;
    late String canonicalFilePath;
    const workspaceId = 'workspace-1';

    setUp(() {
      WorkspacePathResolver.clearCache();
      temp = Directory.systemTemp.createTempSync('history-identity-');
      realRoot = Directory(p.join(temp.path, 'real', 'repo'))
        ..createSync(recursive: true);
      otherRoot = Directory(p.join(temp.path, 'other', 'repo'))
        ..createSync(recursive: true);
      File(p.join(realRoot.path, 'lib', 'a.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync('final a = 1;');
      aliasPath = p.join(temp.path, 'alias');
      Link(aliasPath).createSync(realRoot.path);
      canonicalFilePath = p.join(realRoot.path, 'lib', 'a.dart');
    });

    tearDown(() {
      WorkspacePathResolver.clearCache();
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    Map<String, dynamic> sessionMetadata() => {
      'workspace_id': workspaceId,
      'workspace_path': aliasPath,
    };

    Map<String, String> storedIdentity() =>
        WorkspaceToolPathIdentity.provenance(
          workspaceId: workspaceId,
          workspaceRoot: aliasPath,
          toolName: 'file_read',
          arguments: {'path': canonicalFilePath},
        );

    String? projectedIdentity({
      required Map<String, dynamic>? toolResultMetadata,
      required Map<String, dynamic>? sessionMetadata,
    }) {
      // Reopening history starts from a fresh daemon, so no root cache survives.
      WorkspacePathResolver.clearCache();
      const projector = SessionHistoryProjector(
        toolCallOriginLookup: _noToolOrigin,
      );
      final projection = projector.project(
        sessionId: 'session-1',
        persistedMessages: [
          PersistedMessage(
            rowId: 1,
            message: Message(
              role: MessageRole.assistant,
              toolCalls: [
                ToolCall(
                  id: 'call-1',
                  name: 'file_read',
                  arguments: {'path': canonicalFilePath},
                ),
              ],
            ),
          ),
          PersistedMessage(
            rowId: 2,
            message: Message(
              role: MessageRole.tool,
              content: 'ok',
              toolCallId: 'call-1',
              metadata: toolResultMetadata,
            ),
          ),
        ],
        followingMessage: null,
        baseTime: DateTime.utc(2026, 12, 15),
        sessionMetadata: sessionMetadata,
        activeContinuation: const {},
      );
      final toolUse = projection.messages.firstWhere(
        (row) => row['type'] == 'tool_use',
      );
      return toolUse['workspace_relative_path'] as String?;
    }

    test('replays the stored identity after the workspace moved', () {
      final stored = storedIdentity();
      expect(stored['workspace_relative_path'], 'lib/a.dart');

      realRoot.renameSync(p.join(temp.path, 'moved'));

      expect(
        projectedIdentity(
          toolResultMetadata: stored,
          sessionMetadata: sessionMetadata(),
        ),
        'lib/a.dart',
      );
    });

    test('replays the stored identity after the workspace was deleted', () {
      final stored = storedIdentity();

      realRoot.deleteSync(recursive: true);

      expect(
        projectedIdentity(
          toolResultMetadata: stored,
          sessionMetadata: sessionMetadata(),
        ),
        'lib/a.dart',
      );
      // A row without reliable provenance keeps the legacy path.
      expect(
        projectedIdentity(
          toolResultMetadata: null,
          sessionMetadata: sessionMetadata(),
        ),
        isNull,
      );
    });

    test('replays the stored identity after the workspace link changed', () {
      final stored = storedIdentity();

      Link(aliasPath).deleteSync();
      Link(aliasPath).createSync(otherRoot.path);

      expect(
        projectedIdentity(
          toolResultMetadata: stored,
          sessionMetadata: sessionMetadata(),
        ),
        'lib/a.dart',
      );
    });

    test('a legacy row resolves today and ignores identity of another '
        'workspace', () {
      expect(
        projectedIdentity(
          toolResultMetadata: null,
          sessionMetadata: sessionMetadata(),
        ),
        'lib/a.dart',
      );
      expect(
        projectedIdentity(
          toolResultMetadata: {
            'workspace_id': 'workspace-other',
            'workspace_relative_path': 'lib/old.dart',
          },
          sessionMetadata: sessionMetadata(),
        ),
        'lib/a.dart',
      );
    });
  });
}
