import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/workspace_browser_dialog.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/workspace_picker_helper.dart';

const _rootSnapshot = WorkspaceTreeSnapshot(
  workspaceId: '',
  rootPath: '/repo',
  path: '/repo',
  parentPath: null,
  entries: [],
  truncated: false,
);

Future<WorkspaceTreeSnapshot> _loader({String? path}) async => _rootSnapshot;

void main() {
  setUp(() {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    WorkspacePickerHelper.debugRemoteBrowserPick = null;
  });

  tearDown(() {
    AppPlatform.overrideIsDesktop = null;
    AppPlatform.overrideIsMobile = null;
    WorkspacePickerHelper.debugRemoteBrowserPick = null;
  });

  testWidgets('mobile workspace browser keeps the focused probe input connected while open and after close', (
    tester,
  ) async {
    final probeFocus = FocusNode();
    addTearDown(probeFocus.dispose);
    late BuildContext hostContext;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: kSupportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              hostContext = context;
              return TextField(
                key: const Key('workspace_browser_probe_input'),
                focusNode: probeFocus,
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('workspace_browser_probe_input')));
    await tester.pump();
    expect(probeFocus.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    final browserFuture = WorkspacePickerHelper.openRemoteFolderBrowser(
      context: hostContext,
      callbacks: const WorkspaceBrowserCallbacks(loader: _loader),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byType(WorkspaceBrowserDialog), findsOneWidget);
    expect(
      probeFocus.hasFocus,
      isTrue,
      reason: 'the mobile remote workspace browser has no text field and must not take route focus',
    );
    expect(
      tester.testTextInput.hasAnyClients,
      isTrue,
      reason: 'the focused composer/probe input connection stays live while the browser is open',
    );

    await tester.tap(find.byKey(const Key('workspace_browser_cancel_button')));
    await tester.pump();
    await tester.pump();

    expect(find.byType(WorkspaceBrowserDialog), findsNothing);
    expect(probeFocus.hasFocus, isTrue, reason: 'closing the browser leaves composer focus intact');
    expect(tester.testTextInput.hasAnyClients, isTrue);
    expect(await browserFuture, isNull);
  });
}
