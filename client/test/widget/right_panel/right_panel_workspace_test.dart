import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_sidebar_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/home/presentation/widgets/conversation_workspace_layout.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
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
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final workspace = ConversationWorkspaceLayout(
      showChrome: false,
      rightPanelController: controller,
      rightPanelTabRegistry: buildTestRightPanelRegistry(),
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

  testWidgets('drags the dock between 320 and 380', (tester) async {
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

    // Growing stops at 380 even though the pointer keeps moving.
    await tester.drag(handle, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const Key('right_panel_dock'))).width, 380);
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
