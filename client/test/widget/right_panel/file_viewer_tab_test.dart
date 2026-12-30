import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/driver/interaction_extensions.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/app_markdown_renderer.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_source.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/file_viewer_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/file_content_view.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_host.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_tab_strip.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/code_content_view.dart';

import '../../helpers/fake_conversation_repository.dart';

class _QueuedFileTransport extends FakeConversationRepository {
  Future<WorkspaceFileContent> Function(String path, int offset, String? expectedRevision)? onRead;

  @override
  Future<WorkspaceFileContent> readWorkspaceFile(
    DeviceConfig agent,
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  }) async {
    workspaceFileReadRequests.add({
      'device_id': agent.id,
      'session_id': sessionId,
      'workspace_id': workspaceId,
      'path': path,
      'offset': '$offset',
      'limit': limit?.toString(),
      'expected_revision': expectedRevision,
    });
    final handler = onRead;
    if (handler != null) return handler(path, offset, expectedRevision);
    return workspaceFileReadResult ?? WorkspaceFileContent.unsupported(path);
  }
}

void main() {
  final device = DeviceConfig(id: 'd1', name: 'MacBook', isOnline: true);

  late _QueuedFileTransport transport;
  late ConversationCacheRepository repository;
  late FileViewerStore store;

  setUp(() {
    transport = _QueuedFileTransport();
    repository = ConversationCacheRepository(cache: ConversationCacheStore(), transport: transport);
    store = FileViewerStore(source: WorkspaceFileContentSource(repository));
  });

  tearDown(() => store.dispose());

  Future<void> pumpViewer(
    WidgetTester tester, {
    required String path,
    String sessionId = 's1',
    String? workspaceId = 'ws-1',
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
          body: FileViewerTab(
            store: store,
            device: device,
            sessionId: sessionId,
            workspaceId: workspaceId,
            path: path,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  List<String> recordClipboard(WidgetTester tester) {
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

  Future<void> mouseDragSelectPath(WidgetTester tester, List<Offset> waypoints) async {
    final gesture = await tester.startGesture(waypoints.first, kind: PointerDeviceKind.mouse);
    for (var s = 0; s + 1 < waypoints.length; s++) {
      for (var i = 1; i <= 20; i++) {
        await gesture.moveTo(Offset.lerp(waypoints[s], waypoints[s + 1], i / 20)!);
        await tester.pump();
      }
    }
    await gesture.up();
    await tester.pump();
  }

  Future<void> copyFromSelectionArea(WidgetTester tester, Finder target) async {
    final area = find.ancestor(of: target, matching: find.byType(SelectionArea));
    expect(area, findsOneWidget, reason: 'file text sits in a SelectionArea like conversation Markdown');
    final state = tester.state<SelectionAreaState>(area);
    final copy = state.selectableRegion.contextMenuButtonItems.firstWhere(
      (item) => item.type == ContextMenuButtonType.copy,
    );
    expect(copy.onPressed, isNotNull, reason: 'the drag selection can be copied');
    copy.onPressed!();
    await tester.pump();
    await tester.pump();
  }

  testWidgets('small known-language file uses shared CodeContentView', (tester) async {
    transport.workspaceFileReadResult = const WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: 'lib/a.dart',
      content: 'void main() {}\n// ok',
      size: 20,
      revision: 'r1',
    );
    await pumpViewer(tester, path: 'lib/a.dart');
    await tester.pumpAndSettle();

    expect(find.byType(CodeContentView), findsOneWidget);
    expect(find.text('1\n2'), findsOneWidget);
    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.byKey(const Key('right_panel_file_header_path')), findsNothing);
    expect(find.byKey(const Key('right_panel_file_close_btn')), findsNothing);
    expect(find.byKey(const Key('right_panel_file_refresh_btn')), findsNothing);
    expect(find.byKey(const Key('right_panel_file_load_more_btn')), findsNothing);
    expect(find.byKey(const Key('right_panel_file_retry_btn')), findsNothing);
  });

  testWidgets('renders each non-text state without leaking other actions', (tester) async {
    final cases = <(WorkspaceFileContent, Key, bool)>[
      (
        const WorkspaceFileContent(state: WorkspaceFileReadState.content, path: 'empty.txt', content: '', size: 0),
        const Key('right_panel_file_empty'),
        false,
      ),
      (
        const WorkspaceFileContent(state: WorkspaceFileReadState.binary, path: 'logo.png', size: 2048),
        const Key('right_panel_file_binary'),
        false,
      ),
      (
        const WorkspaceFileContent(state: WorkspaceFileReadState.outsideWorkspace, path: '../x'),
        const Key('right_panel_file_outside_workspace'),
        false,
      ),
      (
        const WorkspaceFileContent(state: WorkspaceFileReadState.missing, path: 'gone.dart'),
        const Key('right_panel_file_missing'),
        false,
      ),
      (
        const WorkspaceFileContent(state: WorkspaceFileReadState.tooLarge, path: 'big.log'),
        const Key('right_panel_file_too_large'),
        false,
      ),
      (
        const WorkspaceFileContent.unsupported('a.dart'),
        const Key('right_panel_file_unsupported'),
        false,
      ),
      (
        const WorkspaceFileContent(state: WorkspaceFileReadState.refused, path: '.env', code: 'credential_file'),
        const Key('right_panel_file_refused'),
        false,
      ),
      (
        const WorkspaceFileContent(state: WorkspaceFileReadState.failed, path: 'err.dart'),
        const Key('right_panel_file_error'),
        true,
      ),
    ];

    for (final (reply, expectedKey, hasRetry) in cases) {
      transport.workspaceFileReadResult = reply;
      await pumpViewer(tester, path: reply.path);
      await tester.pumpAndSettle();
      expect(find.byKey(expectedKey), findsOneWidget, reason: reply.state.name);
      expect(
        find.byKey(const Key('right_panel_file_retry_btn')),
        hasRetry ? findsOneWidget : findsNothing,
        reason: reply.state.name,
      );
      expect(find.byKey(const Key('right_panel_file_load_more_btn')), findsNothing);
      if (reply.state == WorkspaceFileReadState.binary) {
        expect(find.text('logo.png'), findsWidgets);
        expect(find.text('2.0 KB'), findsOneWidget);
      }
    }

    // Retry re-reads on error; unscoped workspace sends no request.
    final before = transport.workspaceFileReadRequests.length;
    await tester.tap(find.byKey(const Key('right_panel_file_retry_btn')));
    await tester.pumpAndSettle();
    expect(transport.workspaceFileReadRequests.length, before + 1);

    await pumpViewer(tester, path: 'unscoped.dart', workspaceId: null);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_file_unavailable')), findsOneWidget);
    expect(transport.workspaceFileReadRequests.length, before + 1);
  });

  testWidgets('Markdown uses safe mode with no image loads and no link opens', (tester) async {
    transport.workspaceFileReadResult = const WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: 'README.md',
      content: '![banner](https://example.com/x.png)\n\n[click](https://example.com)',
      size: 72,
      redacted: true,
      revision: 'r1',
    );
    await pumpViewer(tester, path: 'README.md');
    await tester.pumpAndSettle();

    final renderer = tester.widget<AppMarkdownRenderer>(find.byType(AppMarkdownRenderer));
    expect(renderer.safeMode, isTrue);
    expect(find.byType(Image), findsNothing);
    expect(find.text('banner'), findsOneWidget);
    expect(find.byKey(const Key('right_panel_file_redacted')), findsOneWidget);
  });

  for (final (locale, first, second) in <(Locale, String, String)>[
    (const Locale('en'), 'beta', 'gamma'),
    (const Locale('ar'), 'أول', 'ثاني'),
  ]) {
    testWidgets('Markdown file text drag-selects and copies (${locale.languageCode})', (tester) async {
      final clipboard = recordClipboard(tester);
      final content = switch (locale.languageCode) {
        'ar' => '# عنوان الملف\n\nأول فقرة عربية للتحديد هنا.\n\nثاني فقرة عربية هنا أيضا.\n',
        _ => '# File title\n\nFirst paragraph beta words here.\n\nSecond paragraph gamma words here.\n',
      };
      transport.workspaceFileReadResult = WorkspaceFileContent(
        state: WorkspaceFileReadState.content,
        path: 'docs/note.md',
        content: content,
        size: content.length,
        revision: 'r1',
      );
      await pumpViewer(tester, path: 'docs/note.md', locale: locale, size: const Size(420, 600));
      await tester.pumpAndSettle();

      final firstRect = tester.getRect(find.textContaining(first));
      final secondRect = tester.getRect(find.textContaining(second));
      final rtl = locale.languageCode == 'ar';
      await mouseDragSelectPath(tester, [
        Offset(rtl ? firstRect.right - 2 : firstRect.left + 2, firstRect.center.dy),
        Offset(rtl ? firstRect.left + 2 : firstRect.right - 2, firstRect.center.dy),
        Offset(rtl ? secondRect.left + 2 : secondRect.right - 2, secondRect.center.dy),
      ]);
      await copyFromSelectionArea(tester, find.byType(AppMarkdownRenderer));

      expect(clipboard, hasLength(1));
      expect(clipboard.single, contains(first == 'beta' ? 'here.' : 'فقرة عربية للتحديد'));
      expect(clipboard.single, contains(second == 'gamma' ? 'gamma words' : 'هنا أيضا'));
    });
  }

  testWidgets('Markdown select-all copies the exact selected text across paragraphs', (tester) async {
    final clipboard = recordClipboard(tester);
    const content = '# File title\n\nFirst paragraph beta words here.\n\nSecond paragraph gamma words here.\n';
    transport.workspaceFileReadResult = const WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: 'docs/note.md',
      content: content,
      size: 82,
      revision: 'r1',
    );
    await pumpViewer(tester, path: 'docs/note.md', size: const Size(420, 600));
    await tester.pumpAndSettle();

    final area = find.ancestor(of: find.byType(AppMarkdownRenderer), matching: find.byType(SelectionArea));
    expect(area, findsOneWidget);
    tester.state<SelectionAreaState>(area).selectableRegion.selectAll();
    await tester.pump();
    await copyFromSelectionArea(tester, find.byType(AppMarkdownRenderer));

    // Exact copy. Blocks concatenate without separators — the same
    // SelectionArea delegate behavior as conversation Markdown (its
    // Multi delegate writes each block's plain text back to back); the
    // single-span code/plain paths below do keep their line breaks.
    expect(clipboard.single, 'File titleFirst paragraph beta words here.Second paragraph gamma words here.');
  });

  testWidgets('highlighted code select-all copies the exact text without line numbers', (tester) async {
    final clipboard = recordClipboard(tester);
    const content = 'final alpha = one;\nfinal beta = two;\nfinal gamma = three;';
    transport.workspaceFileReadResult = const WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: 'lib/a.dart',
      content: content,
      size: 58,
      revision: 'r1',
    );
    await pumpViewer(tester, path: 'lib/a.dart');
    await tester.pumpAndSettle();

    final editable = find.descendant(of: find.byType(CodeContentView), matching: find.byType(EditableText));
    expect(editable, findsOneWidget);
    final state = tester.state<EditableTextState>(editable);
    state.selectAll(SelectionChangedCause.keyboard);
    state.copySelection(SelectionChangedCause.keyboard);
    await tester.pump();

    expect(clipboard, hasLength(1));
    expect(clipboard.single, content, reason: 'exact copy: line breaks kept, gutter numbers absent');
  });

  testWidgets('small plain text select-all copies the exact lines without line numbers', (tester) async {
    final clipboard = recordClipboard(tester);
    const content = 'alpha line one\nbeta line two\ngamma line three';
    transport.workspaceFileReadResult = const WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: 'notes.txt',
      content: content,
      size: 46,
      revision: 'r1',
    );
    await pumpViewer(tester, path: 'notes.txt', size: const Size(420, 600));
    await tester.pumpAndSettle();

    expect(find.byType(CodeContentView), findsOneWidget, reason: 'plain text up to the cap uses the selectable code view');
    expect(find.byKey(const Key('right_panel_file_plain_list')), findsNothing);
    final editable = find.descendant(of: find.byType(CodeContentView), matching: find.byType(EditableText));
    expect(editable, findsOneWidget);
    final state = tester.state<EditableTextState>(editable);
    state.selectAll(SelectionChangedCause.keyboard);
    state.copySelection(SelectionChangedCause.keyboard);
    await tester.pump();

    expect(clipboard, hasLength(1));
    expect(clipboard.single, content, reason: 'exact copy: line breaks kept, gutter numbers absent');
  });

  testWidgets('large plain file stays lazy plain rows without a selection area', (tester) async {
    final content = <String>[
      'alpha line one',
      'beta line two',
      for (var i = 2; i < 2000; i++) 'filler line $i of the long file',
    ].join('\n');
    expect(content.length, greaterThan(kHighlightedCodeMaxChars));
    transport.workspaceFileReadResult = WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: 'notes.txt',
      content: content,
      size: content.length,
      revision: 'r1',
    );
    await pumpViewer(tester, path: 'notes.txt', size: const Size(420, 600));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('right_panel_file_plain_list')), findsOneWidget);
    expect(find.byType(SelectionArea), findsNothing, reason: 'lazy rows stay unselectable as on main');
    expect(find.text('alpha line one'), findsOneWidget);
    expect(find.text('filler line 1999 of the long file'), findsNothing, reason: 'large files stay lazy');
  });

  testWidgets('loads pages once, drops stale replies, stops at display cap, and refreshes from zero', (tester) async {
    final first = Completer<WorkspaceFileContent>();
    var call = 0;
    transport.onRead = (path, offset, expectedRevision) {
      call++;
      if (call == 1) return first.future;
      if (call == 2) {
        return Future.value(
          const WorkspaceFileContent(
            state: WorkspaceFileReadState.content,
            path: 'notes.txt',
            content: 'line1\nline2',
            size: 30,
            truncated: true,
            nextOffset: 2,
            revision: 'rev1',
          ),
        );
      }
      if (call == 3) {
        return Future.value(
          const WorkspaceFileContent(
            state: WorkspaceFileReadState.content,
            path: 'notes.txt',
            content: 'line3',
            size: 30,
            revision: 'rev1',
          ),
        );
      }
      return Future.value(
        const WorkspaceFileContent(
          state: WorkspaceFileReadState.content,
          path: 'notes.txt',
          content: 'fresh',
          size: 5,
          revision: 'rev2',
        ),
      );
    };

    await pumpViewer(tester, path: 'notes.txt');
    expect(find.byKey(const Key('right_panel_file_loading')), findsOneWidget);

    // Trigger refresh before first request resolves; old reply must be dropped.
    store.refresh('notes.txt');
    await tester.pumpAndSettle();
    first.complete(
      const WorkspaceFileContent(
        state: WorkspaceFileReadState.content,
        path: 'notes.txt',
        content: 'STALE',
        size: 5,
        revision: 'old',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('STALE'), findsNothing);
    expect(find.textContaining('line1'), findsOneWidget);
    expect(find.byKey(const Key('right_panel_file_load_more_btn')), findsOneWidget);

    await tester.tap(find.byKey(const Key('right_panel_file_load_more_btn')));
    await tester.pumpAndSettle();
    expect(transport.workspaceFileReadRequests.last['offset'], '2');
    expect(transport.workspaceFileReadRequests.last['expected_revision'], 'rev1');
    expect(store.entryFor('notes.txt').lines, ['line1', 'line2', 'line3']);
    expect(find.byKey(const Key('right_panel_file_load_more_btn')), findsNothing);

    store.refresh('notes.txt');
    await tester.pumpAndSettle();
    expect(transport.workspaceFileReadRequests.last['offset'], '0');
    expect(find.textContaining('fresh'), findsOneWidget);
    expect(find.textContaining('line1'), findsNothing);

    // Reaching cumulative display cap stops paging with a visible notice.
    final entry = store.entryFor('cap.txt');
    entry.appendPage(
      WorkspaceFileContent(
        state: WorkspaceFileReadState.content,
        path: 'cap.txt',
        content: 'x' * kMaxDisplayChars,
        size: kMaxDisplayChars + 10,
        truncated: true,
        nextOffset: 1,
        revision: 'r1',
      ),
    );
    expect(entry.displayCapReached, isTrue);
    expect(entry.truncated, isFalse);
  });

  testWidgets('a page from a changed file shows the changed state and keeps earlier pages', (tester) async {
    var call = 0;
    transport.onRead = (path, offset, expectedRevision) async {
      call++;
      if (call == 1) {
        return const WorkspaceFileContent(
          state: WorkspaceFileReadState.content,
          path: 'notes.txt',
          content: 'line1',
          size: 40,
          truncated: true,
          nextOffset: 1,
          revision: 'rev1',
        );
      }
      return const WorkspaceFileContent(
        state: WorkspaceFileReadState.content,
        path: 'notes.txt',
        content: 'line2-from-new-revision',
        size: 40,
        revision: 'rev2',
      );
    };
    await pumpViewer(tester, path: 'notes.txt');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('right_panel_file_load_more_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_file_changed')), findsOneWidget);
    expect(store.entryFor('notes.txt').lines, ['line1']);
  });

  testWidgets('control and bidi characters are stripped from the displayed name and path', (tester) async {
    const hostile = 'lib/\u202Egnp.exe\u0007.txt';
    transport.workspaceFileReadResult = const WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: hostile,
      content: 'x',
      size: 1,
      revision: 'r1',
    );
    await pumpViewer(tester, path: hostile);
    await tester.pumpAndSettle();
    expect(fileTabLabel(hostile), 'gnp.exe.txt');
    expect(find.byKey(const Key('right_panel_file_header_path')), findsNothing);
    expect(find.text('gnp.exe.txt'), findsNothing, reason: 'the viewer no longer renders a header path');
    expect(find.textContaining('\u202E'), findsNothing);
  });

  test('a late page never lands after the scope changes', () async {
    final first = Completer<WorkspaceFileContent>();
    transport.onRead = (path, offset, expectedRevision) => first.future;
    store.bind(device: device, sessionId: 's1', workspaceId: 'ws-1');
    store.ensureLoaded('a.txt');
    expect(store.entryFor('a.txt').status, FileViewerStatus.loading);

    final otherDevice = DeviceConfig(id: 'd2', name: 'Other', isOnline: true);
    store.bind(device: otherDevice, sessionId: 's2', workspaceId: 'ws-2');
    first.complete(
      const WorkspaceFileContent(
        state: WorkspaceFileReadState.content,
        path: 'a.txt',
        content: 'OLD',
        size: 3,
        revision: 'r1',
      ),
    );
    await pumpEventQueue();
    expect(store.entryFor('a.txt').status, FileViewerStatus.loading);
    expect(store.entryFor('a.txt').lines, isEmpty);
  });

  testWidgets('opening the same path activates one tab and closing last removes strip', (tester) async {
    final panel = RightPanelController();
    addTearDown(panel.dispose);
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => Text('body ${tab.filePath}'),
        label: (context, tab) => fileTabLabel(tab.filePath!),
      );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: AnimatedBuilder(
            animation: panel,
            builder: (context, _) => RightPanelTabStrip(controller: panel, registry: registry),
          ),
        ),
      ),
    );
    panel.open(RightPanelTab.file('lib/a.dart'));
    panel.open(RightPanelTab.file('lib/a.dart'));
    await tester.pump();
    expect(panel.tabs, hasLength(1));
    expect(find.byKey(const Key('right_panel_tab_strip')), findsOneWidget);

    panel.close(RightPanelTab.file('lib/a.dart'));
    await tester.pump();
    expect(find.byKey(const Key('right_panel_tab_strip')), findsNothing);
  });

  testWidgets('390x844 phone sheet opens full height, Arabic MD is RTL, code/paths stay LTR, scroll persists', (
    tester,
  ) async {
    final longLines = List.generate(80, (i) => 'line_$i ${'a' * 200}').join('\n');
    transport.onRead = (path, offset, _) async {
      if (path.endsWith('.md')) {
        return const WorkspaceFileContent(
          state: WorkspaceFileReadState.content,
          path: 'docs/ar.md',
          content: '# مرحبا بالعالم\n\nنص عربي طويل',
          size: 40,
          revision: 'r1',
        );
      }
      return WorkspaceFileContent(
        state: WorkspaceFileReadState.content,
        path: path,
        content: longLines,
        size: longLines.length,
        revision: 'r1',
      );
    };

    final panel = RightPanelController();
    addTearDown(panel.dispose);
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => FileViewerTab(
          store: store,
          device: device,
          sessionId: 's1',
          workspaceId: 'ws-1',
          path: tab.filePath!,
        ),
        label: (context, tab) => fileTabLabel(tab.filePath!),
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
    panel.open(RightPanelTab.file('docs/ar.md'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final sheetRect = tester.getRect(find.byKey(const Key('right_panel_sheet')));
    expect(sheetRect.height, closeTo(844 * 2 / 3, 2));
    expect(Directionality.of(tester.element(find.byType(AppMarkdownRenderer))), TextDirection.rtl);
    expect(find.byKey(const Key('right_panel_file_header_path')), findsNothing);
    expect(find.byKey(const Key('right_panel_file_close_btn')), findsNothing);

    panel.open(RightPanelTab.file('lib/wide.dart'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      Directionality.of(
        tester.element(find.descendant(of: find.byType(CodeContentView), matching: find.byType(SelectableText))),
      ),
      TextDirection.ltr,
    );

    final list = find.descendant(
      of: find.byType(CodeContentView),
      matching: find.byWidgetPredicate((w) => w is SingleChildScrollView && w.scrollDirection == Axis.vertical),
    );
    await tester.drag(list, const Offset(0, -320));
    await tester.pumpAndSettle();
    await tester.drag(list, const Offset(0, -240));
    await tester.pumpAndSettle();
    final savedOffset = store.entryFor('lib/wide.dart').scrollOffset;
    expect(savedOffset, greaterThan(0));

    final readsBefore = transport.workspaceFileReadRequests.length;
    panel.activate(RightPanelTab.file('docs/ar.md'));
    await tester.pumpAndSettle();
    panel.activate(RightPanelTab.file('lib/wide.dart'));
    await tester.pumpAndSettle();
    expect(store.entryFor('lib/wide.dart').scrollOffset, savedOffset);
    expect(transport.workspaceFileReadRequests.length, readsBefore);
  });

  testWidgets('long short-line file Load more appends and plain list exposes vertical maxScrollExtent', (tester) async {
    // Over the selectable-text cap, so the viewer keeps the lazy plain rows.
    final page1 = List.generate(2000, (i) => 'line ${i + 1} of the long file').join('\n');
    final page2 = List.generate(50, (i) => 'line ${i + 2001} of the long file').join('\n');
    transport.onRead = (path, offset, _) async {
      if (offset == 0) {
        return WorkspaceFileContent(
          state: WorkspaceFileReadState.content,
          path: path,
          content: page1,
          size: page1.length + page2.length,
          truncated: true,
          nextOffset: 200,
          revision: 'r1',
        );
      }
      return WorkspaceFileContent(
        state: WorkspaceFileReadState.content,
        path: path,
        content: page2,
        size: page1.length + page2.length,
        revision: 'r1',
      );
    };

    final panel = RightPanelController();
    addTearDown(panel.dispose);
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => FileViewerTab(
          store: store,
          device: device,
          sessionId: 's1',
          workspaceId: 'ws-1',
          path: tab.filePath!,
        ),
        label: (context, tab) => fileTabLabel(tab.filePath!),
      );

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(440, 956);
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
    panel.open(RightPanelTab.file('long.txt'));
    await tester.pumpAndSettle();

    final listElement = tester.element(find.byKey(const Key('right_panel_file_plain_list')));
    final resolvedBefore = resolveScrollableForTarget(listElement)!;
    expect(resolvedBefore.position.axis, Axis.vertical);
    final verticalBefore = resolvedBefore.position.maxScrollExtent;
    expect(verticalBefore, greaterThan(0));

    await tester.tap(find.byKey(const Key('right_panel_file_load_more_btn')));
    await tester.pumpAndSettle();

    expect(store.entryFor('long.txt').lines, hasLength(2050));
    expect(find.byKey(const Key('right_panel_file_load_more_btn')), findsNothing);
    final verticalAfter = resolveScrollableForTarget(listElement)!.position.maxScrollExtent;
    expect(verticalAfter, greaterThan(verticalBefore));
  });

  testWidgets('docked code tab keeps horizontal scroll offset across tab switches', (tester) async {
    final longCode = List.generate(40, (i) => 'final line$i = "${'x' * 300}";').join('\n');
    transport.onRead = (path, offset, _) async => WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: path,
      content: path.endsWith('.dart') ? longCode : 'plain text',
      size: path.endsWith('.dart') ? longCode.length : 10,
      revision: 'r1',
    );

    final panel = RightPanelController();
    addTearDown(panel.dispose);
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => FileViewerTab(
          store: store,
          device: device,
          sessionId: 's1',
          workspaceId: 'ws-1',
          path: tab.filePath!,
        ),
        label: (context, tab) => fileTabLabel(tab.filePath!),
      );

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: RightPanelHost(
            controller: panel,
            registry: registry,
            width: 380,
          ),
        ),
      ),
    );
    panel.open(RightPanelTab.file('lib/longline.dart'));
    await tester.pumpAndSettle();

    final horizFinder = find.byKey(const Key('right_panel_file_code_horizontal'));
    final horizScrollable = find.descendant(
      of: horizFinder,
      matching: find.byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.horizontal),
    );
    final horizPosBefore = tester.state<ScrollableState>(horizScrollable).position;
    horizPosBefore.jumpTo(120);
    await tester.pumpAndSettle();
    expect(horizPosBefore.pixels, 120);

    panel.open(RightPanelTab.file('notes.txt'));
    await tester.pumpAndSettle();
    panel.activate(RightPanelTab.file('lib/longline.dart'));
    await tester.pumpAndSettle();

    final horizPosAfter = tester.state<ScrollableState>(horizScrollable).position;
    expect(horizPosAfter.pixels, 120);
  });

  testWidgets('the same path in a second conversation starts at its own horizontal offset', (tester) async {
    final longCode = List.generate(40, (i) => 'final line$i = "${'x' * 300}";').join('\n');
    final longText = List.generate(100, (i) => 'line$i ${'x' * 300}').join('\n');
    transport.onRead = (path, offset, _) async => WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: path,
      content: path.endsWith('.dart') ? longCode : longText,
      size: path.endsWith('.dart') ? longCode.length : longText.length,
      revision: 'r1',
    );

    for (final (path, horizontalKey) in [
      ('lib/longline.dart', const Key('right_panel_file_code_horizontal')),
      ('notes.txt', const Key('right_panel_file_plain_horizontal')),
    ]) {
      await pumpViewer(tester, path: path, sessionId: 's1');
      await tester.pumpAndSettle();
      final horizontal = find.descendant(
        of: find.byKey(horizontalKey),
        matching: find.byWidgetPredicate((widget) => widget is Scrollable && widget.axis == Axis.horizontal),
      );
      tester.state<ScrollableState>(horizontal).position.jumpTo(120);
      await tester.pumpAndSettle();

      await pumpViewer(tester, path: path, sessionId: 's2');
      await tester.pumpAndSettle();
      final horizontalAfter = find.descendant(
        of: find.byKey(horizontalKey),
        matching: find.byWidgetPredicate((widget) => widget is Scrollable && widget.axis == Axis.horizontal),
      );
      expect(
        tester.state<ScrollableState>(horizontalAfter).position.pixels,
        0,
        reason: '$path starts at its own place in a second conversation',
      );
    }
  });

  testWidgets('phone sheet code tab keeps horizontal scroll offset across tab switches in Arabic RTL', (tester) async {
    final longCode = List.generate(40, (i) => 'final line$i = "${'x' * 300}";').join('\n');
    transport.onRead = (path, offset, _) async => WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: path,
      content: path.endsWith('.dart') ? longCode : 'plain text',
      size: path.endsWith('.dart') ? longCode.length : 10,
      revision: 'r1',
    );

    final panel = RightPanelController();
    addTearDown(panel.dispose);
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => FileViewerTab(
          store: store,
          device: device,
          sessionId: 's1',
          workspaceId: 'ws-1',
          path: tab.filePath!,
        ),
        label: (context, tab) => fileTabLabel(tab.filePath!),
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
    panel.open(RightPanelTab.file('lib/longline.dart'));
    await tester.pumpAndSettle();

    final horizFinder = find.byKey(const Key('right_panel_file_code_horizontal'));
    final horizScrollable = find.descendant(
      of: horizFinder,
      matching: find.byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.horizontal),
    );
    final horizPosBefore = tester.state<ScrollableState>(horizScrollable).position;
    horizPosBefore.jumpTo(120);
    await tester.pumpAndSettle();
    expect(horizPosBefore.pixels, 120);

    panel.open(RightPanelTab.file('notes.txt'));
    await tester.pumpAndSettle();
    panel.activate(RightPanelTab.file('lib/longline.dart'));
    await tester.pumpAndSettle();

    final horizPosAfter = tester.state<ScrollableState>(horizScrollable).position;
    expect(horizPosAfter.pixels, 120);
  });

  testWidgets('a local image state renders the bytes and a larger image shows the clear message', (tester) async {
    final png = Uint8List.fromList(const <int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
      0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, //
      0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, //
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, //
      0x42, 0x60, 0x82,
    ]);
    transport.workspaceFileReadResult = WorkspaceFileContent(
      state: WorkspaceFileReadState.image,
      path: 'logo.png',
      size: png.length,
      imageBytes: png,
    );
    await pumpViewer(tester, path: 'logo.png');
    await tester.pumpAndSettle();

    final image = tester.widget<Image>(find.byKey(const Key('right_panel_file_image_bytes')));
    expect(image.image, isA<MemoryImage>());
    expect((image.image as MemoryImage).bytes, png);
    expect(find.byKey(const Key('right_panel_file_binary')), findsNothing);

    transport.workspaceFileReadResult = const WorkspaceFileContent(
      state: WorkspaceFileReadState.tooLarge,
      path: 'huge.png',
      size: 6 * 1024 * 1024,
    );
    await pumpViewer(tester, path: 'huge.png');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_file_too_large')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_file_image')), findsNothing);
  });

  test('the viewer binds and forwards the Agent-reported workspace root to the source', () async {
    final capturing = _CapturingFileSource();
    final viewer = FileViewerStore(source: capturing);
    addTearDown(viewer.dispose);
    expect(
      viewer.bind(device: device, sessionId: 's1', workspaceId: 'ws-1', workspaceRootPath: '/tmp/ws'),
      isTrue,
    );
    viewer.ensureLoaded('notes.txt');
    await pumpEventQueue();
    expect(capturing.roots, ['/tmp/ws']);
    expect(viewer.entryFor('notes.txt').status, FileViewerStatus.content);
  });
}

class _CapturingFileSource implements WorkspaceFileSource {
  final List<String?> roots = <String?>[];

  @override
  Future<WorkspaceTreeSnapshot> browseWorkspaceTree(
    DeviceConfig device, {
    String? workspaceId,
    String? path,
  }) async => const WorkspaceTreeSnapshot(workspaceId: '', rootPath: '', path: '', entries: [], truncated: false);

  @override
  Future<WorkspaceFileContent> readWorkspaceFile(
    DeviceConfig device,
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
    String? workspaceRootPath,
  }) async {
    roots.add(workspaceRootPath);
    return WorkspaceFileContent(
      state: WorkspaceFileReadState.content,
      path: path,
      content: 'ok',
      size: 2,
      revision: 'r1',
    );
  }
}
