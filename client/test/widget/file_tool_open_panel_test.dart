import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_source.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/file_viewer_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/files_tab.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../helpers/fake_conversation_repository.dart';

class _FakeMessagesCubit extends Fake implements SessionMessagesCubit {
  _FakeMessagesCubit(this.state);

  @override
  final SessionMessagesState state;

  @override
  Stream<SessionMessagesState> get stream => const Stream.empty();
}

void main() {
  testWidgets('a file row opens a closed panel, then activates instead of duplicating', (tester) async {
    final panel = RightPanelController();
    addTearDown(panel.dispose);
    expect(panel.isOpen, isFalse);

    await _pumpRow(tester, panel, workspacePath: '/repo', path: '/repo/lib/a.dart');
    await _tapOpen(tester);

    expect(panel.isOpen, isTrue, reason: 'a closed panel opens');
    expect(panel.activeTab, RightPanelTab.file('lib/a.dart'));

    await _tapOpen(tester);
    expect(panel.tabs.where((tab) => tab.filePath != null), hasLength(1), reason: 'second tap does not duplicate');

    panel.open(RightPanelTab.file('lib/b.dart'));
    await _tapOpen(tester);
    expect(panel.activeTab, RightPanelTab.file('lib/a.dart'), reason: 'an existing tab activates');
    expect(panel.tabs.where((tab) => tab.filePath != null), hasLength(2));
  });

  testWidgets('the tree and a tool row name the same file as one tab', (tester) async {
    final panel = RightPanelController();
    addTearDown(panel.dispose);
    final transport = FakeConversationRepository();
    final repository = ConversationCacheRepository(
      cache: ConversationCacheStore(),
      transport: transport,
    );
    final tree = FilesTreeController(source: RepositoryWorkspaceFileSource(repository));
    addTearDown(tree.dispose);
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async =>
        const WorkspaceTreeSnapshot(
          workspaceId: 'ws-1',
          rootPath: '/repo',
          path: '/repo',
          entries: [
            WorkspaceTreeEntry(
              name: 'a.dart',
              path: '/repo/lib/a.dart',
              relativePath: 'lib/a.dart',
              isDirectory: false,
            ),
          ],
          truncated: false,
        );

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(800, 1400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      BlocProvider<SessionMessagesCubit>.value(
        value: _FakeMessagesCubit(
          SessionMessagesState(
            selectedWorkspace: DeviceWorkspace(id: 'ws-1', name: 'repo', path: '/alias/repo'),
          ),
        ),
        child: RightPanelOpenIntent(
          openFile: (opened) => panel.open(RightPanelTab.file(opened)),
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Column(
                children: [
                  SizedBox(
                    height: 300,
                    child: FilesTab(
                      treeController: tree,
                      fileStore: FileViewerStore(source: RepositoryWorkspaceFileSource(repository)),
                      panel: panel,
                      device: DeviceConfig(id: 'd1', name: 'MacBook', isOnline: true),
                      sessionId: 's1',
                      workspaceId: 'ws-1',
                      tab: const RightPanelTab.files(),
                      onClose: () {},
                    ),
                  ),
                  Expanded(
                    child: EventTile(
                      event: CanonicalEvent(
                        id: 'file_read-a',
                        kind: EventKind.toolCall,
                        timestamp: DateTime.utc(2026, 12, 15),
                        tool: {
                          'name': 'file_read',
                          'input': {'path': '/real/repo/lib/a.dart'},
                          'workspace_relative_path': 'lib/a.dart',
                          'output': jsonEncode({
                            'type': 'text',
                            'file': {'content': 'x'},
                          }),
                        },
                      ),
                      isExpanded: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('a.dart'));
    await tester.pumpAndSettle();
    expect(panel.tabs.where((tab) => tab.filePath != null), hasLength(1));

    await tester.tap(find.byKey(const Key('file_tool_open_btn')));
    await tester.pumpAndSettle();
    expect(panel.tabs.where((tab) => tab.filePath != null), hasLength(1));
    expect(panel.activeTab, RightPanelTab.file('lib/a.dart'));
  });

  testWidgets('an Agent field that is not workspace-relative is ignored', (tester) async {
    final panel = RightPanelController();
    addTearDown(panel.dispose);

    await _pumpRow(
      tester,
      panel,
      workspacePath: '/repo',
      path: '/repo/lib/a.dart',
      agentRelativePath: '../escape.dart',
    );
    await _tapOpen(tester);

    expect(panel.activeTab, RightPanelTab.file('lib/a.dart'));
  });

  testWidgets('an outside path reaches the viewer unchanged so the Agent refuses it', (tester) async {
    final panel = RightPanelController();
    addTearDown(panel.dispose);

    await _pumpRow(tester, panel, workspacePath: '/repo', path: '/etc/passwd');
    await _tapOpen(tester);

    expect(panel.activeTab, RightPanelTab.file('/etc/passwd'), reason: 'never rebased into the workspace');
  });
}

Future<void> _pumpRow(
  WidgetTester tester,
  RightPanelController panel, {
  required String workspacePath,
  required String path,
  String? agentRelativePath,
}) async {
  await tester.pumpWidget(
    BlocProvider<SessionMessagesCubit>.value(
      value: _FakeMessagesCubit(
        SessionMessagesState(
          selectedWorkspace: DeviceWorkspace(id: 'ws-1', name: 'repo', path: workspacePath),
        ),
      ),
      child: RightPanelOpenIntent(
        openFile: (opened) => panel.open(RightPanelTab.file(opened)),
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 700,
              child: EventTile(
                event: CanonicalEvent(
                  id: 'file_read-$path',
                  kind: EventKind.toolCall,
                  timestamp: DateTime.utc(2026, 12, 15),
                  tool: {
                    'name': 'file_read',
                    'input': {'path': path},
                    if (agentRelativePath != null)
                      'workspace_relative_path': agentRelativePath,
                    'output': jsonEncode({
                      'type': 'text',
                      'file': {'content': 'x'},
                    }),
                  },
                ),
                isExpanded: true,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _tapOpen(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('file_tool_open_btn')));
  await tester.pump();
}
