import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/files_tab.dart';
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
}
