import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_tab.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_sidebar_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/home/presentation/widgets/conversation_workspace_layout.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_toggle_button.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../../helpers/composer_conversation_scope.dart';
import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';
import '../../helpers/pump_app.dart';
import '../../helpers/right_panel_registry.dart';

/// The workspace Row with the right panel docked at the logical end.
///
/// Covers the width budget against the real pinned sidebar and divider, the
/// boundary where the dock gives way to the sheet, the unchanged closed Row,
/// the RTL side, and Escape closing one level only.
void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository deviceRepository;
  late FakeDeviceClientRegistry deviceClientRegistry;
  late TestDeviceCubit deviceCubit;
  late DeviceCapabilitiesStore capabilities;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheRepository cacheRepository;
  late SessionSidebarCubit sessionSidebarCubit;
  late DeviceConfig device;

  setUp(() async {
    socket = FakeSanadSocketService()..setConnected(true);
    deviceRepository = FakeDeviceRepository();
    deviceClientRegistry = FakeDeviceClientRegistry();
    deviceCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: deviceRepository,
      agentClientRegistry: deviceClientRegistry,
    );
    capabilities = DeviceCapabilitiesStore(
      createTestResolver(cloudSocket: socket, localSocket: socket),
    );
    conversationRepository = FakeConversationRepository();
    device = DeviceConfig(id: 'device-1', name: 'Sanad Desktop', isOnline: true);
    deviceRepository.seedAgents([device], activeAgentId: device.id);
    deviceCubit.emitState(DeviceActive(activeAgent: device, agents: [device]));
    cacheRepository = ConversationCacheRepository(
      cache: ConversationCacheStore(),
      transport: conversationRepository,
    );
    sessionSidebarCubit = SessionSidebarCubit(cacheRepository: cacheRepository);
    getIt.registerSingleton<ConversationHistoryController>(ConversationHistoryController());
    addTearDown(() => getIt.unregister<ConversationHistoryController>());
    await Future<void>.delayed(Duration.zero);
  });

  Future<void> pumpWorkspace(
    WidgetTester tester, {
    required Size size,
    required RightPanelController controller,
    TextDirection direction = TextDirection.ltr,
    FocusNode? focusNode,
    Locale locale = const Locale('en'),
    VoidCallback? onEscape,
    Widget? child,
    RightPanelTabRegistry? registry,
    ConversationInputCubit? conversationInputCubit,
    bool showRightPanelToggle = true,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final workspace = ConversationWorkspaceLayout(
      showChrome: false,
      showRightPanelToggle: showRightPanelToggle,
      rightPanelController: controller,
      rightPanelTabRegistry: registry ?? buildTestRightPanelRegistry(),
      child: Focus(
        focusNode: focusNode,
        child: child ?? const SizedBox.expand(key: Key('conversation_content')),
      ),
    );
    await pumpTestApp(
      tester,
      locale: locale,
      agentCubit: deviceCubit,
      sessionCubit: StubSessionCubit(),
      sessionSidebarCubit: sessionSidebarCubit,
      conversationInputCubit: conversationInputCubit,
      capabilities: capabilities,
      conversationCacheRepository: cacheRepository,
      conversationRepository: conversationRepository,
      child: Directionality(
        textDirection: direction,
        child: onEscape == null
            ? workspace
            : CallbackShortcuts(
                bindings: <ShortcutActivator, VoidCallback>{
                  const SingleActivator(LogicalKeyboardKey.escape): onEscape,
                },
                child: workspace,
              ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('phone sheet answers all three waiting card kinds through the real sheet host', (tester) async {
    final inputCubit = _RecordingSheetInputCubit();
    addTearDown(inputCubit.close);
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.backgroundTasks());
    final registry = buildTestRightPanelRegistry()
      ..register(
        RightPanelTabKind.backgroundTasks,
        builder: (context, tab) => BackgroundTasksTab(
          view: BackgroundTasksView(
            const [],
            waitingRequests: [
              DeviceSuspendedRequest(
                requestId: 'req-perm',
                sessionId: 'session-1',
                toolName: 'shell_execute',
                permissionClass: 'shell_execution',
                scope: 'once',
                workspaceId: null,
                workspaceName: null,
                workspacePath: null,
                toolInput: const {'command': 'rm -rf build'},
                tool: const {'name': 'shell_execute'},
              ),
              DeviceSuspendedRequest(
                requestId: 'req-question',
                sessionId: 'session-1',
                toolName: 'system_ask_user',
                permissionClass: 'clarification',
                scope: 'session',
                workspaceId: null,
                workspaceName: null,
                workspacePath: null,
                toolInput: const {
                  'questions': [
                    {
                      'question': 'Which mode?',
                      'options': ['Fast'],
                    },
                  ],
                },
                tool: const {'name': 'system_ask_user'},
              ),
              DeviceSuspendedRequest.fromJson({
                'request_id': 'req-secret',
                'session_id': 'session-1',
                'tool_name': DeviceSuspendedRequest.secretRequestToolName,
                'reason': 'Need a token',
                'fields': [
                  {'name': 'TOKEN', 'label': 'API Token', 'masked': true, 'required': true},
                ],
              }),
            ],
          ),
        ),
        label: (context, tab) => 'Background tasks',
      );

    await pumpWorkspace(
      tester,
      size: const Size(390, 1500),
      controller: controller,
      registry: registry,
      conversationInputCubit: inputCubit,
    );

    expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('permission_option_once')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('predefined_option_1')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('secret_input_TOKEN')), 'sk-test');
    await tester.tap(find.byKey(const Key('secret_request_save_btn')));
    await tester.pump();

    expect(inputCubit.approved, ['req-perm:once']);
    expect(inputCubit.answers.single['requestId'], 'req-question');
    expect(inputCubit.secrets.single['requestId'], 'req-secret');
    expect(tester.takeException(), isNull);
  });

  testWidgets('docks 380 wide at 1350 with a 300 sidebar and keeps the conversation at 360', (
    tester,
  ) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpWorkspace(tester, size: const Size(1350, 800), controller: controller);

    final dock = find.byKey(const Key('right_panel_dock'));
    expect(dock, findsOneWidget);
    expect(tester.getSize(dock).width, 380);
    expect(
      tester.getSize(find.byKey(const Key('conversation_content'))).width,
      greaterThanOrEqualTo(360),
    );
    // LTR: the dock is the Row's last child, at the physical right.
    expect(tester.getRect(dock).right, 1350);
  });

  testWidgets('docks by budget, gives way to the sheet, and keeps tabs across it', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));

    await pumpWorkspace(tester, size: const Size(1050, 800), controller: controller);
    expect(tester.getSize(find.byKey(const Key('right_panel_dock'))).width, 380);
    expect(tester.getSize(find.byKey(const Key('conversation_content'))).width, 360);
    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);

    tester.view.physicalSize = const Size(990, 800);
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const Key('right_panel_dock'))).width, 320);
    expect(tester.getSize(find.byKey(const Key('conversation_content'))).width, 360);

    tester.view.physicalSize = const Size(989, 800);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_dock')), findsNothing);
    expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);
    expect(tester.getSize(find.byKey(const Key('conversation_content'))).width, 679);
    expect(controller.tabs, hasLength(2));

    tester.view.physicalSize = const Size(1050, 800);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);
    expect(controller.tabs, hasLength(2));
    expect(controller.isOpen, isTrue);
  });

  testWidgets('drags the dock from 320 up to the conversation budget', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpWorkspace(tester, size: const Size(1350, 800), controller: controller);
    final handle = find.byKey(const Key('right_panel_resize_handle'));
    expect(handle, findsOneWidget);
    expect(tester.getSize(find.byKey(const Key('right_panel_dock'))).width, 380);

    // LTR: dragging toward the conversation (right) shrinks the panel.
    await tester.drag(handle, const Offset(40, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const Key('right_panel_dock'))).width, 340);
    expect(controller.width, 340);

    await tester.drag(handle, const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const Key('right_panel_dock'))).width, 320);

    // Growing has no 380 ceiling: 1040 available - 360 conversation = 680.
    await tester.drag(handle, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const Key('right_panel_dock'))).width, 620);

    await tester.drag(handle, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const Key('right_panel_dock'))).width, 680);
    expect(controller.width, 680);
    expect(
      tester.getSize(find.byKey(const Key('conversation_content'))).width,
      greaterThanOrEqualTo(360),
      reason: 'the panel stops at the conversation minimum, never past it',
    );
  });

  testWidgets('RTL mirrors the drag delta', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpWorkspace(
      tester,
      size: const Size(1350, 800),
      controller: controller,
      direction: TextDirection.rtl,
      locale: const Locale('ar'),
    );
    // RTL: the dock sits at the left edge, so pulling its conversation-side
    // handle left shrinks it exactly like the LTR drag toward the conversation.
    await tester.drag(find.byKey(const Key('right_panel_resize_handle')), const Offset(-40, 0));
    await tester.pumpAndSettle();

    expect(tester.getSize(find.byKey(const Key('right_panel_dock'))).width, 340);
  });

  testWidgets('the budget clamp stops a drag at a 360 conversation', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    // 1000 - 300 sidebar - 10 divider - 360 conversation leaves a 330 dock.
    await pumpWorkspace(tester, size: const Size(1000, 800), controller: controller);
    final dock = find.byKey(const Key('right_panel_dock'));
    expect(tester.getSize(dock).width, 330);

    await tester.drag(find.byKey(const Key('right_panel_resize_handle')), const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(dock).width, 330, reason: 'the drag never takes room from the conversation');
    expect(
      tester.getSize(find.byKey(const Key('conversation_content'))).width,
      greaterThanOrEqualTo(360),
    );
  });

  testWidgets('a drag resizes the dock without rebuilding the conversation', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    var builds = 0;
    final conversation = _BuildCounter(onBuild: () => builds++);

    await pumpWorkspace(tester, size: const Size(1350, 800), controller: controller, child: conversation);
    expect(builds, 1);

    await tester.drag(find.byKey(const Key('right_panel_resize_handle')), const Offset(40, 0));
    await tester.pumpAndSettle();

    expect(tester.getSize(find.byKey(const Key('right_panel_dock'))).width, 340);
    expect(builds, 1, reason: 'the conversation subtree stays untouched while the dock resizes');
  });

  testWidgets('hiding the pinned sidebar widens the dock and re-pinning restores the 360 conversation', (
    tester,
  ) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    // 1000 - 300 sidebar - 10 divider - 360 conversation leaves a 330 dock.
    await pumpWorkspace(tester, size: const Size(1000, 800), controller: controller);
    final dock = find.byKey(const Key('right_panel_dock'));
    final conversation = find.byKey(const Key('conversation_content'));
    expect(tester.getSize(dock).width, 330);
    expect(tester.getSize(conversation).width, 360);

    await tester.tap(find.byKey(const Key('sidebar_toggle_btn')));
    await tester.pumpAndSettle();
    expect(tester.getSize(dock).width, 380, reason: 'the freed sidebar room lets the dock reach the owner width');
    expect(tester.getSize(conversation).width, greaterThanOrEqualTo(360));

    await tester.tap(find.byKey(const Key('sidebar_toggle_btn')));
    await tester.pumpAndSettle();
    expect(tester.getSize(dock).width, 330);
    expect(tester.getSize(conversation).width, 360);
  });

  testWidgets('RTL docks the panel at the physical left', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpWorkspace(
      tester,
      size: const Size(1350, 800),
      controller: controller,
      direction: TextDirection.rtl,
      locale: const Locale('ar'),
    );

    final dock = find.byKey(const Key('right_panel_dock'));
    expect(dock, findsOneWidget);
    expect(tester.getRect(dock).left, 0);
    expect(
      tester.getCenter(find.byKey(const Key('conversation_content'))).dx,
      greaterThan(tester.getCenter(dock).dx),
    );
    expect(
      Directionality.of(tester.element(dock)),
      TextDirection.rtl,
    );
  });

  testWidgets('Escape is scoped: the docked file tab only, never the closed workspace', (
    tester,
  ) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    var outerEscapes = 0;

    await pumpWorkspace(
      tester,
      size: const Size(1350, 800),
      controller: controller,
      focusNode: focusNode,
      onEscape: () => outerEscapes++,
    );
    focusNode.requestFocus();
    await tester.pump();

    // Closed panel: the workspace installs no Escape binding, so the outer
    // navigation handler still receives the key.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(outerEscapes, 1);

    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));
    controller.open(RightPanelTab.file('b.dart'));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controller.tabs.map((tab) => tab.id), [RightPanelTab.conversationDetailsId, 'a.dart']);
    expect(outerEscapes, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controller.tabs.map((tab) => tab.id), [RightPanelTab.conversationDetailsId]);
    expect(controller.isOpen, isTrue);
    expect(outerEscapes, 1);

    // A details-only dock has no file tab to close, so Escape passes through
    // instead of dismissing the panel.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controller.isOpen, isTrue);
    expect(outerEscapes, 2);
  });

  testWidgets('native mobile presents the sheet at every width, landscape included', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpWorkspace(tester, size: const Size(844, 390), controller: controller);

    expect(find.byKey(const Key('right_panel_dock')), findsNothing);
    expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_resize_handle')), findsNothing);
  });
  testWidgets('one toggle at the window end opens and closes the dock without moving', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    await pumpWorkspace(tester, size: const Size(1350, 800), controller: controller);

    final toggle = find.byKey(const Key('right_panel_toggle_btn'));
    expect(toggle, findsOneWidget);
    expect(find.byKey(const Key('right_panel_open_btn')), findsNothing, reason: 'the app bar action is replaced');
    final closedRect = tester.getRect(toggle);
    expect(closedRect.center.dx, greaterThan(1350 / 2), reason: 'LTR window end is the right edge');

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    expect(controller.tabs, [const RightPanelTab.conversationDetails(), const RightPanelTab.files()]);
    expect(controller.activeTab, const RightPanelTab.conversationDetails());
    expect(find.byKey(const Key('right_panel_close_btn')), findsNothing, reason: 'the dock has no close of its own');
    expect(tester.getRect(toggle), closedRect, reason: 'the toggle never moves between the two states');

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_dock')), findsNothing);
    expect(tester.getRect(toggle), closedRect);
  });

  testWidgets('RTL keeps the toggle and the dock tabs clear of the macOS window buttons', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    await pumpWorkspace(
      tester,
      size: const Size(1350, 800),
      controller: controller,
      direction: TextDirection.rtl,
      locale: const Locale('ar'),
    );

    final edgeInset = RightPanelToggleButton.edgeInset(isRtl: true, isMacOS: AppPlatform.isMacOS);
    final toggleRect = tester.getRect(find.byKey(const Key('right_panel_toggle_btn')));
    expect(toggleRect.left, edgeInset, reason: 'RTL window end is the physical left');
    final stripRect = tester.getRect(find.byKey(const Key('right_panel_tab_strip')));
    expect(
      stripRect.left,
      greaterThanOrEqualTo(toggleRect.right + RightPanelToggleButton.edgeGap),
      reason: 'the tab row starts after the toggle, past the window buttons',
    );
  });

  testWidgets('a hidden dock builds no tab body, and the opening animation rebuilds neither conversation nor body', (
    tester,
  ) async {
    var bodyBuilds = 0;
    var conversationBuilds = 0;
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.conversationDetails,
        builder: (context, tab) => _BodyProbe(onBuild: () => bodyBuilds++),
        label: (context, tab) => 'Details',
      );

    await pumpWorkspace(
      tester,
      size: const Size(1350, 800),
      controller: controller,
      registry: registry,
      child: _BuildCounter(onBuild: () => conversationBuilds++),
    );
    expect(bodyBuilds, 0, reason: 'the closed dock builds no tab body');
    expect(conversationBuilds, 1);

    controller.open(const RightPanelTab.conversationDetails());
    await tester.pump();
    expect(bodyBuilds, 1);
    expect(conversationBuilds, 1);
    expect(find.byKey(const Key('panel_body_probe'), skipOffstage: false), findsOneWidget);

    // Every animation frame after the open should reuse the child host.
    await tester.pump(const Duration(milliseconds: 60));
    expect(bodyBuilds, 1, reason: 'the opening animation frame must not rebuild the tab body');
    expect(conversationBuilds, 1, reason: 'the opening animation frame must not rebuild the conversation');
    await tester.pump(const Duration(milliseconds: 60));
    expect(bodyBuilds, 1);
    expect(conversationBuilds, 1);
    await tester.pumpAndSettle();
    expect(bodyBuilds, 1);
    expect(conversationBuilds, 1);

    controller.dismiss();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('panel_body_probe'), skipOffstage: false),
      findsNothing,
      reason: 'the hidden dock drops the body',
    );
    expect(bodyBuilds, 1, reason: 'closing does not build a hidden body');

    controller.open(const RightPanelTab.conversationDetails());
    await tester.pumpAndSettle();
    expect(bodyBuilds, 2, reason: 'reopening builds the body again from the settled frame');
  });

  testWidgets('the dock width animates with the sidebar timing instead of jumping', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    await pumpWorkspace(tester, size: const Size(1350, 800), controller: controller);
    final slot = find.byKey(const Key('right_panel_dock_slot'));
    expect(tester.getSize(slot).width, 0);

    controller.open(const RightPanelTab.conversationDetails());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final halfway = tester.getSize(slot).width;
    expect(halfway, greaterThan(0));
    expect(halfway, lessThan(380), reason: 'the dock does not jump to its full width');

    await tester.pump(
      ConversationWorkspaceLayoutState.chromeAnimationDuration,
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(slot).width, 380);
  });

  testWidgets('macOS insets: the sidebar row, panel toggle, a tab and plus share one centre in both directions', (
    tester,
  ) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));

    for (final direction in <TextDirection>[TextDirection.ltr, TextDirection.rtl]) {
      await pumpWorkspace(
        tester,
        size: const Size(1350, 800),
        controller: controller,
        direction: direction,
        locale: direction == TextDirection.rtl ? const Locale('ar') : const Locale('en'),
      );
      final sidebarCenter = tester.getCenter(find.byKey(const Key('sidebar_toggle_btn'))).dy;
      expect(sidebarCenter, closeTo(SidebarBreakpoints.topRowCenter(true), 1));
      for (final key in <Key>[
        const Key('right_panel_toggle_btn'),
        const Key('right_panel_tab_a.dart'),
        const Key('right_panel_add_tab_btn'),
      ]) {
        expect(
          tester.getCenter(find.byKey(key)).dy,
          closeTo(sidebarCenter, 1),
          reason: '$key must share the sidebar row centre in $direction',
        );
      }
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('the sidebar and panel toggles keep one colour open and closed', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    await pumpWorkspace(tester, size: const Size(1350, 800), controller: controller);

    Color? iconColor(Key key) =>
        tester.widget<Icon>(find.descendant(of: find.byKey(key), matching: find.byType(Icon))).color;
    final muted = Theme.of(
      tester.element(find.byKey(const Key('right_panel_toggle_btn'))),
    ).colorScheme.onSurface.withValues(alpha: 0.6);

    expect(iconColor(const Key('sidebar_toggle_btn')), muted);
    expect(iconColor(const Key('right_panel_toggle_btn')), muted);

    await tester.tap(find.byKey(const Key('sidebar_toggle_btn')));
    await tester.pumpAndSettle();
    expect(iconColor(const Key('sidebar_toggle_btn')), muted, reason: 'only the glyph changes');

    await tester.tap(find.byKey(const Key('right_panel_toggle_btn')));
    await tester.pumpAndSettle();
    expect(iconColor(const Key('right_panel_toggle_btn')), muted, reason: 'only the glyph changes');
  });

  testWidgets('reopening the panel returns to the tab that was active when it closed', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));

    await pumpWorkspace(tester, size: const Size(1350, 800), controller: controller);
    final toggle = find.byKey(const Key('right_panel_toggle_btn'));

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(controller.isOpen, isFalse);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(controller.isOpen, isTrue);
    expect(
      controller.activeTab,
      RightPanelTab.file('a.dart'),
      reason: 'reopen restores the kept active tab instead of fronting Details',
    );
  });

  testWidgets('Details -> file -> Details and closing never remount the conversation', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));
    controller.activate(const RightPanelTab.conversationDetails());

    await pumpWorkspace(tester, size: const Size(1350, 800), controller: controller, child: const _StateProbe());
    final probe = find.byType(_StateProbe);
    final state = tester.state<_StateProbeState>(probe);

    controller.activate(RightPanelTab.file('a.dart'));
    await tester.pumpAndSettle();
    expect(
      identical(tester.state<_StateProbeState>(probe), state),
      isTrue,
      reason: 'the Escape wrapper must not remount the row when a file tab becomes active',
    );

    controller.activate(const RightPanelTab.conversationDetails());
    await tester.pumpAndSettle();
    expect(identical(tester.state<_StateProbeState>(probe), state), isTrue);

    controller.dismiss();
    await tester.pumpAndSettle();
    expect(identical(tester.state<_StateProbeState>(probe), state), isTrue);
  });

  testWidgets('the panel toggle comes and goes with the conversation without remounting it', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    final toggle = find.byKey(const Key('right_panel_toggle_btn'));
    final probe = find.byType(_StateProbe);

    // New conversation page: no toggle, and the panel is never open there.
    await pumpWorkspace(
      tester,
      size: const Size(1350, 800),
      controller: controller,
      showRightPanelToggle: false,
      child: const _StateProbe(),
    );
    final state = tester.state<_StateProbeState>(probe);
    expect(toggle, findsNothing);
    expect(find.byKey(const Key('right_panel_dock')), findsNothing);
    expect(controller.isOpen, isFalse);

    // A conversation is selected: the toggle appears.
    await pumpWorkspace(tester, size: const Size(1350, 800), controller: controller, child: const _StateProbe());
    expect(toggle, findsOneWidget);
    expect(
      identical(tester.state<_StateProbeState>(probe), state),
      isTrue,
      reason: 'the first message must not remount the conversation',
    );

    // Returning to the new conversation page: absent again, still the same State.
    await pumpWorkspace(
      tester,
      size: const Size(1350, 800),
      controller: controller,
      showRightPanelToggle: false,
      child: const _StateProbe(),
    );
    expect(toggle, findsNothing);
    expect(identical(tester.state<_StateProbeState>(probe), state), isTrue);
  });

  testWidgets('closing the dock on a file tab animates the slot width like Details', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(RightPanelTab.file('a.dart'));

    await pumpWorkspace(tester, size: const Size(1350, 800), controller: controller);
    final slot = find.byKey(const Key('right_panel_dock_slot'));
    expect(tester.getSize(slot).width, 380);

    controller.dismiss();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final halfway = tester.getSize(slot).width;
    expect(halfway, greaterThan(0));
    expect(halfway, lessThan(380), reason: 'closing on a file tab animates instead of snapping to 0');

    await tester.pump(ConversationWorkspaceLayoutState.chromeAnimationDuration);
    await tester.pumpAndSettle();
    expect(tester.getSize(slot).width, 0);
  });
}

class _StateProbe extends StatefulWidget {
  const _StateProbe();

  @override
  State<_StateProbe> createState() => _StateProbeState();
}

class _StateProbeState extends State<_StateProbe> {
  @override
  Widget build(BuildContext context) => const SizedBox.expand(key: Key('conversation_content'));
}

class _RecordingSheetInputCubit extends Cubit<ConversationInputState> implements ConversationInputCubit {
  _RecordingSheetInputCubit() : super(const ConversationInputState());

  final List<String> approved = [];
  final List<Map<String, String>> answers = [];
  final List<Map<String, Object>> secrets = [];

  @override
  Future<void> approvePendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    required String scope,
  }) async {
    approved.add('${request.requestId}:$scope');
  }

  @override
  Future<void> answerPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    required String answer,
  }) async {
    answers.add({'requestId': request.requestId, 'answer': answer});
  }

  @override
  Future<bool> submitSecretRequest({
    required DeviceSuspendedRequest request,
    required Map<String, String> values,
  }) async {
    secrets.add({'requestId': request.requestId, 'values': Map<String, String>.of(values)});
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _BodyProbe extends StatelessWidget {
  final VoidCallback onBuild;

  const _BodyProbe({required this.onBuild});

  @override
  Widget build(BuildContext context) {
    onBuild();
    return const SizedBox.expand(key: Key('panel_body_probe'));
  }
}

class _BuildCounter extends StatelessWidget {
  final VoidCallback onBuild;

  const _BuildCounter({required this.onBuild});

  @override
  Widget build(BuildContext context) {
    onBuild();
    return const SizedBox.expand(key: Key('conversation_content'));
  }
}
