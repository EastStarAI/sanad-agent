import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/files_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_app_bar_action.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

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
  late FilesTreeController controller;

  setUp(() {
    transport = FakeConversationRepository();
    repository = ConversationCacheRepository(cache: ConversationCacheStore(), transport: transport);
    controller = FilesTreeController(repository: repository);
  });

  tearDown(() => controller.dispose());

  Future<void> pumpTab(
    WidgetTester tester, {
    String? workspaceId = 'ws-1',
    DeviceConfig? activeDevice,
    ValueChanged<String>? onOpenFile,
    Locale locale = const Locale('en'),
    Size size = const Size(380, 600),
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: FilesTab(
            controller: controller,
            device: activeDevice ?? device,
            workspaceId: workspaceId,
            onOpenFile: onOpenFile ?? (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('renders directories and files with size/mtime and lazy-loads expanded folders scoped', (tester) async {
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
    expect(find.textContaining('2.0 KB'), findsOneWidget);
    expect(find.text('main.dart'), findsNothing);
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
        const WorkspaceTreeEntry(name: 'old.dart', path: '/repo/old.dart', relativePath: 'old.dart', isDirectory: false),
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
        const WorkspaceTreeEntry(name: 'child.dart', path: '/repo/dir/child.dart', relativePath: 'dir/child.dart', isDirectory: false),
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

  testWidgets('the app bar action opens Files beside Details with Details active', (tester) async {
    final panel = RightPanelController();
    addTearDown(panel.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: RightPanelAppBarAction(controller: panel)),
      ),
    );
    await tester.tap(find.byKey(const Key('right_panel_open_btn')));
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

  testWidgets('file tap opens one tab, second tap activates, dismiss/rotate keep expansion and scroll', (tester) async {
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

    final panel = RightPanelController();
    addTearDown(panel.dispose);
    final opened = <String>[];
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => FilesTab(
          controller: controller,
          device: device,
          workspaceId: 'ws-1',
          onOpenFile: (path) {
            opened.add(path);
            panel.open(RightPanelTab.file(path));
          },
        ),
        label: (context, tab) => 'Files',
      )
      ..register(
        RightPanelTabKind.file,
        builder: (context, tab) => Text('viewer ${tab.id}'),
        label: (context, tab) => tab.id,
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
    expect(opened, isEmpty, reason: 'directory tap never opens a file tab');

    await tester.drag(find.byType(ListView), const Offset(0, -320));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -240));
    await tester.pumpAndSettle();
    final savedScroll = controller.scrollOffset;
    expect(savedScroll, greaterThan(0));

    panel.dismiss();
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(844, 390);
    panel.open(const RightPanelTab.files());
    await tester.pumpAndSettle();

    expect(controller.isExpanded('/repo/dir'), isTrue);
    expect(controller.scrollOffset, savedScroll);
    expect(tester.widget<ListView>(find.byType(ListView)).controller!.offset, savedScroll);
    expect(transport.browseWorkspaceTreeRequests, hasLength(2), reason: 'no re-fetch on dismiss/rotate');

    final listRect = tester.getRect(find.byType(ListView));
    final visibleFileFinder = find.textContaining('file_').evaluate().firstWhere((element) {
      final rect = tester.getRect(find.byElementPredicate((e) => e == element));
      return rect.top >= listRect.top && rect.bottom <= listRect.bottom;
    });
    final visibleFile = (visibleFileFinder.widget as Text).data!;
    final expectedPath = 'dir/$visibleFile';
    await tester.tap(find.text(visibleFile));
    await tester.pumpAndSettle();
    expect(opened, [expectedPath]);
    expect(panel.tabs.where((t) => t.kind == RightPanelTabKind.file), hasLength(1));
    expect(panel.activeTab, RightPanelTab.file(expectedPath));

    panel.activate(const RightPanelTab.files());
    await tester.pumpAndSettle();
    await tester.tap(find.text(visibleFile));
    await tester.pumpAndSettle();
    expect(panel.tabs.where((t) => t.kind == RightPanelTabKind.file), hasLength(1));
    expect(panel.activeTab, RightPanelTab.file(expectedPath));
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

    final panel = RightPanelController()..open(const RightPanelTab.files());
    addTearDown(panel.dispose);
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => FilesTab(
          controller: controller,
          device: device,
          workspaceId: 'ws-1',
          onOpenFile: (_) {},
        ),
        label: (context, tab) => AppLocalizations.of(context)!.rightPanelFilesTabTitle,
      );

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
    expect(tester.widget<Text>(find.text('/repo')).textDirection, TextDirection.ltr);

    final flips = tester.widgetList<Transform>(
      find.descendant(of: find.byKey(const ValueKey('right_panel_tree_row_src')), matching: find.byType(Transform)),
    );
    expect(flips.any((t) => t.transform.storage[0] < 0), isTrue, reason: 'collapsed chevron mirrors in RTL');
  });
}
