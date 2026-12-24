import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/permission_request_card.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/permission_request_presentation.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Builds the presentation with the English catalog, matching the assertions.
PermissionRequestPresentation _presentation(DeviceSuspendedRequest request) =>
    PermissionRequestPresentation.fromRequest(
      request,
      lookupAppLocalizations(const Locale('en')),
    );

void main() {
  group('PermissionRequestPresentation', () {
    test('formats shell execution as a labeled command', () {
      final presentation = _presentation(
        request(toolName: 'shell_execute', toolInput: const {'command': 'pwd'}),
      );

      expect(presentation.title, 'Allow Sanad to run this command?');
      expect(presentation.details.single.label, isNull);
      expect(presentation.details.single.value, 'pwd');
    });

    test('formats external file reads without raw map syntax', () {
      final presentation = _presentation(
        request(
          toolName: 'file_read',
          toolInput: const {
            'action': 'file_read',
            'path': '/external/project/file.txt',
          },
        ),
      );

      expect(presentation.title, 'Allow Sanad to read this file?');
      expect(presentation.details.single.label, isNull);
      expect(presentation.details.single.value, '/external/project/file.txt');
      expect(presentation.details.single.value, isNot(contains('{')));
    });

    test('classifies safe write and edit inputs without inventing content', () {
      final writePresentation = _presentation(
        request(
          toolName: 'file_write',
          toolInput: const {
            'action': 'file_write',
            'path': '/external/output.txt',
          },
        ),
      );
      final editPresentation = _presentation(
        request(
          toolName: 'file_edit',
          toolInput: const {
            'action': 'file_edit',
            'path': '/external/output.txt',
          },
        ),
      );

      expect(writePresentation.title, 'Allow Sanad to write to this file?');
      expect(editPresentation.title, 'Allow Sanad to edit this file?');
      expect(writePresentation.details.map((detail) => detail.label), [null]);
      expect(editPresentation.details.map((detail) => detail.label), [null]);
      expect(
        [...writePresentation.details, ...editPresentation.details].map((detail) => detail.value).join(),
        isNot(contains('content')),
      );

      final multiEditPresentation = _presentation(
        request(
          toolName: 'file_edit',
          toolInput: const {
            'action': 'file_edit',
            'path': '/external/output.txt',
            'edits': [
              {'old_string': 'a', 'new_string': 'b'},
              {'old_string': 'c', 'new_string': 'd'},
            ],
          },
        ),
      );
      expect(multiEditPresentation.title, 'Allow Sanad to edit this file?');
      expect(multiEditPresentation.details.map((detail) => detail.label), [null, 'Edits']);
      expect(multiEditPresentation.details.last.value, '2 modifications');
    });

    test('shows MCP server, tool, and readable nested inputs', () {
      final presentation = _presentation(
        request(
          toolName: 'mcp__github__create_issue',
          toolInput: const {
            'title': 'Bug',
            'metadata': {'priority': 'high'},
            'labels': ['client', 'ux'],
          },
          tool: const {
            'display_name': 'create_issue',
            'server_name': 'github',
            'category': 'mcp',
            'source': {
              'type': 'mcp_server',
              'id': 'github',
              'original_name': 'create_issue',
            },
          },
        ),
      );

      expect(presentation.title, 'Allow Sanad to use this MCP tool?');
      expect(presentation.details[0].label, isNull);
      expect(presentation.details[0].value, 'github / create_issue');
      expect(
        presentation.details.singleWhere((detail) => detail.label == 'Metadata').value,
        'Priority: high',
      );
      expect(
        presentation.details.singleWhere((detail) => detail.label == 'Labels').value,
        '• client\n• ux',
      );
    });

    test('falls back to a generic title and humanized labels', () {
      final presentation = _presentation(
        request(
          toolName: 'custom_tool',
          toolInput: const {'target_id': '42', 'dryRun': true},
          tool: const {'display_name': 'Custom Tool'},
        ),
      );

      expect(presentation.title, 'Allow Sanad to use this tool?');
      expect(presentation.details[0].label, isNull);
      expect(presentation.details[0].value, 'Custom Tool');
      expect(presentation.details[1].label, 'Target id');
      expect(presentation.details[2].label, 'Dry Run');
    });

    test('localizes detail labels, edit plural, and fallback values in Arabic', () {
      final ar = lookupAppLocalizations(const Locale('ar'));
      final shell = PermissionRequestPresentation.fromRequest(
        request(
          toolName: 'shell_execute',
          toolInput: const {
            'command': 'git status --short',
            'cwd': '/external/project',
          },
        ),
        ar,
      );
      expect(shell.details[0].value, 'git status --short');
      expect(shell.details[0].isLtr, isTrue);
      expect(shell.details[1].label, 'مجلد العمل');
      expect(shell.details[1].value, '/external/project');
      expect(shell.details[1].isLtr, isTrue);

      final edit = PermissionRequestPresentation.fromRequest(
        request(
          toolName: 'file_edit',
          toolInput: const {
            'action': 'file_edit',
            'path': '/external/output.txt',
            'edits': [
              {'old_string': 'a', 'new_string': 'b'},
              {'old_string': 'c', 'new_string': 'd'},
            ],
          },
        ),
        ar,
      );
      expect(edit.details[1].label, 'التعديلات');
      expect(edit.details[1].value, 'تعديلان');
      expect(
        [0, 1, 3, 11, 100].map(ar.permissionModificationsCount),
        ['لا توجد تعديلات', 'تعديل واحد', '3 تعديلات', '11 تعديلًا', '100 تعديل'],
      );
      expect(edit.details[1].isLtr, isFalse);

      final fallback = PermissionRequestPresentation.fromRequest(
        request(
          toolName: 'custom_tool',
          toolInput: const {'___': <String, dynamic>{}},
        ),
        ar,
      );
      expect(fallback.details[1].label, 'القيمة');
      expect(fallback.details[1].value, 'لا يوجد');
    });
  });

  final titleCases =
      <
        ({
    String name,
    DeviceSuspendedRequest req,
    String enTitle,
    String arTitle,
        })
      >[
    (
      name: 'shell_execute',
      req: request(
        toolName: 'shell_execute',
        toolInput: const {
          'command': 'git status --short',
          'cwd': '/external/project',
        },
      ),
      enTitle: 'Allow Sanad to run this command?',
      arTitle: 'هل تسمح لسند بتشغيل هذا الأمر؟',
    ),
    (
      name: 'file_read',
      req: request(
        toolName: 'file_read',
        toolInput: const {
          'action': 'file_read',
          'path': '/external/project/file.txt',
        },
      ),
      enTitle: 'Allow Sanad to read this file?',
      arTitle: 'هل تسمح لسند بقراءة هذا الملف؟',
    ),
    (
      name: 'file_write',
      req: request(
        toolName: 'file_write',
        toolInput: const {
          'action': 'file_write',
          'path': '/external/output.txt',
        },
      ),
      enTitle: 'Allow Sanad to write to this file?',
          arTitle: 'هل تسمح لسند بالكتابة في هذا الملف؟',
    ),
    (
      name: 'file_edit',
      req: request(
        toolName: 'file_edit',
        toolInput: const {
          'action': 'file_edit',
          'path': '/external/output.txt',
          'edits': [
            {'old_string': 'a', 'new_string': 'b'},
            {'old_string': 'c', 'new_string': 'd'},
          ],
        },
      ),
      enTitle: 'Allow Sanad to edit this file?',
      arTitle: 'هل تسمح لسند بتعديل هذا الملف؟',
    ),
    (
      name: 'search_glob',
      req: request(
        toolName: 'search_glob',
        toolInput: const {
          'action': 'search_glob',
          'path': '/external/project',
          'pattern': '**/*.dart',
        },
      ),
      enTitle: 'Allow Sanad to search for matching files?',
      arTitle: 'هل تسمح لسند بالبحث عن الملفات المطابقة؟',
    ),
    (
      name: 'search_grep',
      req: request(
        toolName: 'search_grep',
        toolInput: const {
          'action': 'search_grep',
          'path': '/external/project',
          'pattern': 'TODO',
        },
      ),
      enTitle: 'Allow Sanad to search these files?',
      arTitle: 'هل تسمح لسند بالبحث في هذه الملفات؟',
    ),
    (
      name: 'mcp',
      req: request(
        toolName: 'mcp__github__create_issue',
        toolInput: const {'title': 'Bug'},
        tool: const {
          'display_name': 'create_issue',
          'server_name': 'github',
          'category': 'mcp',
        },
      ),
      enTitle: 'Allow Sanad to use this MCP tool?',
      arTitle: 'هل تسمح لسند باستخدام أداة MCP هذه؟',
    ),
    (
      name: 'generic',
      req: request(
        toolName: 'custom_tool',
        toolInput: const {'target_id': '42'},
        tool: const {'display_name': 'Custom Tool'},
      ),
      enTitle: 'Allow Sanad to use this tool?',
      arTitle: 'هل تسمح لسند باستخدام هذه الأداة؟',
    ),
  ];

  for (final testCase in titleCases) {
    testWidgets('renders ${testCase.name} permission title in English and Arabic', (
      tester,
    ) async {
      await _pumpPermissionCard(tester, testCase.req, const Locale('en'));
      expect(find.text(testCase.enTitle), findsOneWidget);

      await _pumpPermissionCard(tester, testCase.req, const Locale('ar'));
      expect(find.text(testCase.arTitle), findsOneWidget);
      expect(find.text(testCase.enTitle), findsNothing);
    });
  }

  testWidgets('keeps commands, paths, patterns, and tool names LTR inside Arabic card', (
    tester,
  ) async {
    await _pumpPermissionCard(
      tester,
      request(
        toolName: 'shell_execute',
        toolInput: const {
          'command': 'git status --short',
          'cwd': '/external/project',
        },
      ),
      const Locale('ar'),
    );

    final shellTexts = tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();
    expect(shellTexts[0].textSpan!.toPlainText(), 'git status --short');
    expect(shellTexts[0].textDirection, TextDirection.ltr);
    final path = tester.state<EditableTextState>(
      find.descendant(of: find.byWidget(shellTexts[1]), matching: find.byType(EditableText)),
    );
    final clipboard = _recordClipboard(tester);
    path.widget.controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: path.widget.controller.text.length,
    );
    path.copySelection(SelectionChangedCause.keyboard);
    expect(clipboard, ['/external/project']);

    await _pumpPermissionCard(
      tester,
      request(
        toolName: 'search_glob',
        toolInput: const {
          'action': 'search_glob',
          'path': '/external/project',
          'pattern': '**/*.dart',
        },
      ),
      const Locale('ar'),
    );

    final globTexts = tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();
    expect(globTexts[0].textSpan!.toPlainText(), '/external/project');
    expect(globTexts[0].textDirection, TextDirection.ltr);
    expect(globTexts[1].textSpan!.toPlainText(), '**/*.dart');
    expect(globTexts[1].textDirection, TextDirection.ltr);

    await _pumpPermissionCard(
      tester,
      request(
        toolName: 'mcp__github__create_issue',
        toolInput: const {},
        tool: const {
          'display_name': 'create_issue',
          'server_name': 'github',
          'category': 'mcp',
        },
      ),
      const Locale('ar'),
    );

    final mcpText = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(mcpText.textSpan!.toPlainText(), 'github / create_issue');
    expect(mcpText.textDirection, TextDirection.ltr);
  });

  testWidgets('shows mixed-script command in source order and exposes bidi controls', (tester) async {
    const command = 'echo \u0633\u0646\u062f \u202E--flag';
    await _pumpPermissionCard(
      tester,
      request(toolName: 'shell_execute', toolInput: const {'command': command}),
      const Locale('ar'),
    );
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    final shown = editable.widget.controller.text;
    expect(shown, contains(r'\u{202E}'));
    expect(shown, isNot(contains('\u202E')));
    final offset = shown.indexOf('\u0633');
    double left(int i) => editable.renderEditable
        .getBoxesForSelection(
          TextSelection(baseOffset: i, extentOffset: i + 1),
        )
        .first
        .left;
    expect(left(offset), lessThan(left(offset + 2)));
    final flag = shown.indexOf('--flag');
    expect(left(flag), lessThan(left(flag + 5)));

    final clipboard = _recordClipboard(tester);
    editable.widget.focusNode.requestFocus();
    await tester.pump();
    editable.widget.controller.selection = TextSelection(baseOffset: 0, extentOffset: shown.length);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(clipboard, [command]);
  });

  testWidgets('renders an action-specific title and labeled path', (
    tester,
  ) async {
    final externalRead = request(
      toolName: 'file_read',
      toolInput: const {
        'action': 'file_read',
        'path': '/external/project/file.txt',
      },
    );

    await _pumpPermissionCard(tester, externalRead, const Locale('en'));

    expect(find.text('Allow Sanad to read this file?'), findsOneWidget);
    expect(find.textContaining('Path: '), findsNothing);
    expect(find.textContaining('/external/project/file.txt'), findsOneWidget);
    expect(find.textContaining('{action:'), findsNothing);
  });
}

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

Future<void> _pumpPermissionCard(
  WidgetTester tester,
  DeviceSuspendedRequest req,
  Locale locale,
) {
  return tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: PermissionRequestCard(
          request: req,
          borderColor: Colors.grey,
        ),
      ),
    ),
  );
}

DeviceSuspendedRequest request({
  required String toolName,
  required Map<String, dynamic> toolInput,
  Map<String, dynamic>? tool,
}) {
  return DeviceSuspendedRequest(
    requestId: 'permission-1',
    sessionId: 'session-1',
    toolName: toolName,
    permissionClass: 'test',
    scope: 'once',
    workspaceId: 'workspace-1',
    workspaceName: 'workspace',
    workspacePath: '/workspace',
    toolInput: toolInput,
    tool: tool ?? {'name': toolName},
  );
}
