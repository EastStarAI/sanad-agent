import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/recent_conversations_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/permission_request_card.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_state_indicator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/recent/recent_conversation_row.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/recent/recent_switcher_host.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/recent/recent_switcher_machine.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/infrastructure/devices/models/device_client.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

class _TestSessionCubit extends SessionCubit {
  _TestSessionCubit({
    required super.agentCubit,
    required super.socketService,
    required super.conversationRepository,
    required super.conversationCacheRepository,
  });

  void emitState(SessionState state) {
    emit(state);
  }
}

/// Registration is all this test needs: switching the active device asks the
/// registry for a client, but the switcher never talks to that client itself.
class _StubDeviceClient implements DeviceClient, ConversationClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Mirrors `app_router._buildHomePage`: every conversation route renders the
/// same keyed page, so navigating between conversations updates the page in
/// place and the host keeps its state instead of being disposed mid-hold.
///
/// The small control is the sidebar's `Recent` affordance: the only way to open
/// the window without touching the keyboard.
/// Mirrors `app_router._buildHomePage`: every conversation route renders the
/// same keyed page, so navigating between conversations updates the page in
/// place and the host keeps its state instead of being disposed mid-hold.
///
/// [extras] is the page content a test can mount and remove — the composer's
/// permission card, a focused field — so a test can reproduce the focus state the
/// real screen leaves behind. The small control is the sidebar's `Recent`
/// affordance: the only way to open the window without touching the keyboard.
Page<void> _buildPage(GoRouterState state, ValueListenable<Widget?> extras) {
  return NoTransitionPage<void>(
    key: const ValueKey('home-router-page'),
    child: RecentSwitcherHost(
      child: Focus(
        autofocus: true,
        child: Material(
          child: ValueListenableBuilder<Widget?>(
            valueListenable: extras,
            builder: (context, extra, _) => Builder(
              builder: (context) => Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text('at:${state.uri.path}', key: const Key('route_location')),
                  TextButton(
                    key: const Key('open_switcher'),
                    onPressed: () => RecentSwitcherScope.maybeOf(context)?.openFromButton(),
                    child: const Text('recent'),
                  ),
                  if (extra != null) extra,
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The cross-device switcher driven through the real [RecentSwitcherHost].
///
/// `recent_switcher_machine_test.dart` proves the ring arithmetic in isolation.
/// These tests prove the part that machine tests cannot: that the host wires the
/// machine to the reveal timer, the router, and the lost-release guards. A jump
/// that closed the pending press (so a hold could never reveal the window), a
/// second press that navigated instead of cycling, or a missing key-up that
/// stranded the overlay all fail here.
void main() {
  const panelKey = Key('recent_switcher_panel');
  const desktopSize = Size(1200, 800);
  const compactSize = Size(400, 800);

  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late DeviceConnectionCoordinator resolver;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheStore cacheStore;
  late ConversationCacheRepository cacheRepository;
  late _TestSessionCubit sessionCubit;
  late RecentConversationsCubit recentCubit;
  late DeviceConfig device;
  late GoRouter router;

  /// Page content a test mounts and removes: the composer's permission card, a
  /// focused field. Reset between tests so one test's focus state cannot leak.
  late ValueNotifier<Widget?> pageExtras;

  Session session(String id, int day) => Session(
    id: id,
    title: 'Session $day',
    deviceId: device.id,
    createdAt: DateTime(2026, 1, day),
    updatedAt: DateTime(2026, 1, day),
    lastMessageAt: DateTime(2026, 1, day),
  );

  setUp(() async {
    pageExtras = ValueNotifier<Widget?>(null);
    socket = FakeSanadSocketService()..setConnected(true);
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilities = DeviceCapabilitiesStore(resolver);
    conversationRepository = FakeConversationRepository();
    device = DeviceConfig(
      id: 'device-1',
      name: 'Sanad Desktop',
      metadata: const {'is_local_reachable': true, 'preferred_connection_scope': 'local'},
      isOnline: true,
    );
    agentRepository.seedAgents([device], activeAgentId: device.id);
    agentCubit.emitState(DeviceActive(activeAgent: device, agents: [device]));

    cacheStore = ConversationCacheStore();
    cacheRepository = ConversationCacheRepository(cache: cacheStore, transport: conversationRepository);

    // Newest first: s1 (oldest) … s4 (newest), so the ring is s4, s3, s2, s1.
    final sessions = [session('s1', 1), session('s2', 2), session('s3', 3), session('s4', 4)];
    conversationRepository.seedSessions(device, sessions);

    sessionCubit = _TestSessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    cacheStore.setActiveDevice(device.id);
    for (final each in sessions) {
      cacheStore.applySessionCreated(device.id, each);
    }
    // s2 starts selected, which is index 2 of the ring: the forward neighbour is
    // s1 (index 3) and a second press wraps to s4 (index 0).
    await sessionCubit.selectSession(sessions[1]);

    recentCubit = RecentConversationsCubit(
      repository: conversationRepository,
      cacheRepository: cacheRepository,
      deviceCubit: agentCubit,
    );

    router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(path: '/home', pageBuilder: (context, state) => _buildPage(state, pageExtras)),
        GoRoute(
          path: '/conversations/:deviceId/:sessionId',
          pageBuilder: (context, state) => _buildPage(state, pageExtras),
        ),
        // A page that is not the shell, the way Settings, search, or a dialog
        // sits above it: the host keeps running underneath while it is not the
        // current route.
        GoRoute(
          path: '/settings',
          pageBuilder: (context, state) => NoTransitionPage<void>(
            key: const ValueKey('settings-router-page'),
            child: Material(
              child: Center(
                child: Text('settings', key: const Key('settings_location')),
              ),
            ),
          ),
        ),
      ],
    );
    await Future<void>.delayed(Duration.zero);
  });

  tearDown(() async {
    pageExtras.dispose();
    router.dispose();
    await recentCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    socket.dispose();
  });

  /// Mirrors `app_router._buildHomePage`: every conversation route renders the
  /// same keyed page, so navigating between conversations updates the page in
  /// place and the host keeps its state instead of being disposed mid-hold.
  Future<void> pumpSwitcher(WidgetTester tester, {Size size = desktopSize}) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await pumpTestApp(
      tester,
      router: router,
      child: const SizedBox.shrink(),
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      recentConversationsCubit: recentCubit,
      conversationCacheRepository: cacheRepository,
      conversationRepository: conversationRepository,
    );
    // Autofocus lands on the frame after the first build.
    await tester.pump();
    await tester.pump();
  }

  /// The mounted host page location, proving exactly one page is alive.
  String location(WidgetTester tester) {
    final found = tester
        .widgetList<Text>(find.byKey(const Key('route_location')))
        .map((text) => text.data!)
        .toList(growable: false);
    expect(found, hasLength(1), reason: 'exactly one home page must be mounted');
    return found.single.substring('at:'.length);
  }

  String route(String sessionId) => '/conversations/device-1/$sessionId';

  /// Pumps zero-duration frames until [predicate] holds, so pending timers never
  /// fire by accident.
  Future<void> waitFor(WidgetTester tester, bool Function() predicate, {required String reason}) async {
    for (var attempt = 0; attempt < 30; attempt++) {
      if (predicate()) return;
      await tester.pump();
    }
    fail('Timed out waiting for: $reason');
  }

  /// The one highlighted row, by conversation id.
  String highlighted(WidgetTester tester) {
    final rows = tester
        .widgetList<RecentConversationRow>(find.byType(RecentConversationRow))
        .where((row) => row.isHighlighted)
        .toList(growable: false);
    expect(rows, hasLength(1), reason: 'exactly one row must be highlighted');
    return rows.single.entry.conversationId;
  }

  Future<void> pressTab(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }

  Future<void> pressCtrlTab(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await pressTab(tester);
  }

  Future<void> pressCtrlShiftTab(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await pressTab(tester);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  }

  Future<void> releaseCtrl(WidgetTester tester) async {
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  /// Holds the chord long enough for the reveal timer to open the window.
  Future<void> holdUntilRevealed(WidgetTester tester) async {
    await pressCtrlTab(tester);
    await tester.pump(RecentSwitcherMachine.revealDelay + const Duration(milliseconds: 40));
    expect(find.byKey(panelKey), findsOneWidget, reason: 'holding past the reveal delay must open the window');
  }

  testWidgets('a quick tap navigates and never opens the window', (tester) async {
    await pumpSwitcher(tester);
    expect(location(tester), '/home');

    await pressCtrlTab(tester);
    await waitFor(tester, () => location(tester) == route('s1'), reason: 'the quick tap to navigate to s1');

    expect(find.byKey(panelKey), findsNothing);

    // Releasing before the hold delay adds nothing: no window, no second jump.
    await releaseCtrl(tester);
    expect(find.byKey(panelKey), findsNothing);
    expect(location(tester), route('s1'));
  });

  testWidgets('holding the chord opens the window and releasing commits the highlight', (tester) async {
    await pumpSwitcher(tester);

    await pressCtrlTab(tester);
    await waitFor(tester, () => location(tester) == route('s1'), reason: 'the jump half of the hold');
    expect(find.byKey(panelKey), findsNothing);

    // Still inside the reveal delay: the window is not up yet.
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(panelKey), findsNothing);

    // Past the delay the same hold opens the window on the jumped entry.
    await tester.pump(RecentSwitcherMachine.revealDelay + const Duration(milliseconds: 40));
    expect(find.byKey(panelKey), findsOneWidget);
    expect(highlighted(tester), 's1');

    // Repeated presses cycle inside the window instead of navigating.
    await pressTab(tester);
    expect(highlighted(tester), 's4');
    expect(location(tester), route('s1'));

    // Releasing Ctrl opens the highlighted conversation.
    await releaseCtrl(tester);
    expect(find.byKey(panelKey), findsNothing);
    expect(location(tester), route('s4'));
  });

  testWidgets('a second press opens the window and cycles instead of navigating', (tester) async {
    await pumpSwitcher(tester);

    await pressCtrlTab(tester);
    await waitFor(tester, () => location(tester) == route('s1'), reason: 'the first press to jump to s1');

    // Second press inside the hold delay: it opens the window one step further
    // and must never navigate on its own.
    await pressTab(tester);
    expect(find.byKey(panelKey), findsOneWidget);
    expect(highlighted(tester), 's4');
    expect(location(tester), route('s1'));

    await pressTab(tester);
    expect(highlighted(tester), 's3');
    expect(location(tester), route('s1'));

    await releaseCtrl(tester);
    expect(location(tester), route('s3'));
  });

  testWidgets('Ctrl+Shift+Tab steps backwards and plain Tab does not open the window', (tester) async {
    await pumpSwitcher(tester);

    // Plain Tab is focus traversal, not the switcher chord.
    await pressTab(tester);
    expect(find.byKey(panelKey), findsNothing);
    expect(location(tester), '/home');

    await pressCtrlShiftTab(tester);
    await waitFor(tester, () => location(tester) == route('s3'), reason: 'Ctrl+Shift+Tab to move to the previous entry');
    expect(find.byKey(panelKey), findsNothing);

    await releaseCtrl(tester);
    expect(location(tester), route('s3'));
  });

  testWidgets('Enter confirms the highlighted conversation', (tester) async {
    await pumpSwitcher(tester);

    await holdUntilRevealed(tester);
    await pressTab(tester);
    expect(highlighted(tester), 's4');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(find.byKey(panelKey), findsNothing);
    await waitFor(tester, () => location(tester) == route('s4'), reason: 'Enter to open the highlighted conversation');

    // The release that eventually arrives must not commit a second time.
    await releaseCtrl(tester);
    expect(location(tester), route('s4'));
  });

  testWidgets('Escape cancels without changing the open conversation', (tester) async {
    await pumpSwitcher(tester);

    await holdUntilRevealed(tester);
    await pressTab(tester);
    expect(highlighted(tester), 's4');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(find.byKey(panelKey), findsNothing);
    expect(location(tester), route('s1'));

    // A late release must not resurrect the cancelled highlight.
    await releaseCtrl(tester);
    expect(location(tester), route('s1'));
  });

  testWidgets('a lost key-up closes the window when the window loses focus', (tester) async {
    await pumpSwitcher(tester);

    await holdUntilRevealed(tester);
    await pressTab(tester);
    expect(highlighted(tester), 's4');
    expect(location(tester), route('s1'));

    // The user alt-tabs away while still holding Ctrl: the key-up is delivered
    // to the other window and never reaches this one.
    await sendLifecycle(tester, AppLifecycleState.inactive);

    expect(find.byKey(panelKey), findsNothing, reason: 'window blur must dismiss the overlay');
    expect(location(tester), route('s1'), reason: 'a lost release must never commit the highlight');

    await sendLifecycle(tester, AppLifecycleState.resumed);
    expect(find.byKey(panelKey), findsNothing);
    expect(location(tester), route('s1'));
  });

  testWidgets('a lost key-up closes the window when focus leaves the shell', (tester) async {
    await pumpSwitcher(tester);

    await holdUntilRevealed(tester);
    await pressTab(tester);
    expect(highlighted(tester), 's4');

    // Something outside the host subtree (a dialog, another field) takes focus.
    FocusManager.instance.primaryFocus?.unfocus();
    // The focus manager resolves the new primary focus a microtask later.
    await tester.pump();
    await tester.pump();

    expect(find.byKey(panelKey), findsNothing, reason: 'focus loss must dismiss the overlay');
    expect(location(tester), route('s1'), reason: 'a lost release must never commit the highlight');
  });

  testWidgets('a lost key-up closes the window at the bounded timeout', (tester) async {
    await pumpSwitcher(tester);

    // The fallback exists for platforms that report no focus loss at all, so it
    // must never be a multi-second wait.
    expect(
      RecentSwitcherHostState.lostReleaseTimeout,
      lessThanOrEqualTo(const Duration(seconds: 1)),
      reason: 'a lost release must not leave a stale overlay on screen',
    );

    await holdUntilRevealed(tester);
    await pressTab(tester);
    expect(highlighted(tester), 's4');

    // Every press restarts the deadline, so a press near the end keeps it open.
    await tester.pump(RecentSwitcherHostState.lostReleaseTimeout - const Duration(milliseconds: 100));
    await pressTab(tester);
    expect(find.byKey(panelKey), findsOneWidget);
    await tester.pump(RecentSwitcherHostState.lostReleaseTimeout - const Duration(milliseconds: 100));
    expect(find.byKey(panelKey), findsOneWidget, reason: 'a fresh press must restart the deadline');

    // Nothing else arrives: the guard dismisses without committing.
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(panelKey), findsNothing, reason: 'the bounded timeout must dismiss the overlay');
    expect(location(tester), route('s1'), reason: 'a lost release must never commit the highlight');
  });

  testWidgets('focus loss closes the window on the next frame, not after the timeout', (tester) async {
    await pumpSwitcher(tester);

    await holdUntilRevealed(tester);
    await pressTab(tester);
    expect(highlighted(tester), 's4');

    // One lifecycle notification is enough: the overlay must not wait for the
    // bounded fallback while the user is looking at a window they left.
    await sendLifecycle(tester, AppLifecycleState.inactive);
    expect(find.byKey(panelKey), findsNothing, reason: 'focus loss must dismiss the overlay immediately');
    expect(location(tester), route('s1'), reason: 'a lost release must never commit the highlight');

    // And nothing brings it back while the app is away or when it returns.
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(panelKey), findsNothing);
    await sendLifecycle(tester, AppLifecycleState.resumed);
    expect(find.byKey(panelKey), findsNothing);
    expect(location(tester), route('s1'));
  });

  testWidgets('the pointer affordance opens the window and Esc cancels without a modifier', (tester) async {
    await pumpSwitcher(tester);

    await tester.tap(find.byKey(const Key('open_switcher')));
    await tester.pump();
    expect(find.byKey(panelKey), findsOneWidget);
    expect(highlighted(tester), 's2');

    // A pointer-opened window is not driven by a held key, so the keyboard
    // fallback must not take it away.
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(panelKey), findsOneWidget);

    // Esc cancels with no modifier down at all.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(find.byKey(panelKey), findsNothing);
    expect(location(tester), '/home');
  });

  testWidgets('a Ctrl release does not dismiss a window the pointer opened', (tester) async {
    await pumpSwitcher(tester);

    await tester.tap(find.byKey(const Key('open_switcher')));
    await tester.pump();
    expect(find.byKey(panelKey), findsOneWidget);

    // Only a chord press puts the window under the modifier's control. A window
    // the pointer opened must ignore a stray Ctrl press and release — the shell
    // may consume a shortcut, or the user may press Ctrl out of habit — instead
    // of treating it as the commit that ends a hold.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(find.byKey(panelKey), findsOneWidget, reason: 'only a chord press arms the release');
    expect(location(tester), '/home', reason: 'a stray release must not commit the highlight');
  });

  testWidgets('the window renders the sidebar conversation-state vocabulary for a waiting session', (tester) async {
    await pumpSwitcher(tester);

    await tester.tap(find.byKey(const Key('open_switcher')));
    await tester.pump();
    expect(find.byKey(panelKey), findsOneWidget);
    expect(highlighted(tester), 's2');

    // The same widget the sidebar rows use, driven by the same cubit slice, so
    // a question in the window is indistinguishable from a question in the list.
    sessionCubit.emitState(
      sessionCubit.state.copyWith(
        attentionStates: {
          device.id: {
            's2': _attention(
              's2',
              SessionExecutionState.running,
              request: _request('s2', toolName: 'system_ask_user'),
            ),
          },
        },
      ),
    );
    await tester.pump();

    expect(
      find.descendant(of: find.byKey(panelKey), matching: find.byType(ConversationStateIndicator)),
      findsWidgets,
      reason: 'the window must use the shared indicator, not its own glyph',
    );
    expect(
      find.descendant(of: find.byKey(panelKey), matching: find.byIcon(Icons.help_outline)),
      findsOneWidget,
      reason: 'a session waiting for the user must read as a question in the window',
    );

    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pump();
  });

  testWidgets('Esc cancels the highlighted entry while the app still believes Ctrl is held', (tester) async {
    await pumpSwitcher(tester);

    // The desktop grabbed the chord: no key-up ever reaches this window, so the
    // machine still holds a pending modifier and the window stays open.
    await holdUntilRevealed(tester);
    await pressTab(tester);
    expect(highlighted(tester), 's4');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(find.byKey(panelKey), findsNothing);
    expect(location(tester), route('s1'));

    // The release that finally arrives late must not resurrect the highlight.
    await releaseCtrl(tester);
    expect(location(tester), route('s1'));
  });

  testWidgets('Esc clears a pending press before the window opens', (tester) async {
    await pumpSwitcher(tester);

    // A quick tap navigates and leaves the press pending, waiting for either a
    // release or a longer hold.
    await pressCtrlTab(tester);
    await waitFor(tester, () => location(tester) == route('s1'), reason: 'the quick tap to jump');
    expect(find.byKey(panelKey), findsNothing);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    // The pending press is gone, so holding longer cannot open the window.
    await tester.pump(RecentSwitcherMachine.revealDelay + const Duration(milliseconds: 40));
    expect(find.byKey(panelKey), findsNothing);

    await releaseCtrl(tester);
    expect(location(tester), route('s1'));
  });

  testWidgets('an unresolved workspace never renders its identifier in a row', (tester) async {
    const opaqueId = 'c4963f85-df10-4897-90f-8c5addec8cf2';
    final unresolved = Session(
      id: 's-opaque',
      title: 'Probe 440 run',
      deviceId: device.id,
      workspaceId: opaqueId,
      workspaceName: opaqueId,
      createdAt: DateTime(2026, 1, 6),
      updatedAt: DateTime(2026, 1, 6),
      lastMessageAt: DateTime(2026, 1, 6),
    );
    final folderOnly = Session(
      id: 's-folder',
      title: 'Probe 440 rerun',
      deviceId: device.id,
      workspaceId: opaqueId,
      workspaceName: opaqueId,
      workspacePath: '/home/sanad/projects/prompt-test',
      createdAt: DateTime(2026, 1, 7),
      updatedAt: DateTime(2026, 1, 7),
      lastMessageAt: DateTime(2026, 1, 7),
    );
    conversationRepository.seedSessions(device, [unresolved, folderOnly]);
    cacheStore.applySessionCreated(device.id, unresolved);
    cacheStore.applySessionCreated(device.id, folderOnly);

    await pumpSwitcher(tester);
    await holdUntilRevealed(tester);

    // Neither surface may print the id; the resolved folder is the label.
    expect(find.textContaining(opaqueId), findsNothing);
    expect(find.textContaining('prompt-test'), findsOneWidget);
  });

  testWidgets('releasing Ctrl opens a conversation owned by another device', (tester) async {
    // A second online device appears with the newest conversation of the ring.
    final second = DeviceConfig(
      id: 'device-2',
      name: 'Remote Mac',
      metadata: const {'is_local_reachable': false, 'preferred_connection_scope': 'cloud'},
      isOnline: true,
    );
    final remote = Session(
      id: 'r1',
      title: 'Remote chat',
      deviceId: second.id,
      createdAt: DateTime(2026, 1, 5),
      updatedAt: DateTime(2026, 1, 5),
      lastMessageAt: DateTime(2026, 1, 5),
    );
    conversationRepository.seedSessions(second, [remote]);
    cacheStore.applySessionCreated(second.id, remote);
    agentRepository.seedAgents([device, second], activeAgentId: device.id);
    agentClientRegistry.registerClient(second.id, _StubDeviceClient());
    agentCubit.emitState(DeviceActive(activeAgent: device, agents: [device, second]));

    await pumpSwitcher(tester);
    expect(recentCubit.state.windowItems.first.conversationId, 'r1');

    await holdUntilRevealed(tester);
    await pressTab(tester);
    expect(highlighted(tester), 'r1');

    await releaseCtrl(tester);
    await waitFor(
      tester,
      () => location(tester) == '/conversations/device-2/r1',
      reason: 'the highlighted conversation to open on its own device',
    );
    expect(find.byKey(panelKey), findsNothing);
    final active = agentCubit.state;
    expect(active is DeviceActive ? active.activeAgent.id : null, 'device-2');
  });

  testWidgets('the window renders a top panel on desktop and a bottom sheet when compact', (tester) async {
    await pumpSwitcher(tester, size: desktopSize);

    await holdUntilRevealed(tester);
    final desktopRect = tester.getRect(find.byKey(panelKey));
    expect(desktopRect.top, 96);
    expect(desktopRect.width, 560);

    // Resize the view, not just the layout surface: `MediaQuery` must report the
    // compact width, exactly as it does when a small window is resized.
    tester.view.physicalSize = compactSize;
    await tester.pump();

    expect(find.byKey(panelKey), findsOneWidget, reason: 'only one presentation exists at a time');
    final compactRect = tester.getRect(find.byKey(panelKey));
    expect(compactRect.bottom, compactSize.height);
    expect(compactRect.width, compactSize.width);
    expect(compactRect.top, greaterThan(compactSize.height / 2), reason: 'the compact surface is a bottom sheet');

    await releaseCtrl(tester);
  });

  testWidgets('opening the window shows conversations the store holds while the device registry is empty', (tester) async {
    await pumpSwitcher(tester);

    // The registry is between states (startup, a reconnect, an inventory fetch)
    // and reports no agents. The conversations are still in the store and the
    // sidebar still lists them, so the window must show them too: an empty
    // projection here reads as "no conversations" while the daemon holds three.
    agentCubit.emitState(DeviceLoading());
    await tester.pump();

    await tester.tap(find.byKey(const Key('open_switcher')));
    await tester.pump();

    expect(find.byKey(panelKey), findsOneWidget);
    expect(
      find.byType(RecentConversationRow),
      findsNWidgets(4),
      reason: 'a session in the store is a row in the window, whatever the registry says',
    );
  });

  testWidgets('the chord opens the window after an answered permission card drops focus', (tester) async {
    pageExtras.value = PermissionRequestCard(
      request: _request('s2'),
      borderColor: Colors.grey,
    );
    await pumpSwitcher(tester);

    // The card takes focus when it appears, exactly as the composer's card does.
    final cardNode = tester
        .widgetList<Focus>(
          find.descendant(
            of: find.byType(PermissionRequestCard),
            matching: find.byType(Focus),
          ),
        )
        .map((focus) => focus.focusNode)
        .whereType<FocusNode>()
        .firstWhere((node) => node.hasFocus);
    expect(cardNode.hasFocus, isTrue, reason: 'the card owns focus while it is waiting');

    // While it owns focus the chord already works; the window must keep working
    // once the request is answered.
    await holdUntilRevealed(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await releaseCtrl(tester);
    expect(find.byKey(panelKey), findsNothing);

    // Answered: the card is removed and the shell is left with nothing focused.
    pageExtras.value = null;
    await tester.pump();
    await tester.pump();

    await pressCtrlTab(tester);
    await tester.pump(RecentSwitcherMachine.revealDelay + const Duration(milliseconds: 40));
    expect(
      find.byKey(panelKey),
      findsOneWidget,
      reason: 'a shell with no focused widget must still answer the chord',
    );
    expect(find.byType(RecentConversationRow), findsWidgets);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await releaseCtrl(tester);
  });

  testWidgets('a focused composer field keeps its typing and plain Tab', (tester) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    pageExtras.value = TextField(controller: controller, focusNode: focusNode);
    await pumpSwitcher(tester);

    focusNode.requestFocus();
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);

    // The host claims the modifier chord only: a letter and a plain Tab still
    // belong to the field, so composing a message is unchanged.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await pressTab(tester);
    expect(find.byKey(panelKey), findsNothing);
    expect(location(tester), '/home');

    // And the chord still reaches the shell from that same focused field.
    await holdUntilRevealed(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await releaseCtrl(tester);
    expect(find.byKey(panelKey), findsNothing);
  });

  testWidgets('an auto-repeated Tab is a held key, not a second press', (tester) async {
    await pumpSwitcher(tester);
    await holdUntilRevealed(tester);
    expect(highlighted(tester), 's1', reason: 'the hold opens the window on the entry it jumped to');

    // A fresh press is one press and steps the ring once.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(highlighted(tester), 's4');

    // The platform now repeats that same held key. A repeat is not another
    // press, so the highlight must not move again.
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(highlighted(tester), 's4', reason: 'auto-repeat is not a second press');

    await tester.sendKeyUpEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(find.byKey(panelKey), findsOneWidget, reason: 'the window stays open for the release');

    await releaseCtrl(tester);
    await waitFor(tester, () => location(tester) == route('s4'), reason: 'the release to commit the highlight');
  });

  testWidgets('a route pushed above the shell keeps the chord', (tester) async {
    await pumpSwitcher(tester);

    unawaited(router.push('/settings'));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('settings_location')), findsOneWidget);

    // The shell is no longer the current route, so the chord belongs to the
    // surface the user is looking at: it must not reveal a window behind it.
    await pressCtrlTab(tester);
    await tester.pump(RecentSwitcherMachine.revealDelay + const Duration(milliseconds: 40));
    expect(find.byKey(panelKey), findsNothing, reason: 'a pushed route keeps its keys');
    await releaseCtrl(tester);
    expect(find.byKey(panelKey), findsNothing);

    // Back on the shell the chord answers again: the gate is the current route,
    // not a one-way switch.
    router.pop();
    await tester.pump();
    await tester.pump();
    await holdUntilRevealed(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await releaseCtrl(tester);
    expect(find.byKey(panelKey), findsNothing);
  });
}

/// Delivers a real `flutter/lifecycle` notification, the same message the
/// platform sends when the window loses or regains focus.
Future<void> sendLifecycle(WidgetTester tester, AppLifecycleState state) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.lifecycle.name,
    const StringCodec().encodeMessage(state.toString()),
    (_) {},
  );
  await tester.pump();
}

SessionAttentionState _attention(
  String sessionId,
  SessionExecutionState state, {
  DeviceSuspendedRequest? request,
}) => SessionAttentionState(
  sessionId: sessionId,
  executionSnapshot: SessionExecutionSnapshot(
    sessionId: sessionId,
    state: state,
    workItemId: state == SessionExecutionState.idle ? null : 'work-$sessionId',
    requestId: state == SessionExecutionState.idle ? null : 'request-$sessionId',
    revision: 1,
    updatedAt: null,
  ),
  runtimeNotice: null,
  pendingSuspendedRequest: request,
);

DeviceSuspendedRequest _request(String sessionId, {String toolName = 'shell'}) =>
    DeviceSuspendedRequest(
      requestId: 'permission-$sessionId',
      sessionId: sessionId,
      toolName: toolName,
      permissionClass: 'workspace_write',
      scope: 'workspace',
      workspaceId: null,
      workspaceName: null,
      workspacePath: null,
      toolInput: const {},
      tool: const {},
    );
