import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_source.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/file_viewer_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/files_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_widths.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_files_header.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_resize_handle.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_host.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../../helpers/fake_conversation_repository.dart';

List<String> _recordClipboard(WidgetTester tester) {
  final messenger = tester.binding.defaultBinaryMessenger;
  final clipboard = <String>[];
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      clipboard.add((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return clipboard;
}

void main() {
  final device = DeviceConfig(id: 'd1', name: 'MacBook', isOnline: true);
  final modified = DateTime.utc(2026, 6, 15, 10, 30);
  const locales = <(Locale, bool)>[
    (Locale('en'), false),
    (Locale('ar'), true),
  ];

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
      path: 'lib/a.dart',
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
    Locale locale = const Locale('en'),
    Size size = const Size(800, 600),
    bool openPanel = true,
    RightPanelTab tab = const RightPanelTab.files(),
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
                device: device,
                sessionId: 's1',
                workspaceId: 'ws-1',
                tab: filesTab,
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpSheet(WidgetTester tester, {required Locale locale}) async {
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
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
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
  }

  Future<void> pumpDockedHost(WidgetTester tester, {required Locale locale}) async {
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
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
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
  }

  for (final (locale, isRtl) in locales) {
    testWidgets('blocking 1 ${locale.languageCode}: one shared header bar above both columns with LTR path', (
      tester,
    ) async {
      transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', const []);
      const path = 'backend/scripts/test_redis_listen.py';
      panel.open(RightPanelTab.file(path));
      await pumpTab(tester, locale: locale, openPanel: false);

      final headerRect = tester.getRect(find.byKey(const Key('right_panel_files_header_bar')));
      final fileRect = tester.getRect(find.byKey(const Key('right_panel_file_pane')));
      final treeRect = tester.getRect(find.byKey(const Key('right_panel_tree_pane')));
      expect(headerRect.left, lessThanOrEqualTo(fileRect.left < treeRect.left ? fileRect.left : treeRect.left));
      expect(headerRect.right, greaterThanOrEqualTo(fileRect.right > treeRect.right ? fileRect.right : treeRect.right));
      expect(headerRect.bottom, lessThanOrEqualTo(fileRect.top + 0.01));
      expect(fileRect.top, closeTo(treeRect.top, 0.01), reason: 'both columns start under the one bar');

      final folders = tester.widget<Text>(find.byKey(const Key('right_panel_files_header_folders')));
      final name = tester.widget<Text>(find.byKey(const Key('right_panel_files_header_name')));
      expect(folders.data, 'backend / scripts / ');
      expect(name.data, 'test_redis_listen.py');
      expect(folders.textDirection, TextDirection.ltr);
      expect(name.textDirection, TextDirection.ltr);
      final scheme = Theme.of(tester.element(find.byType(FilesTab))).colorScheme;
      expect(name.style!.color, scheme.onSurface);
      expect(folders.style!.color!.a, lessThan(name.style!.color!.a), reason: 'folders are dimmer than the file');
      expect(folders.maxLines, 1);
      expect(name.maxLines, 1);

      final pathRect = tester.getRect(find.byKey(const Key('right_panel_files_header_path')));
      final copyRect = tester.getRect(find.byKey(const Key('right_panel_files_copy_path_btn')));
      if (isRtl) {
        expect(pathRect.right, lessThanOrEqualTo(headerRect.right));
        expect(pathRect.left, greaterThanOrEqualTo(copyRect.right), reason: 'path is at the logical start');
      } else {
        expect(pathRect.left, greaterThanOrEqualTo(headerRect.left));
        expect(pathRect.right, lessThanOrEqualTo(copyRect.left), reason: 'path is at the logical start');
      }

      const longPath =
          'very_long_workspace_folder_name_that_must_truncate_before_the_file_name/file.py';
      for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: direction,
              child: Scaffold(
                body: Center(
                  child: SizedBox(width: 180, child: FilesHeaderPath(path: longPath)),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final folderParagraph = tester.renderObject<RenderParagraph>(
          find.byKey(const Key('right_panel_files_header_folders')),
        );
        final nameParagraph = tester.renderObject<RenderParagraph>(
          find.byKey(const Key('right_panel_files_header_name')),
        );
        expect(folderParagraph.didExceedMaxLines, isTrue, reason: 'folders yield first');
        expect(nameParagraph.didExceedMaxLines, isFalse, reason: 'the file name stays readable');
        expect(folderParagraph.textDirection, TextDirection.ltr);
        expect(nameParagraph.textDirection, TextDirection.ltr);
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: FilesHeaderPath(path: 'lib/\u202Egnp.exe\u0007.txt'),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        (tester.widget<Text>(find.byKey(const Key('right_panel_files_header_folders'))).data),
        'lib / ',
      );
      expect(
        tester.widget<Text>(find.byKey(const Key('right_panel_files_header_name'))).data,
        'gnp.exe.txt',
      );
    });

    testWidgets('blocking 2 ${locale.languageCode}: bar-end controls, copy, collapse, toggle, refresh and tooltips', (
      tester,
    ) async {
      final clipboard = _recordClipboard(tester);
      transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async {
        if (path == null) {
          return snapshot('/repo', [
            const WorkspaceTreeEntry(name: 'lib', path: '/repo/lib', relativePath: 'lib', isDirectory: true),
            const WorkspaceTreeEntry(
              name: 'README.md',
              path: '/repo/README.md',
              relativePath: 'README.md',
              isDirectory: false,
            ),
          ]);
        }
        if (path == '/repo/lib') {
          return snapshot('/repo/lib', [
            WorkspaceTreeEntry(
              name: 'main.dart',
              path: '/repo/lib/main.dart',
              relativePath: 'lib/main.dart',
              isDirectory: false,
              size: 512,
              modifiedAt: modified,
            ),
          ]);
        }
        throw StateError('Unexpected path: $path');
      };

      panel.open(const RightPanelTab.files());
      await pumpTab(tester, locale: locale);
      final screen = tester.element(find.byType(FilesTab));
      final l10n = AppLocalizations.of(screen)!;
      final scheme = Theme.of(screen).colorScheme;
      IconButton button(Key key) => tester.widget<IconButton>(find.byKey(key));

      const copyKey = Key('right_panel_files_copy_path_btn');
      const dividerKey = Key('right_panel_files_header_divider');
      const collapseKey = Key('right_panel_files_collapse_all_btn');
      const toggleKey = Key('right_panel_files_tree_toggle_btn');
      const refreshKey = Key('right_panel_files_refresh_btn');

      expect(button(copyKey).onPressed, isNull, reason: 'copy is disabled when no file is open');
      expect(button(collapseKey).onPressed, isNull, reason: 'nothing is open to collapse');
      expect(button(copyKey).tooltip, l10n.rightPanelFilesCopyPathTooltip);
      expect(button(collapseKey).tooltip, l10n.rightPanelFilesCollapseAllTooltip);
      expect(button(toggleKey).tooltip, l10n.rightPanelFilesHideTreeTooltip);
      expect(button(refreshKey).tooltip, l10n.rightPanelFilesRefreshTooltip);
      expect(
        button(toggleKey).style?.backgroundColor?.resolve(const <WidgetState>{}),
        scheme.surfaceContainerHighest,
        reason: 'the tree toggle is filled while the tree is shown',
      );

      final headerRect = tester.getRect(find.byKey(const Key('right_panel_files_header_bar')));
      final copyRect = tester.getRect(find.byKey(copyKey));
      final dividerRect = tester.getRect(find.byKey(dividerKey));
      final collapseRect = tester.getRect(find.byKey(collapseKey));
      final toggleRect = tester.getRect(find.byKey(toggleKey));
      final refreshRect = tester.getRect(find.byKey(refreshKey));
      final ordered = [copyRect, dividerRect, collapseRect, toggleRect, refreshRect];
      for (var i = 0; i < ordered.length; i++) {
        expect(ordered[i].left, greaterThanOrEqualTo(headerRect.left));
        expect(ordered[i].right, lessThanOrEqualTo(headerRect.right));
        if (i > 0) {
          if (isRtl) {
            expect(ordered[i].right, lessThanOrEqualTo(ordered[i - 1].left));
          } else {
            expect(ordered[i].left, greaterThanOrEqualTo(ordered[i - 1].right));
          }
        }
      }
      expect(dividerRect.width, 1, reason: 'a thin divider');

      panel.open(RightPanelTab.file('lib/a.dart'));
      await tester.pumpAndSettle();
      expect(button(copyKey).onPressed, isNotNull);
      expect(tester.widget<Text>(find.byKey(const Key('right_panel_files_header_name'))).data, 'a.dart');

      await tester.tap(find.byKey(copyKey));
      await tester.pump();
      expect(clipboard, ['lib/a.dart']);
      expect(button(copyKey).tooltip, l10n.copied);
      await tester.pump(const Duration(seconds: 3));
      expect(button(copyKey).tooltip, l10n.rightPanelFilesCopyPathTooltip);

      await tester.tap(find.text('lib'));
      await tester.pumpAndSettle();
      expect(controller.isExpanded('/repo/lib'), isTrue);
      expect(button(collapseKey).onPressed, isNotNull);

      await tester.enterText(find.byKey(const Key('right_panel_files_search_field')), 'main');
      await tester.pump();
      await tester.tap(find.byKey(collapseKey));
      await tester.pumpAndSettle();
      expect(controller.isExpanded('/repo/lib'), isFalse);
      expect(button(collapseKey).onPressed, isNull);
      expect(
        tester.widget<TextField>(find.byKey(const Key('right_panel_files_search_field'))).controller!.text,
        'main',
        reason: 'collapse all keeps the search text',
      );
      await tester.enterText(find.byKey(const Key('right_panel_files_search_field')), '');
      await tester.pump();
      expect(find.text('main.dart'), findsNothing);

      final treeRequests = transport.browseWorkspaceTreeRequests.length;
      final fileReads = transport.workspaceFileReadRequests.length;
      await tester.tap(find.byKey(refreshKey));
      await tester.pumpAndSettle();
      expect(transport.browseWorkspaceTreeRequests.length, treeRequests + 1);
      expect(transport.workspaceFileReadRequests.length, fileReads + 1);

      await tester.tap(find.byKey(toggleKey));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('right_panel_tree_pane')), findsNothing);
      expect(button(toggleKey).tooltip, l10n.rightPanelFilesShowTreeTooltip);
      expect(button(toggleKey).style?.backgroundColor?.resolve(const <WidgetState>{}), Colors.transparent);
      await tester.tap(find.byKey(toggleKey));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('right_panel_tree_pane')), findsOneWidget);
      expect(button(toggleKey).tooltip, l10n.rightPanelFilesHideTreeTooltip);

      await tester.pump(ToastUtils.defaultDuration);
      await tester.pumpAndSettle();
    });

    testWidgets('blocking 3 ${locale.languageCode}: tree toggle lives at the bar end, never in file header or empty strip', (
      tester,
    ) async {
      transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
        const WorkspaceTreeEntry(name: 'lib', path: '/repo/lib', relativePath: 'lib', isDirectory: true),
        const WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a.dart', relativePath: 'a.dart', isDirectory: false),
      ]);
      panel.open(const RightPanelTab.files());
      await pumpTab(tester, locale: locale);
      const toggleKey = Key('right_panel_files_tree_toggle_btn');
      final headerRect = tester.getRect(find.byKey(const Key('right_panel_files_header_bar')));
      final emptyRect = tester.getRect(find.byKey(const Key('right_panel_files_empty_pane')));
      expect(find.byKey(toggleKey), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const Key('right_panel_files_empty_pane')), matching: find.byKey(toggleKey)),
        findsNothing,
      );
      expect(emptyRect.top, greaterThanOrEqualTo(headerRect.bottom - 0.01));
      expect(tester.getRect(find.byKey(toggleKey)).top, greaterThanOrEqualTo(headerRect.top));

      await tester.tap(find.byKey(const ValueKey('right_panel_tree_row_a.dart')));
      await tester.pumpAndSettle();
      expect(find.byType(FileViewerTab), findsOneWidget);
      expect(find.byKey(toggleKey), findsOneWidget, reason: 'the shared bar keeps the tree toggle');
      expect(
        find.descendant(of: find.byType(FileViewerTab), matching: find.byKey(toggleKey)),
        findsNothing,
        reason: 'the viewer has no toggle of its own',
      );

      panel.setCompactFileOpen(false);
      panel.open(const RightPanelTab.files());
      await tester.pumpAndSettle();
      await pumpSheet(tester, locale: locale);
      final l10n = AppLocalizations.of(tester.element(find.byKey(const Key('right_panel_sheet'))))!;
      const collapseKey = Key('right_panel_files_collapse_all_btn');
      const refreshKey = Key('right_panel_files_refresh_btn');
      const copyKey = Key('right_panel_files_copy_path_btn');
      const backKey = Key('right_panel_files_back_btn');
      expect(find.byKey(collapseKey), findsOneWidget);
      expect(find.byKey(refreshKey), findsOneWidget);
      expect(find.byKey(copyKey), findsNothing);
      expect(find.byKey(toggleKey), findsNothing);
      expect(find.byKey(backKey), findsNothing);
      for (final key in [collapseKey, refreshKey]) {
        final size = tester.getSize(find.byKey(key));
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));
      }
      expect(tester.getSize(find.byKey(const Key('right_panel_files_header_bar'))).height, greaterThanOrEqualTo(48));

      await tester.tap(find.byKey(const ValueKey('right_panel_tree_row_a.dart')));
      await tester.pumpAndSettle();
      expect(find.byType(FileViewerTab), findsOneWidget);
      expect(find.byKey(backKey), findsOneWidget);
      expect(find.byKey(copyKey), findsOneWidget);
      expect(find.byKey(refreshKey), findsOneWidget);
      expect(find.byKey(collapseKey), findsNothing);
      expect(find.byKey(toggleKey), findsNothing);
      for (final key in [backKey, copyKey, refreshKey]) {
        final size = tester.getSize(find.byKey(key));
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));
      }
      expect(
        tester.widget<Text>(find.byKey(const Key('right_panel_files_header_name'))).textDirection,
        TextDirection.ltr,
      );
      final backRect = tester.getRect(find.byKey(backKey));
      final copyRect = tester.getRect(find.byKey(copyKey));
      if (isRtl) {
        expect(backRect.center.dx, greaterThan(copyRect.center.dx), reason: 'back sits at the logical start');
      } else {
        expect(backRect.center.dx, lessThan(copyRect.center.dx), reason: 'back sits at the logical start');
      }
      final backButton = tester.widget<IconButton>(find.byKey(backKey));
      expect(backButton.tooltip, l10n.rightPanelFilesBackToTreeTooltip);
      expect(tester.widget<IconButton>(find.byKey(copyKey)).tooltip, l10n.rightPanelFilesCopyPathTooltip);
      expect(tester.widget<IconButton>(find.byKey(refreshKey)).tooltip, l10n.rightPanelFilesRefreshTooltip);

      await tester.tap(find.byKey(backKey));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('right_panel_files_tree_pane')), findsOneWidget);
      expect(find.byKey(collapseKey), findsOneWidget);
      expect(find.byKey(refreshKey), findsOneWidget);
    });

    testWidgets('blocking 4 ${locale.languageCode}: one close X stays on the tab strip, never in the file header', (
      tester,
    ) async {
      transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', const []);
      panel.open(RightPanelTab.file('lib/a.dart'));
      await pumpDockedHost(tester, locale: locale);
      final l10n = AppLocalizations.of(tester.element(find.byType(FilesTab)))!;

      expect(find.byKey(const Key('right_panel_file_close_btn')), findsNothing);
      expect(find.byKey(const Key('right_panel_file_header_path')), findsNothing);
      expect(
        find.descendant(of: find.byType(FileViewerTab), matching: find.byTooltip(l10n.rightPanelCloseTabTooltip)),
        findsNothing,
        reason: 'the viewer carries no second close X',
      );
      expect(find.byKey(const Key('right_panel_tab_close_lib/a.dart')), findsOneWidget);
      expect(find.byTooltip(l10n.rightPanelCloseTabTooltip), findsOneWidget);
    });

    testWidgets('blocking 5 ${locale.languageCode}: search first, rounded filled field, no root row, clean folder/file rows', (
      tester,
    ) async {
      transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
        const WorkspaceTreeEntry(name: 'lib', path: '/repo/lib', relativePath: 'lib', isDirectory: true),
        const WorkspaceTreeEntry(name: 'README.md', path: '/repo/README.md', relativePath: 'README.md', isDirectory: false),
      ]);
      panel.open(const RightPanelTab.files());
      await pumpTab(tester, locale: locale);
      final screen = tester.element(find.byType(FilesTab));
      final l10n = AppLocalizations.of(screen)!;
      final scheme = Theme.of(screen).colorScheme;
      const searchKey = Key('right_panel_files_search_field');
      final searchRect = tester.getRect(find.byKey(searchKey));
      final treeRect = tester.getRect(find.byKey(const Key('right_panel_files_tree_pane')));
      final folderRow = find.byKey(const ValueKey('right_panel_tree_row_lib'));
      expect(searchRect.top, greaterThanOrEqualTo(treeRect.top));
      expect(searchRect.bottom, lessThanOrEqualTo(tester.getRect(folderRow).top));
      expect(find.text('/repo'), findsNothing, reason: 'no root-path row stands above the tree');
      expect(find.byKey(const Key('right_panel_files_header_path')), findsNothing);

      final field = tester.widget<TextField>(find.byKey(searchKey));
      final decoration = field.decoration!;
      final bodySmall = Theme.of(screen).textTheme.bodySmall;
        expect(
          decoration.hintStyle,
          TextStyle(fontSize: bodySmall?.fontSize),
          reason: 'only the hint size changes; Material still owns its color',
        );
        expect(field.style, isNull, reason: 'typed input keeps its previous style');
        expect(decoration.filled, isTrue, reason: 'the search field is filled');
      expect(decoration.fillColor, scheme.onSurface.withValues(alpha: 0.06));
      expect(decoration.hintText, l10n.rightPanelFilesSearchHint);
      expect(decoration.hintText, isNot(contains('?')));
      expect(decoration.hintText, isNot(contains('؟')));
      expect(decoration.prefixIcon, isA<Icon>());
      final border = decoration.border! as OutlineInputBorder;
      expect(border.borderRadius, BorderRadius.circular(10), reason: 'rounded search box');
      expect(border.borderSide, BorderSide.none);
      expect(decoration.enabledBorder, border);
      expect(decoration.focusedBorder, border);

      expect(find.descendant(of: folderRow, matching: find.byType(Icon)), findsOneWidget);
      expect(find.descendant(of: folderRow, matching: find.byType(FileExtensionIcon)), findsNothing);
      expect(find.descendant(of: folderRow, matching: find.text('lib')), findsOneWidget);
      final folderIcon = tester.widget<Icon>(find.descendant(of: folderRow, matching: find.byType(Icon)));
      expect(folderIcon.icon, Symbols.chevron_right);
      expect(
        folderIcon.icon!.matchTextDirection,
        isTrue,
        reason: 'the chevron mirrors itself in RTL and must not be flipped a second time',
      );
      final flips = tester.widgetList<Transform>(
        find.descendant(of: folderRow, matching: find.byType(Transform)),
      );
      expect(
        flips.where((transform) => transform.transform.storage[0] < 0).length,
        isRtl ? 1 : 0,
        reason: 'only the icon\'s own RTL mirror, never a second flip back to the right',
      );

      final fileRow = find.byKey(const ValueKey('right_panel_tree_row_README.md'));
      expect(find.descendant(of: fileRow, matching: find.byType(FileExtensionIcon)), findsOneWidget);
      expect(find.descendant(of: fileRow, matching: find.text('README.md')), findsOneWidget);
      expect(find.descendant(of: fileRow, matching: find.byType(Icon)), findsNothing);
    });
  }

  testWidgets('RTL rows keep the name beside its icon in the tree and in search results', (tester) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
      const WorkspaceTreeEntry(name: 'lib', path: '/repo/lib', relativePath: 'lib', isDirectory: true),
      const WorkspaceTreeEntry(name: 'README.md', path: '/repo/README.md', relativePath: 'README.md', isDirectory: false),
    ]);
    panel.open(const RightPanelTab.files());
    await pumpTab(tester, locale: const Locale('ar'));

    double gapFor(Key rowKey, Finder iconFinder, String label) {
      final row = find.byKey(rowKey);
      final iconRect = tester.getRect(find.descendant(of: row, matching: iconFinder));
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: row, matching: find.text(label)),
      );
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: label.length),
      );
      final glyphRight = boxes.map((box) => box.right).reduce(math.max);
      final nameRight = paragraph.localToGlobal(Offset(glyphRight, 0)).dx;
      expect(iconRect.left, greaterThanOrEqualTo(nameRight), reason: 'icon sits at the RTL start');
      return iconRect.left - nameRight;
    }

    const folderKey = ValueKey('right_panel_tree_row_lib');
    final treeFolderGap = gapFor(folderKey, find.byType(Icon), 'lib');
    expect(treeFolderGap, inInclusiveRange(4, 16), reason: 'tree folder name starts beside its chevron');
    final treeFileGap = gapFor(
      const ValueKey('right_panel_tree_row_README.md'),
      find.byType(FileExtensionIcon),
      'README.md',
    );
    expect(treeFileGap, inInclusiveRange(4, 16), reason: 'tree file name starts beside its type icon');

    await tester.enterText(find.byKey(const Key('right_panel_files_search_field')), 'lib');
    await tester.pumpAndSettle();
    expect(find.text('README.md'), findsNothing);
    final searchFolderGap = gapFor(folderKey, find.byType(Icon), 'lib');
    expect(searchFolderGap, inInclusiveRange(4, 16), reason: 'search result folder stays beside its chevron');

    await tester.enterText(find.byKey(const Key('right_panel_files_search_field')), 'README');
    await tester.pumpAndSettle();
    expect(find.text('lib'), findsNothing);
    final searchFileGap = gapFor(
      const ValueKey('right_panel_tree_row_README.md'),
      find.byType(FileExtensionIcon),
      'README.md',
    );
    expect(searchFileGap, inInclusiveRange(4, 16), reason: 'search result file stays beside its type icon');
  });

  testWidgets('a tree tap fronts the existing file tab instead of duplicating it', (tester) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', [
      const WorkspaceTreeEntry(name: 'a.dart', path: '/repo/a.dart', relativePath: 'a.dart', isDirectory: false),
      const WorkspaceTreeEntry(name: 'b.dart', path: '/repo/b.dart', relativePath: 'b.dart', isDirectory: false),
    ]);
    panel.open(const RightPanelTab.files());
    await pumpTab(tester);
    await tester.tap(find.text('a.dart'));
    await tester.pumpAndSettle();
    expect(panel.tabs, [RightPanelTab.file('a.dart')]);

    panel.openFile('b.dart');
    panel.open(const RightPanelTab.files());
    await tester.pumpAndSettle();
    expect(panel.tabs, [
      RightPanelTab.file('a.dart'),
      RightPanelTab.file('b.dart'),
      const RightPanelTab.files(),
    ]);
    expect(panel.activeTab, const RightPanelTab.files());

    await tester.tap(find.text('a.dart'));
    await tester.pumpAndSettle();
    expect(panel.tabs, [
      RightPanelTab.file('a.dart'),
      RightPanelTab.file('b.dart'),
      const RightPanelTab.files(),
    ], reason: 'no duplicate file tab is created');
    expect(panel.activeTab, RightPanelTab.file('a.dart'));
    expect(find.byType(FileViewerTab), findsOneWidget);
  });

  testWidgets('empty Files at the default dock width keeps the file side at its minimum', (tester) async {
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', const []);
    await pumpTab(tester, size: const Size(380, 600));
    expect(
      tester.getSize(find.byKey(const Key('right_panel_file_pane'))).width,
      RightPanelFileTreeWidths.fileMinimum,
      reason: 'the hint keeps its readable width even before a file opens',
    );
    expect(
      tester.getSize(find.byKey(const Key('right_panel_tree_pane'))).width,
      380 - RightPanelResizeHandle.width - RightPanelFileTreeWidths.fileMinimum,
    );
  });

  for (final (locale, rtl) in locales) {
    testWidgets('legacy tree width and divider drag preserve the file (${locale.languageCode})', (tester) async {
      transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => snapshot('/repo', const []);
      const tab = RightPanelTab.file('lib/a.dart');
      final pane = find.byKey(const Key('right_panel_file_pane'));
      final divider = find.byKey(const Key('right_panel_tree_resize_handle'));
      panel.setTreeWidth(790); // The previous maximum of an 800 px panel.
      await pumpTab(tester, locale: locale, tab: tab);
      expect(tester.getSize(pane).width, 200);
      expect(panel.treeWidth, 790, reason: 'layout clamps the effective width, not the stored preference');
      panel.setTreeWidth(180);
      await tester.pumpAndSettle();
      await tester.drag(divider, Offset(rtl ? 580 : -580, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(pane).width, 200);

      tester.view.physicalSize = const Size(340, 600);
      await tester.pumpAndSettle();
      expect(divider, findsNothing);
      expect(find.byType(FileViewerTab), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  // Card 515 p4 probe, kept as a guard: with an Arabic basename and a long
  // Arabic folder path, the name stays whole while free space remains and
  // only the folders truncate. (Not reproduced as a defect in a widget
  // test: ar/en transition widths were identical; see REPORT.md.)
  testWidgets('Arabic file name is not cut while space is free', (tester) async {
    const arBase = 'ملف-الاختبار-الطويل-جداا.dart';
    const arFolder = 'مجلد-طويل-جدا-للمشروع-العربي';
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 400, child: FilesHeaderPath(path: '$arFolder/$arBase')),
          ),
        ),
      ),
    );
    await tester.pump();
    final folderParagraph = tester.renderObject<RenderParagraph>(
      find.byKey(const Key('right_panel_files_header_folders')),
    );
    final nameParagraph = tester.renderObject<RenderParagraph>(
      find.byKey(const Key('right_panel_files_header_name')),
    );
    expect(nameParagraph.didExceedMaxLines, isFalse, reason: 'Arabic file name stays readable');
    expect(folderParagraph.didExceedMaxLines, isTrue, reason: 'folders yield first');
  });
}
