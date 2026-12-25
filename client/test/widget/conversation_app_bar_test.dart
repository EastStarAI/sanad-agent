import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_app_bar.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_header_actions.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  test('an existing empty session is active while a null session is new', () {
    expect(
      const SessionMessagesState(activeSessionId: 'session-1').visualState,
      ConversationVisualState.activeSession,
    );
    expect(
      const SessionMessagesState().visualState,
      ConversationVisualState.newConversation,
    );
    expect(
      const SessionMessagesState(requestedSessionId: 'session-1', isHistoryLoading: true).visualState,
      ConversationVisualState.loadingTransition,
    );
    expect(
      const SessionMessagesState(historyLoadError: 'Could not load').visualState,
      ConversationVisualState.loadingTransition,
    );
  });

  test('showAppBar is true for active and loading transition, false only for new conversation', () {
    expect(ConversationVisualState.newConversation.showAppBar, isFalse);
    expect(ConversationVisualState.loadingTransition.showAppBar, isTrue);
    expect(ConversationVisualState.activeSession.showAppBar, isTrue);
  });


  test('app bar content padding mirrors on phones and stays physical on macOS', () {
    final phone = ConversationAppBar.contentPaddingFor(
      isMacOS: false,
      isMobile: true,
      alignsWithMacOSTitleBar: false,
      isRtl: true,
      topInset: 32,
    );
    expect(phone, isA<EdgeInsetsDirectional>());
    final directional = phone as EdgeInsetsDirectional;
    expect(directional.start, 4);
    expect(directional.end, 40, reason: 'RTL phone end clears the fixed toggle: 8 + 24 + 8');
    expect(directional.top, 32);

    expect(
      ConversationAppBar.contentPaddingFor(
        isMacOS: false,
        isMobile: true,
        alignsWithMacOSTitleBar: false,
        isRtl: false,
        topInset: 32,
      ),
      const EdgeInsetsDirectional.only(top: 32, start: 4, end: 48, bottom: 8),
    );

    expect(
      ConversationAppBar.contentPaddingFor(
        isMacOS: true,
        isMobile: true,
        alignsWithMacOSTitleBar: true,
        isRtl: false,
        topInset: 32,
      ),
      const EdgeInsets.only(top: 3, left: 0, right: 48, bottom: 8),
    );
    // The mirrored compact header keeps its actions on the physical right
    // window edge and reserves the toggle plus traffic lights on the left.
    expect(
      ConversationAppBar.contentPaddingFor(
        isMacOS: true,
        isMobile: true,
        alignsWithMacOSTitleBar: true,
        isRtl: true,
        topInset: 32,
      ),
      const EdgeInsets.only(top: 3, left: 120, right: 4, bottom: 8),
    );
    expect(
      ConversationAppBar.contentPaddingFor(
        isMacOS: true,
        isMobile: false,
        alignsWithMacOSTitleBar: false,
        isRtl: true,
        topInset: 32,
      ),
      const EdgeInsets.only(top: 32, left: 88, right: 16, bottom: 8),
    );
    // No toggle on the page: the bar reserves none of its inset, target or gap.
    expect(
      ConversationAppBar.contentPaddingFor(
        isMacOS: false,
        isMobile: true,
        alignsWithMacOSTitleBar: false,
        isRtl: false,
        topInset: 32,
        showRightPanelToggle: false,
      ),
      const EdgeInsetsDirectional.only(top: 32, start: 4, end: 16, bottom: 8),
    );
    expect(
      ConversationAppBar.contentPaddingFor(
        isMacOS: true,
        isMobile: true,
        alignsWithMacOSTitleBar: true,
        isRtl: true,
        topInset: 32,
        showRightPanelToggle: false,
      ),
      const EdgeInsets.only(top: 3, left: 0, right: 4, bottom: 8),
    );
  });

  testWidgets('mobile app bar context line reads device then workspace with a status icon', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final onlineDevice = DeviceConfig(
      id: 'device-1',
      name: 'MacBook Pro',
      isOnline: true,
      metadata: const {'platform': 'macos'},
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: ConversationAppBar(
              sessionTitle: 'محادثة',
              isMobile: true,
              device: onlineDevice,
              workspace: const DeviceWorkspace(id: 'w', name: 'sanad-agent', path: '/w'),
            ),
          ),
        ),
      ),
    );

    final deviceText = tester.widget<Text>(find.text('MacBook Pro'));
    expect(deviceText.style?.fontWeight, FontWeight.w500);
    expect(deviceText.style?.fontSize, 13);
    expect(find.text('sanad-agent'), findsOneWidget);

    final icon = tester.widget<Icon>(find.byIcon(Icons.apple));
    expect(icon.size, 16);
    expect(
      icon.color,
      Theme.of(tester.element(find.byType(ConversationAppBar))).colorScheme.primary,
      reason: 'a connected device reads the primary accent, like the sidebar dropdown',
    );

    // RTL: the device leads on the right and the workspace follows to its left.
    final deviceCenter = tester.getCenter(find.text('MacBook Pro')).dx;
    final workspaceCenter = tester.getCenter(find.text('sanad-agent')).dx;
    expect(deviceCenter, greaterThan(workspaceCenter));

    // The chevron mirrors with the reading direction, so it always points from
    // the device to its workspace.
    final chevron = tester.widget<Icon>(find.byIcon(Icons.chevron_right));
    expect(chevron.icon?.matchTextDirection, isTrue);
    final chevronCenter = tester.getCenter(find.byIcon(Icons.chevron_right)).dx;
    expect(chevronCenter, lessThan(deviceCenter));
    expect(chevronCenter, greaterThan(workspaceCenter));
  });

  testWidgets('mobile app bar context line mutes the icon for an offline device', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationAppBar(
            sessionTitle: 'Conversation',
            isMobile: true,
            device: DeviceConfig(
              id: 'device-2',
              name: 'Build box',
              metadata: const {'platform': 'windows'},
            ),
            workspace: const DeviceWorkspace(id: 'w', name: 'sanad-agent', path: '/w'),
          ),
        ),
      ),
    );

    final icon = tester.widget<Icon>(find.byIcon(Icons.window));
    expect(icon.color, const Color(0xFF9E9E9E), reason: 'a disconnected device reads muted grey');

    // LTR: the device leads on the left and the workspace follows to its right.
    expect(
      tester.getCenter(find.text('Build box')).dx,
      lessThan(tester.getCenter(find.text('sanad-agent')).dx),
    );
  });

  testWidgets('desktop app bar constrains long workspace and session titles', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 240));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationAppBar(
            sessionTitle: 'A very long conversation title that must remain inside the available width',
            workspace: DeviceWorkspace(
              id: 'workspace-1',
              name: 'A very long workspace name that must be truncated safely',
              path: '/workspace',
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final workspaceText = tester.widget<Text>(
      find.text('A very long workspace name that must be truncated safely'),
    );
    expect(workspaceText.overflow, TextOverflow.ellipsis);
  });

  testWidgets('mobile app bar omits workspace subtitle when unscoped', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationAppBar(
            sessionTitle: 'Unscoped session',
            isMobile: true,
            onMenuPressed: () {},
          ),
        ),
      ),
    );

    expect(find.text('Unscoped session'), findsOneWidget);
    expect(find.byKey(const Key('mobile_compact_window_btn')), findsOneWidget);
    expect(find.byTooltip('Open navigation menu'), findsOneWidget);
    expect(find.byType(Text), findsOneWidget);
  });

  testWidgets('narrow desktop actions use neutral color and macOS alignment', (
    tester,
  ) async {
    const scheme = ColorScheme.dark();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(colorScheme: scheme),
        home: Scaffold(
          body: ConversationAppBar(
            sessionTitle: 'Conversation',
            isMobile: true,
            onMenuPressed: () {},
          ),
        ),
      ),
    );

    final actionIcons = tester.widgetList<Icon>(
      find.descendant(
        of: find.byKey(const Key('conversation_header_actions_alignment')),
        matching: find.byType(Icon),
      ),
    );
    expect(actionIcons, isNotEmpty);
    for (final icon in actionIcons) {
      expect(icon.color, scheme.onSurface.withValues(alpha: 0.6));
    }

    final alignment = tester.widget<Transform>(
      find.byKey(const Key('conversation_header_actions_alignment')),
    );
    expect(
      alignment.transform.getTranslation().y,
      AppPlatform.isMacOS ? SidebarBreakpoints.macOSHeaderActionsVerticalOffset : 0,
    );
  });

  testWidgets('compact menu button reports pointer entry and exit', (tester) async {
    var enterCount = 0;
    var exitCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              height: 80,
              child: ConversationAppBar(
                sessionTitle: 'Conversation',
                isMobile: true,
                onMenuPressed: () {},
                onMenuHoverEnter: () => enterCount += 1,
                onMenuHoverExit: () => exitCount += 1,
              ),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(400, 400));
    await gesture.moveTo(
      tester.getCenter(
        find.byKey(const Key('conversation_menu_hover_region')),
      ),
    );
    await tester.pump();
    expect(enterCount, 1);
    expect(exitCount, 0);

    await gesture.moveTo(const Offset(400, 400));
    await tester.pump();
    expect(exitCount, 1);
    await gesture.removePointer();
  });

  testWidgets('app bar applies RTL text direction for Arabic titles in desktop layout', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationAppBar(
            sessionTitle: 'محادثة جديدة',
            workspace: DeviceWorkspace(
              id: 'workspace-1',
              name: 'مساحة العمل',
              path: '/workspace',
            ),
          ),
        ),
      ),
    );

    final workspaceText = tester.widget<Text>(find.text('مساحة العمل'));
    expect(workspaceText.textDirection, TextDirection.rtl);

    final titleText = tester.widget<Text>(find.text('محادثة جديدة'));
    expect(titleText.textDirection, TextDirection.rtl);
  });

  testWidgets('mobile app bar mirrors actions and title alignment in RTL', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: ConversationAppBar(
              sessionTitle: 'محادثة جديدة',
              isMobile: true,
              onMenuPressed: () {},
              workspace: const DeviceWorkspace(
                id: 'workspace-1',
                name: 'مساحة العمل',
                path: '/workspace',
              ),
            ),
          ),
        ),
      ),
    );

    expect(
      find.descendant(
        of: find.byType(ConversationAppBar),
        matching: find.byType(Directionality),
      ),
      findsNothing,
      reason: 'the narrow app bar must inherit the ambient locale direction',
    );

    final titleText = tester.widget<Text>(find.text('محادثة جديدة'));
    expect(titleText.textDirection, TextDirection.rtl);
    expect(titleText.textAlign, TextAlign.start);

    final workspaceText = tester.widget<Text>(find.text('مساحة العمل'));
    expect(workspaceText.textDirection, TextDirection.rtl);
    expect(workspaceText.textAlign, TextAlign.start);

    final column = tester.widget<Column>(find.byType(Column));
    expect(column.crossAxisAlignment, CrossAxisAlignment.start);

    final menuCenter = tester.getCenter(find.byKey(const Key('nav_menu_btn')));
    final menuRect = tester.getRect(find.byKey(const Key('nav_menu_btn')));
    final surfaceRect = tester.getRect(find.byType(ConversationAppBar));
    expect(
      menuCenter.dx,
      greaterThan(surfaceRect.center.dx),
      reason: 'the menu affordance must sit on the trailing (right) side in RTL',
    );

    final trailingGap = surfaceRect.right - menuRect.right;
    if (AppPlatform.isMacOS) {
      // The compact macOS header keeps its actions on the physical right edge.
      expect(trailingGap, inInclusiveRange(12, 22));
      expect(
        menuRect.left - surfaceRect.left,
        greaterThan(trailingGap),
        reason: 'the traffic-light reserve stays on the physical left',
      );
    } else {
      expect(
        trailingGap,
        inInclusiveRange(0, 8),
        reason: 'mirrored actions keep the same small leading inset as in LTR',
      );
    }
  });

  testWidgets('mobile app bar keeps actions at the leading edge in LTR', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Directionality(
          textDirection: TextDirection.ltr,
          child: Scaffold(
            body: ConversationAppBar(
              sessionTitle: 'New conversation',
              isMobile: true,
              onMenuPressed: () {},
            ),
          ),
        ),
      ),
    );

    final titleText = tester.widget<Text>(find.text('New conversation'));
    expect(titleText.textAlign, TextAlign.start);

    final menuCenter = tester.getCenter(find.byKey(const Key('nav_menu_btn')));
    final surfaceCenterX = tester.getSize(find.byType(ConversationAppBar)).width / 2;
    expect(
      menuCenter.dx,
      lessThan(surfaceCenterX),
      reason: 'the menu affordance must stay on the leading (left) side in LTR',
    );
  });

  testWidgets('floating header actions keep clear of the physical window edge in RTL', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Builder(
              builder: (context) => Stack(
                children: [
                  PositionedDirectional(
                    top: 0,
                    start: ConversationHeaderActions.floatingLeadingInset(context),
                    child: ConversationHeaderActions(onMenuPressed: () {}),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (!AppPlatform.isMacOS) return;

    final menuRect = tester.getRect(find.byKey(const Key('nav_menu_btn')));
    final surfaceRect = tester.getRect(find.byType(Scaffold));
    expect(
      surfaceRect.right - menuRect.right,
      greaterThanOrEqualTo(SidebarBreakpoints.macOSWindowEdgeInset),
      reason: 'drawer menu surfaces without an app bar must not hug the window edge',
    );
  });

  testWidgets('mobile app bar renders default Conversation title and menu button when sessionTitle is null', (
    tester,
  ) async {
    bool menuPressed = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationAppBar(
            sessionTitle: null,
            isMobile: true,
            onMenuPressed: () {
              menuPressed = true;
            },
          ),
        ),
      ),
    );

    expect(find.text('Conversation'), findsOneWidget);
    expect(find.byTooltip('Open navigation menu'), findsOneWidget);

    await tester.tap(find.byTooltip('Open navigation menu'));
    expect(menuPressed, isTrue);
  });

  testWidgets('mobile app bar inherits ambient RTL directionality without forcing LTR', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: ConversationAppBar(
              sessionTitle: 'محادثة',
              isMobile: true,
            ),
          ),
        ),
      ),
    );

    final row = tester.widgetList<Row>(find.byType(Row)).first;
    expect(row.textDirection, isNull);
    expect(Directionality.of(tester.element(find.byType(ConversationAppBar))), TextDirection.rtl);
    expect(
      find.descendant(
        of: find.byType(ConversationAppBar),
        matching: find.byType(Directionality),
      ),
      findsNothing,
    );
  });
}
