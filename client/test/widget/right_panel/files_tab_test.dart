import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/app_markdown_renderer.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_source.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/file_viewer_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/files_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_host.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_toggle_button.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/code_content_view.dart';
import 'package:sanad_client/shared/widgets/markdown_view_switch.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';

import '../../helpers/fake_conversation_repository.dart';

void main() {
  final device = DeviceConfig(id: 'd1', name: 'MacBook', isOnline: true);
  final modified = DateTime.utc(2026, 6, 15, 10, 30);

  WorkspaceTreeSnapshot snapshot(String path, List<WorkspaceTreeEntry> entries, {bool truncated = false}) =>
      WorkspaceTreeSnapshot(
        workspaceId: 'ws-1',
        rootPath: '/repo',
        path: path,
        parentPath: path == '/repo' ? null : '/repo',
        entries: entries,
        truncated: truncated,
      );

  late FakeConversationRepository transport;
  late ConversationCacheRepository repository;
  late WorkspaceFileContentSource source;
  late FilesTreeController controller;
  late FileViewerStore fileStore;
  late RightPanelController panel;

  setUp(() {
    transport = FakeConversationRepository();
    transport.workspaceFileReadResult = const WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: 'a.dart',
      content: 'void main() {}',
      size: 14,
      revision: 'r1',
    );
    repository = ConversationCacheRepository(cache: ConversationCacheStore(), transport: transport);
    source = WorkspaceFileContentSource(repository);
    controller = FilesTreeController(source: source);
    fileStore = FileViewerStore(source: source);
    panel = RightPanelController();
  });

  tearDown(() {
    panel.dispose();
    fileStore.dispose();
    controller.dispose();
  });

  Future<void> pumpTab(
    WidgetTester tester, {
    String? workspaceId = 'ws-1',
    DeviceConfig? activeDevice,
    Locale locale = const Locale('en'),
    Size size = const Size(800, 600),
    RightPanelTab tab = const RightPanelTab.files(),
    bool openPanel = true,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    if (openPanel) panel.open(tab);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: AnimatedBuilder(
            animation: panel,
            builder: (context, _) {
              final active = panel.activeTab;
              final filesTab = active != null && active.kind == RightPanelTabKind.files ? active : tab;
              return FilesTab(
                treeController: controller,
                fileStore: fileStore,
                panel: panel,
                device: activeDevice ?? device,
                sessionId: 's1',
                workspaceId: workspaceId,
                tab: filesTab,
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('tree rows show names and file icons only, and lazy-load expanded folders scoped', (tester) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async {
      return switch (path) {
        null => snapshot('/repo', [
          const WorkspaceTreeEntry(name: 'lib', path: '/repo/lib', relativePath: 'lib', isDirectory: true),
          const WorkspaceTreeEntry(name: 'docs', path: '/repo/docs', relativePath: 'docs', isDirectory: true),
          WorkspaceTreeEntry(
            name: 'README.md',
            path: '/repo/README.md',
            relativePath: 'README.md',
            isDirectory: false,
            size: 2048,
            modifiedAt: modified,
          ),
        ]),
        '/repo/lib' => snapshot('/repo/lib', [
          WorkspaceTreeEntry(
            name: 'main.dart',
            path: '/repo/lib/main.dart',
            relativePath: 'lib/main.dart',
            isDirectory: false,
            size: 512,
            modifiedAt: modified,
          ),
        ]),
        '/repo/docs' => snapshot('/repo/docs', [
          WorkspaceTreeEntry(
            name: 'guide.md',
            path: '/repo/docs/guide.md',
            relativePath: 'docs/guide.md',
            isDirectory: false,
            size: 1024,
            modifiedAt: modified,
          ),
        ]),
        _ => throw StateError('Unexpected path: $path'),
      };
    };

    await pumpTab(tester);

    expect(find.text('lib'), findsOneWidget);
    expect(find.text('docs'), findsOneWidget);
    expect(find.text('README.md'), findsOneWidget);
    expect(find.byType(FileExtensionIcon), findsOneWidget, reason: 'the tree uses the shared icon library');
    expect(find.textContaining('KB'), findsNothing, reason: 'rows are name-only');
    expect(find.textContaining('Jun'), findsNothing, reason: 'rows carry no mtime');
    expect(transport.browseWorkspaceTreeRequests, [
      {'device_id': 'd1', 'workspace_id': 'ws-1', 'path': null},
    ]);

    await tester.tap(find.text('lib'));
    await tester.pumpAndSettle();
    expect(find.text('main.dart'), findsOneWidget);
    expect(find.text('guide.md'), findsNothing);

    await tester.tap(find.text('docs'));
    await tester.pumpAndSettle();
    expect(find.text('guide.md'), findsOneWidget);
    expect(transport.browseWorkspaceTreeRequests.last, {
      'device_id': 'd1',
      'workspace_id': 'ws-1',
      'path': '/repo/docs',
    });
    expect(
      transport.browseWorkspaceTreeRequests.every((request) => request['workspace_id'] == 'ws-1'),
      isTrue,
    );

    // Collapsing and re-expanding reuses the loaded snapshot without re-fetching.
    await tester.tap(find.text('lib'));
    await tester.pumpAndSettle();
    expect(find.text('main.dart'), findsNothing);
    await tester.tap(find.text('lib'));
    await tester.pumpAndSettle();
    expect(find.text('main.dart'), findsOneWidget);
    expect(transport.browseWorkspaceTreeRequests, hasLength(3));
  });

  test('shares one in-flight browseWorkspaceTree request per device, workspace, and path', () async {
    final completer = Completer<WorkspaceTreeSnapshot>();
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) => completer.future;

    final first = repository.browseWorkspaceTree(device, workspaceId: 'ws-1', path: '/repo/lib');
    final second = repository.browseWorkspaceTree(device, workspaceId: 'ws-1', path: '/repo/lib');
    expect(transport.browseWorkspaceTreeRequests, hasLength(1));

    completer.complete(snapshot('/repo/lib', const []));
    expect(await first, same(await second));
  });

  test('a late answer after a device or workspace switch never replaces the new tree', () async {
    final oldAnswer = Completer<WorkspaceTreeSnapshot>();
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) =>
        workspaceId == 'ws-old' ? oldAnswer.future : Future.value(snapshot('/repo', const []));

    controller.bind(device: device, workspaceId: 'ws-old');
    controller.ensureRootLoaded(notifyStart: false);
    final otherDevice = DeviceConfig(id: 'd2', name: 'Phone', isOnline: true);
    controller.bind(device: otherDevice, workspaceId: 'ws-new');
    controller.ensureRootLoaded(notifyStart: false);
    expect(transport.browseWorkspaceTreeRequests, [
      {'device_id': 'd1', 'workspace_id': 'ws-old', 'path': null},
      {'device_id': 'd2', 'workspace_id': 'ws-new', 'path': null},
    ]);

    await Future<void>.delayed(Duration.zero);
    oldAnswer.complete(
      snapshot('/repo', [
        const WorkspaceTreeEntry(
          name: 'old.dart',
          path: '/repo/old.dart',
          relativePath: 'old.dart',
          isDirectory: false,
        ),
      ]),
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.snapshotFor('')!.entries, isEmpty);
  });

  testWidgets('an expanded folder shows loading, then its children', (tester) async {
    final pending = Completer<WorkspaceTreeSnapshot>();
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) {
      if (path == '/repo/dir') return pending.future;
      return Future.value(
        snapshot('/repo', [
          const WorkspaceTreeEntry(name: 'dir', path: '/repo/dir', relativePath: 'dir', isDirectory: true),
        ]),
      );
    };

    await pumpTab(tester);
    await tester.tap(find.text('dir'));
    await tester.pump();
    expect(find.byKey(const ValueKey('right_panel_tree_status_/repo/dir')), findsOneWidget);

    pending.complete(
      snapshot('/repo/dir', [
        const WorkspaceTreeEntry(
          name: 'child.dart',
          path: '/repo/dir/child.dart',
          relativePath: 'dir/child.dart',
          isDirectory: false,
        ),
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('child.dart'), findsOneWidget);
    expect(find.byKey(const ValueKey('right_panel_tree_status_/repo/dir')), findsNothing);
  });

  testWidgets('an expanded folder shows error+retry and then empty', (tester) async {
    var mode = 'error';
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async {
      if (path == '/repo/dir') {
        if (mode == 'error') throw StateError('boom');
        return snapshot('/repo/dir', const []);
      }
      return snapshot('/repo', [
        const WorkspaceTreeEntry(name: 'dir', path: '/repo/dir', relativePath: 'dir', isDirectory: true),
      ]);
    };

    await pumpTab(tester);
    await tester.tap(find.text('dir'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('right_panel_tree_status_/repo/dir')), findsOneWidget);
    expect(find.text('Could not load files.'), findsOneWidget);

    mode = 'empty';
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('This folder is empty.'), findsOneWidget);
    expect(
      transport.browseWorkspaceTreeRequests.where((request) => request['path'] == '/repo/dir'),
      hasLength(2),
    );
  });

  testWidgets('the window toggle opens Files beside Details with Details active', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: RightPanelToggleButton(controller: panel)),
      ),
    );
    await tester.tap(find.byKey(const Key('right_panel_toggle_btn')));
    await tester.pump();

    expect(panel.tabs, [const RightPanelTab.conversationDetails(), const RightPanelTab.files()]);
    expect(panel.activeTab, const RightPanelTab.conversationDetails());
  });

  testWidgets('handles empty, truncated+refresh, error+retry, and missing/exec_root workspace', (tester) async {
    for (final badId in <String?>[null, '   ', 'exec_root:/tmp/x']) {
      await pumpTab(tester, workspaceId: badId);
      expect(find.text('No registered workspace is selected for this conversation.'), findsOneWidget);
    }
    expect(transport.browseWorkspaceTreeRequests, isEmpty);

    var fail = true;
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async {
      if (fail) throw StateError('boom');
      return snapshot('/repo', const [], truncated: true);
    };

    await pumpTab(tester);
    expect(find.text('Could not load files.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    fail = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('This folder is empty.'), findsOneWidget);
    expect(find.text('Showing the first set of entries for this folder.'), findsOneWidget);
    expect(transport.browseWorkspaceTreeRequests, hasLength(2));

    await tester.tap(find.byKey(const Key('right_panel_files_refresh_btn')));
    await tester.pumpAndSettle();
    expect(transport.browseWorkspaceTreeRequests, hasLength(3));
  });

  testWidgets('wide tab shows the file pane and the tree at the logical end with search above and hint when empty', (
    tester,
  ) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
      const WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a.dart', relativePath: 'a.dart', isDirectory: false),
      const WorkspaceTreeEntry(name: 'guide.md', path: '/repo/guide.md', relativePath: 'guide.md', isDirectory: false),
    ]);

    await pumpTab(tester);
    final l10n = AppLocalizations.of(tester.element(find.byType(FilesTab)))!;

    final fileRect = tester.getRect(find.byKey(const Key('right_panel_file_pane')));
    final treeRect = tester.getRect(find.byKey(const Key('right_panel_tree_pane')));
    expect(treeRect.left, greaterThanOrEqualTo(fileRect.right), reason: 'LTR tree is at the logical end (right)');
    expect(find.byKey(const Key('right_panel_files_empty_pane')), findsOneWidget);
    expect(find.text(l10n.rightPanelFilesSelectFileHint), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const Key('right_panel_files_search_field'))).bottom,
      lessThanOrEqualTo(tester.getRect(find.text('a.dart')).top),
      reason: 'search sits above the tree rows',
    );

    await tester.enterText(find.byKey(const Key('right_panel_files_search_field')), 'guide');
    await tester.pump();
    expect(find.text('guide.md'), findsOneWidget);
    expect(find.text('a.dart'), findsNothing);

    await tester.enterText(find.byKey(const Key('right_panel_files_search_field')), 'missing');
    await tester.pump();
    expect(find.byKey(const Key('right_panel_files_no_matches')), findsOneWidget);
    expect(find.text(l10n.rightPanelFilesNoMatches), findsOneWidget);

    await tester.tap(find.byKey(const Key('right_panel_files_search_clear')));
    await tester.pump();
    expect(find.text('a.dart'), findsOneWidget);
    expect(find.text('guide.md'), findsOneWidget);
  });

  testWidgets('RTL mirrors the two panes while keeping logical order and localized text', (tester) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
      const WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a.dart', relativePath: 'a.dart', isDirectory: false),
    ]);

    await pumpTab(tester, locale: const Locale('ar'));
    final l10n = AppLocalizations.of(tester.element(find.byType(FilesTab)))!;
    final fileRect = tester.getRect(find.byKey(const Key('right_panel_file_pane')));
    final treeRect = tester.getRect(find.byKey(const Key('right_panel_tree_pane')));
    expect(treeRect.right, lessThanOrEqualTo(fileRect.left), reason: 'RTL tree is at the logical end (left)');
    expect(find.text(l10n.rightPanelFilesSearchHint), findsOneWidget);
    expect(find.text(l10n.rightPanelFilesSelectFileHint), findsOneWidget);
    expect(
      find.text(l10n.rightPanelFilesTabTitle),
      findsNothing,
      reason: 'the tab is tree-only with a hint, not a body title',
    );
  });

  testWidgets('tapping a tree file opens it in the same tab, titles the tab by name with its icon, and keep one tab', (
    tester,
  ) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
      const WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a.dart', relativePath: 'a.dart', isDirectory: false),
    ]);
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => FilesTab(
          treeController: controller,
          fileStore: fileStore,
          panel: panel,
          device: device,
          sessionId: 's1',
          workspaceId: 'ws-1',
          tab: tab,
        ),
        label: (context, tab) => tab.filePath == null ? 'Files' : fileTabLabel(tab.filePath!),
      );
    panel.open(const RightPanelTab.files());

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            height: 600,
            width: 800,
            child: RightPanelHost(controller: panel, registry: registry, width: 800),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(of: find.byKey(const Key('right_panel_tab_files')), matching: find.text('Files')),
      findsOneWidget,
    );
    await tester.tap(find.text('a.dart'));
    await tester.pumpAndSettle();

    expect(panel.tabs, [RightPanelTab.file('a.dart')], reason: 'the same tab now holds the file');
    expect(panel.activeTab, RightPanelTab.file('a.dart'));
    expect(find.byKey(const Key('right_panel_tab_a.dart')), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(const Key('right_panel_tab_a.dart')), matching: find.text('a.dart')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byKey(const Key('right_panel_tab_a.dart')), matching: find.byType(FileExtensionIcon)),
      findsOneWidget,
      reason: 'the file tab shows the library icon beside the name',
    );
    expect(find.byType(FileViewerTab), findsOneWidget);
    expect(find.byKey(const Key('right_panel_files_empty_pane')), findsNothing);

    // Hiding and showing the tree keeps the file open.
    await tester.tap(find.byKey(const Key('right_panel_files_tree_toggle_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_tree_pane')), findsNothing);
    expect(find.byType(FileViewerTab), findsOneWidget);
    await tester.tap(find.byKey(const Key('right_panel_files_tree_toggle_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_tree_pane')), findsOneWidget);
  });

  testWidgets('an empty Files tab always shows the tree, and a direct file open keeps the hidden choice', (
    tester,
  ) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
      const WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a.dart', relativePath: 'a.dart', isDirectory: false),
    ]);
    await pumpTab(tester, tab: RightPanelTab.file('a.dart'));
    expect(find.byKey(const Key('right_panel_tree_pane')), findsOneWidget);

    await tester.tap(find.byKey(const Key('right_panel_files_tree_toggle_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_tree_pane')), findsNothing);

    // Opening a tree-only Files tab shows the tree again, with no way to hide it.
    panel.open(const RightPanelTab.files());
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_tree_pane')), findsOneWidget);
    expect(tester.widget<IconButton>(find.byKey(const Key('right_panel_files_tree_toggle_btn'))).onPressed, isNull);

    // Switching back to the file tab keeps the owner's hidden choice.
    panel.activate(RightPanelTab.file('a.dart'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_tree_pane')), findsNothing);

    // And the empty tab shows it again.
    panel.activate(const RightPanelTab.files());
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_tree_pane')), findsOneWidget);

    // A direct file open from the conversation keeps the owner's choice.
    panel.openFile('b.dart');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_tree_pane')), findsNothing);
  });

  testWidgets('tree width drags to the 140 minimum and never below it', (tester) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
      const WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a.dart', relativePath: 'a.dart', isDirectory: false),
    ]);
    await pumpTab(tester);
    expect(panel.treeWidth, 180);

    await tester.drag(find.byKey(const Key('right_panel_tree_resize_handle')), const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(panel.treeWidth, 140);
    expect(tester.getSize(find.byKey(const Key('right_panel_tree_pane'))).width, 140);
  });

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    testWidgets('empty hint keeps a readable width at both ends of the divider (${locale.languageCode})', (
      tester,
    ) async {
      transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
        const WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a.dart', relativePath: 'a.dart', isDirectory: false),
      ]);
      await pumpTab(tester, locale: locale);
      final l10n = AppLocalizations.of(tester.element(find.byType(FilesTab)))!;
      expect(find.text(l10n.rightPanelFilesSelectFileHint), findsOneWidget);

      // Tree dragged to its widest: the empty file pane keeps the file minimum.
      panel.setTreeWidth(100000);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(const Key('right_panel_file_pane'))).width,
        greaterThanOrEqualTo(200),
        reason: 'the hint is never squeezed into a vertical strip',
      );
      expect(tester.getSize(find.byKey(const Key('right_panel_files_hint'))).width, greaterThan(100));

      // Tree at its narrowest: the hint plainly keeps its width too.
      panel.setTreeWidth(140);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byKey(const Key('right_panel_file_pane'))).width, greaterThanOrEqualTo(200));
      expect(tester.getSize(find.byKey(const Key('right_panel_tree_pane'))).width, 140);
    });
  }

  testWidgets('narrow panel is single column tree-first until a file opens over it, and back returns', (tester) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
      const WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a.dart', relativePath: 'a.dart', isDirectory: false),
    ]);
    await pumpTab(tester, size: const Size(359, 600));
    final l10n = AppLocalizations.of(tester.element(find.byType(FilesTab)))!;
    expect(find.byKey(const Key('right_panel_files_tree_pane')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_file_pane')), findsNothing);
    expect(find.byKey(const Key('right_panel_files_search_field')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_files_empty_pane')), findsNothing);
    expect(find.text(l10n.rightPanelFilesSelectFileHint), findsNothing);

    await tester.tap(find.text('a.dart'));
    await tester.pumpAndSettle();
    expect(find.byType(FileViewerTab), findsOneWidget);
    expect(find.byKey(const Key('right_panel_files_tree_pane')), findsNothing);
    expect(panel.tabs, [RightPanelTab.file('a.dart')]);

    await tester.tap(find.byKey(const Key('right_panel_files_back_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_files_tree_pane')), findsOneWidget);
    expect(find.byType(FileViewerTab), findsNothing);
    expect(panel.tabs, [RightPanelTab.file('a.dart')], reason: 'returning to the tree keeps the file in the tab');
  });

  testWidgets('phone sheet is tree-first, opens a file over the tree, and back returns to the tree', (tester) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
      const WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a.dart', relativePath: 'a.dart', isDirectory: false),
    ]);
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => FilesTab(
          treeController: controller,
          fileStore: fileStore,
          panel: panel,
          device: device,
          sessionId: 's1',
          workspaceId: 'ws-1',
          tab: tab,
        ),
        label: (context, tab) => tab.filePath ?? 'Files',
      );
    panel.open(const RightPanelTab.files());

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: RightPanelSheetHost(
          controller: panel,
          registry: registry,
          enabled: true,
          child: const Scaffold(body: SizedBox.shrink()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('right_panel_files_tree_pane')), findsOneWidget);
    expect(find.text('a.dart'), findsOneWidget);
    await tester.tap(find.text('a.dart'));
    await tester.pumpAndSettle();
    expect(find.byType(FileViewerTab), findsOneWidget);
    expect(find.byKey(const Key('right_panel_files_tree_pane')), findsNothing);

    await tester.tap(find.byKey(const Key('right_panel_files_back_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_files_tree_pane')), findsOneWidget);
    expect(find.byType(FileViewerTab), findsNothing);
    expect(panel.tabs, [RightPanelTab.file('a.dart')]);
  });

  testWidgets('file tap in the sheet replaces the open file in the same Files tab and preserves tree scroll', (
    tester,
  ) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async {
      if (path == '/repo/dir') {
        return snapshot('/repo/dir', [
          for (var i = 0; i < 30; i++)
            WorkspaceTreeEntry(
              name: 'file_$i.dart',
              path: '/repo/dir/file_$i.dart',
              relativePath: 'dir/file_$i.dart',
              isDirectory: false,
              size: 100 + i,
            ),
        ]);
      }
      return snapshot('/repo', [
        const WorkspaceTreeEntry(name: 'dir', path: '/repo/dir', relativePath: 'dir', isDirectory: true),
        const WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a.dart', relativePath: 'a.dart', isDirectory: false),
      ]);
    };
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => FilesTab(
          treeController: controller,
          fileStore: fileStore,
          panel: panel,
          device: device,
          sessionId: 's1',
          workspaceId: 'ws-1',
          tab: tab,
        ),
        label: (context, tab) => tab.filePath ?? 'Files',
      );
    panel.open(const RightPanelTab.files());

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: RightPanelSheetHost(
          controller: panel,
          registry: registry,
          enabled: true,
          child: const Scaffold(body: SizedBox.shrink()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('dir'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -320));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -240));
    await tester.pumpAndSettle();
    final savedScroll = controller.scrollOffset;
    expect(savedScroll, greaterThan(0));

    final listRect = tester.getRect(find.byType(ListView));
    final visibleFileElement = find.textContaining('file_').evaluate().firstWhere((element) {
      final rect = tester.getRect(find.byElementPredicate((e) => e == element));
      return rect.top >= listRect.top && rect.bottom <= listRect.bottom;
    });
    final visibleFile = (visibleFileElement.widget as Text).data!;
    final expectedPath = 'dir/$visibleFile';
    await tester.tap(find.text(visibleFile));
    await tester.pumpAndSettle();
    expect(panel.tabs, [RightPanelTab.file(expectedPath)]);
    expect(find.byType(FileViewerTab), findsOneWidget);

    // Back to the tree keeps the same file tab; the tree state survives.
    await tester.tap(find.byKey(const Key('right_panel_files_back_btn')));
    await tester.pumpAndSettle();
    expect(controller.isExpanded('/repo/dir'), isTrue);
    expect(controller.scrollOffset, savedScroll);
    expect(panel.tabs, [RightPanelTab.file(expectedPath)]);

    panel.dismiss();
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(844, 390);
    panel.open(RightPanelTab.file(expectedPath));
    await tester.pumpAndSettle();
    expect(controller.isExpanded('/repo/dir'), isTrue);
    expect(transport.browseWorkspaceTreeRequests, hasLength(2), reason: 'no re-fetch on dismiss/rotate');
  });

  testWidgets('at 390x844 Arabic RTL sheet uses 48 px rows, mirrored chevrons, ellipsized names, and LTR paths', (
    tester,
  ) async {
    const longName = 'a_very_long_workspace_file_name_that_must_ellipsize_on_a_phone_screen.dart';
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo/arabic-check', [
      const WorkspaceTreeEntry(name: 'src', path: '/repo/arabic-check/src', relativePath: 'src', isDirectory: true),
      WorkspaceTreeEntry(
        name: longName,
        path: '/repo/arabic-check/$longName',
        relativePath: longName,
        isDirectory: false,
        size: 1200,
      ),
    ]);

    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => FilesTab(
          treeController: controller,
          fileStore: fileStore,
          panel: panel,
          device: device,
          sessionId: 's1',
          workspaceId: 'ws-1',
          tab: tab,
        ),
        label: (context, tab) => tab.filePath ?? 'Files',
      );
    panel.open(const RightPanelTab.files());

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: RightPanelSheetHost(
          controller: panel,
          registry: registry,
          enabled: true,
          child: const Scaffold(body: SizedBox.shrink()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(Directionality.of(tester.element(find.byKey(const Key('right_panel_sheet')))), TextDirection.rtl);
    expect(tester.getSize(find.byKey(const ValueKey('right_panel_tree_row_src'))).height, greaterThanOrEqualTo(48));
    expect(tester.getSize(find.byKey(const Key('right_panel_files_refresh_btn'))).height, greaterThanOrEqualTo(48));

    final nameText = tester.widget<Text>(find.text(longName));
    expect(nameText.overflow, TextOverflow.ellipsis);
    expect(nameText.maxLines, 1);
    expect(nameText.textDirection, TextDirection.ltr);
    expect(nameText.textAlign, TextAlign.right, reason: 'RTL names hug the mirrored chevron side');
    expect(find.text('/repo'), findsNothing, reason: 'no root-path row above the tree');

    final folderIcon = tester.widget<Icon>(
      find.descendant(of: find.byKey(const ValueKey('right_panel_tree_row_src')), matching: find.byType(Icon)),
    );
    expect(folderIcon.icon!.matchTextDirection, isTrue, reason: 'collapsed chevron points left in RTL');
    final flips = tester.widgetList<Transform>(
      find.descendant(of: find.byKey(const ValueKey('right_panel_tree_row_src')), matching: find.byType(Transform)),
    );
    expect(
      flips.where((t) => t.transform.storage[0] < 0).length,
      1,
      reason: 'the chevron is mirrored once by its own Icon, never flipped back',
    );
  });

  testWidgets('Markdown header switch changes the view, keeps the choice per tab, selects in both views', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final clipboard = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    const content = '# File title\n\nFirst paragraph beta words here.\n\nSecond paragraph gamma words here.\n';
    transport.workspaceFileReadResult = WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: 'docs/note.md',
      content: content,
      size: content.length,
      revision: 'r1',
    );
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
      const WorkspaceTreeEntry(
        name: 'note.md',
        path: '/repo/docs/note.md',
        relativePath: 'docs/note.md',
        isDirectory: false,
      ),
    ]);
    await pumpTab(tester, tab: RightPanelTab.file('docs/note.md'));

    expect(find.byType(MarkdownViewSwitch), findsOneWidget);
    expect(tester.getSize(find.byType(MarkdownViewSwitch)), const Size(52, 24));
    expect(tester.widget<IconButton>(find.byKey(const Key('view_mode_rendered_btn'))).tooltip, 'Rendered view');
    expect(tester.widget<IconButton>(find.byKey(const Key('view_mode_code_btn'))).tooltip, 'Code view');
    final switchRect = tester.getRect(find.byType(MarkdownViewSwitch));
    final copyRect = tester.getRect(find.byKey(const Key('right_panel_files_copy_path_btn')));
    expect(switchRect.right, closeTo(copyRect.left - 8, 0.5), reason: 'the switch sits right beside copy path');
    expect(find.byKey(const Key('right_panel_file_markdown')), findsOneWidget, reason: 'rendered is the default');

    // Rendered view: select-all copies text across paragraphs.
    final area = find.ancestor(of: find.byType(AppMarkdownRenderer), matching: find.byType(SelectionArea));
    tester.state<SelectionAreaState>(area).selectableRegion.selectAll();
    await tester.pump();
    final copy = tester
        .state<SelectionAreaState>(area)
        .selectableRegion
        .contextMenuButtonItems
        .firstWhere((item) => item.type == ContextMenuButtonType.copy);
    copy.onPressed!();
    await tester.pump();
    await tester.pump();
    expect(clipboard.single, 'File titleFirst paragraph beta words here.Second paragraph gamma words here.');

    await tester.tap(find.byKey(const Key('view_mode_code_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_file_markdown')), findsNothing);
    expect(find.byKey(const Key('right_panel_file_code')), findsOneWidget);

    // Code view: the same selectable source view other text files use.
    final editable = find.descendant(of: find.byType(CodeContentView), matching: find.byType(EditableText));
    final editableState = tester.state<EditableTextState>(editable);
    editableState.selectAll(SelectionChangedCause.keyboard);
    editableState.copySelection(SelectionChangedCause.keyboard);
    await tester.pump();
    expect(clipboard.last, content, reason: 'exact source text, line breaks kept, gutter numbers absent');

    // The choice survives leaving and returning to the still-open tab.
    panel.activate(const RightPanelTab.files());
    await tester.pumpAndSettle();
    panel.activate(RightPanelTab.file('docs/note.md'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_file_code')), findsOneWidget);

    await tester.tap(find.byKey(const Key('view_mode_rendered_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_file_markdown')), findsOneWidget);

    // Non-Markdown files get no switch.
    panel.open(RightPanelTab.file('lib/a.dart'));
    await tester.pumpAndSettle();
    expect(find.byType(MarkdownViewSwitch), findsNothing);
    expect(find.byKey(const Key('right_panel_file_code')), findsOneWidget);
  });

  testWidgets('Markdown switch fits a 309 px Arabic panel, mirrors segments, never mirrors code icon', (tester) async {
    transport.workspaceFileReadResult = const WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: 'docs/note.md',
      content: '# Title\n\nBody text here.\n',
      size: 24,
      revision: 'r1',
    );
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
      const WorkspaceTreeEntry(
        name: 'note.md',
        path: '/repo/docs/note.md',
        relativePath: 'docs/note.md',
        isDirectory: false,
      ),
    ]);
    await pumpTab(
      tester,
      locale: const Locale('ar'),
      size: const Size(309, 600),
      tab: RightPanelTab.file('docs/note.md'),
    );

    expect(tester.takeException(), isNull, reason: 'no overflow at 309 px');
    expect(find.byType(MarkdownViewSwitch), findsOneWidget);
    expect(tester.getSize(find.byType(MarkdownViewSwitch)), const Size(52, 24));
    expect(find.byKey(const Key('right_panel_file_markdown')), findsOneWidget);
    expect(tester.widget<IconButton>(find.byKey(const Key('view_mode_rendered_btn'))).tooltip, 'العرض المنسق');
    expect(tester.widget<IconButton>(find.byKey(const Key('view_mode_code_btn'))).tooltip, 'عرض الكود');

    // RTL mirrors the segment order (eye first at the start/right) ...
    final renderedCenter = tester.getCenter(find.byKey(const Key('view_mode_rendered_btn')));
    final codeCenter = tester.getCenter(find.byKey(const Key('view_mode_code_btn')));
    expect(renderedCenter.dx, greaterThan(codeCenter.dx));
    // ... but the code glyph itself is forced LTR, never mirrored.
    final codeIcon = tester.widget<Icon>(
      find.descendant(of: find.byKey(const Key('view_mode_code_btn')), matching: find.byType(Icon)),
    );
    expect(codeIcon.textDirection, TextDirection.ltr);

    // Keyboard focus activates the switch.
    Focus.of(
      tester.element(
        find.descendant(of: find.byKey(const Key('view_mode_code_btn')), matching: find.byType(Icon)),
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_file_code')), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'no overflow after switching at 309 px');
  });
}
