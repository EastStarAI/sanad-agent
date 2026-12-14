import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../../../../core/navigation/app_routes.dart';
import '../../../../../utils/app_platform.dart';
import '../../../../devices/domain/models/device_config.dart';
import '../../../../devices/presentation/bloc/device_cubit.dart';
import '../../../../devices/presentation/bloc/device_state.dart';
import '../../../domain/models/recent_conversation.dart';
import '../../bloc/recent_conversations_cubit.dart';
import '../../bloc/session_cubit.dart';
import 'recent_switcher_machine.dart';
import 'recent_switcher_overlay.dart';

/// Hosts the cross-device switcher: shortcuts, reveal/commit wiring, and the
/// overlay itself.
///
/// The keyboard contract follows the reference desktop client and VS Code:
/// a quick `Ctrl+Tab` jumps immediately, holding it past
/// [RecentSwitcherMachine.revealDelay] (or pressing `Tab` again while `Ctrl` is
/// down) reveals the window, releasing `Ctrl` commits the highlighted
/// conversation, `Enter` commits, and `Esc` cancels.
///
/// Every one of those keys is claimed by the host's global key handler, which
/// runs before the focus system sees the event. The chord therefore opens the
/// window whatever the focus happens to be — a focused composer field, a focused
/// permission card, a dialog, or a shell where the widget that held focus has
/// just been removed — instead of depending on the focused node's ancestor chain
/// reaching this subtree. Only the modifier chords and `Esc` are claimed, and
/// only while the shell's own route is the current one, so typing in the
/// composer and any surface pushed above the shell keep their keys.
///
/// A quick tap navigates without closing the pending press, so the same hold
/// that started it can still reveal the window: the machine stays pending until
/// the release, a second press, or one of the guards below resolves it. Only a
/// window the chord opened answers to the modifier, so a stray release cannot
/// dismiss one the pointer opened.
///
/// A release that never arrives is recovered by three independent guards, all
/// of which dismiss the window without committing: the app leaving the
/// foreground (window blur, minimize, or a backgrounded app), the host subtree
/// losing keyboard focus, and a bounded [lostReleaseTimeout] while `Ctrl` is
/// still held. The two confirmed-focus-loss guards close on the same frame; the
/// timeout is the last resort for a platform that reports neither, so it is
/// short enough that a stale overlay never survives a glance away.
///
/// `Esc` cancels whatever the switcher is holding, open window or pending press,
/// and never depends on the modifier still being down: when a desktop grabs the
/// chord the Client may never see the key-up, so the user needs an escape that
/// works in that state.
class RecentSwitcherHost extends StatefulWidget {
  final Widget child;

  const RecentSwitcherHost({super.key, required this.child});

  @override
  State<RecentSwitcherHost> createState() => RecentSwitcherHostState();
}

class RecentSwitcherHostState extends State<RecentSwitcherHost> with WidgetsBindingObserver {
  /// How long a keyboard-opened window may wait for a release that never comes.
  ///
  /// The window is driven by a held modifier, so once the user has stopped
  /// pressing keys the only sane outcome for a missing key-up is to dismiss
  /// without navigating. This is the fallback for a platform that reports no
  /// focus loss at all; every press restarts it. It stays at or below one second
  /// on purpose: a grabbed chord must not leave a stale overlay on screen.
  static const Duration lostReleaseTimeout = Duration(milliseconds: 900);

  final RecentSwitcherMachine _machine = RecentSwitcherMachine();
  bool _tabHeld = false;
  Timer? _revealTimer;
  Timer? _lostReleaseTimer;

  RecentConversationsCubit get _cubit => context.read<RecentConversationsCubit>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _revealTimer?.cancel();
    _lostReleaseTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Window blur, minimize, hide, or a backgrounded app: the key-up is
    // delivered to another window, so this one must not wait for it.
    if (state == AppLifecycleState.resumed) return;
    _abandon();
  }

  /// The host subtree lost keyboard focus: a dialog, a pushed route, or a field
  /// outside the shell took it, so the held chord can no longer be observed.
  void _onHostFocusChanged(bool hasFocus) {
    if (hasFocus) return;
    _abandon();
  }

  // ---------------------------------------------------------------------------
  // Public entry points
  // ---------------------------------------------------------------------------

  /// Opens the window from a pointer affordance (the sidebar control).
  Future<void> openFromButton() async {
    if (_machine.isOpen) return;
    _cancelReveal();
    _tabHeld = false;
    final items = _cubit.state.windowItems;
    final selected = _selectedIndex(items);
    setState(() => _machine.openAt(selected < 0 ? 0 : selected, items.length));
    await _cubit.refreshAll();
  }

  /// Advances the switcher for one `Ctrl+Tab` (`direction = 1`) or
  /// `Ctrl+Shift+Tab` (`direction = -1`) key-down.
  void handleTabDown(int direction) {
    final items = _cubit.state.windowItems;
    if (items.length < 2) {
      // One conversation cannot be switched to, and an empty projection is not
      // "no conversations": a press is evidence the user expected a list, so
      // ask the devices again instead of dropping the press silently.
      unawaited(_cubit.refreshAll());
      return;
    }
    _tabHeld = true;

    final wasOpen = _machine.isOpen;
    final jump = _machine.tabDown(
      direction: direction,
      count: items.length,
      selectedIndex: _selectedIndex(items),
    );
    setState(() {});

    if (jump != null) {
      // A quick tap navigates now, but the press stays pending in the machine so
      // the same hold can still reveal the window and a second press can cycle
      // instead of navigating again.
      unawaited(_navigateToIndex(jump));
      _scheduleReveal();
      return;
    }
    if (!_machine.isOpen) return;

    // A second press opened the window one step further; a later press cycled
    // inside it. Neither navigates, and neither re-queries the devices: the
    // list was refreshed when the window opened.
    _cancelReveal();
    _armLostReleaseGuard();
    if (!wasOpen) unawaited(_cubit.refreshAll());
  }

  // ---------------------------------------------------------------------------
  // Keyboard
  // ---------------------------------------------------------------------------

  bool _onHardwareKey(KeyEvent event) {
    if (event is KeyUpEvent) {
      if (!_isModifierKey(event.logicalKey)) return false;
      // Only a press the chord opened is committed by its release. A window the
      // pointer opened is not under the modifier's control: a stray `Ctrl`
      // press and release (a shortcut the shell consumed, a habit) must leave it
      // where the user put it, dismissed only by `Esc`, a row, or the barrier.
      if (!_tabHeld) return false;
      _tabHeld = false;
      _cancelReveal();
      _cancelLostReleaseGuard();
      final target = _machine.releaseModifier();
      if (target == null) {
        setState(() {});
        return false;
      }
      setState(() {});
      unawaited(_commitIndex(target));
      return true;
    }

    if (event is! KeyDownEvent) return false;

    // The chord is claimed here, before the focus system dispatches it: a held
    // modifier plus `Tab` is the shell's, never the focused field's. Auto-repeat
    // arrives as [KeyRepeatEvent], so it is not a second press. A pushed route or
    // a dialog is the surface the user is looking at, so it keeps its keys: the
    // shell's window would be revealed behind it while still committing on
    // release.
    if (event.logicalKey == LogicalKeyboardKey.tab &&
        HardwareKeyboard.instance.isControlPressed &&
        (ModalRoute.of(context)?.isCurrent ?? true)) {
      handleTabDown(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
      return true;
    }

    // Esc is the escape hatch for a chord the desktop grabbed: it cancels an
    // open window and a press that never got its release, and it never asks
    // whether the modifier is still down.
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (!_machine.isOpen && !_machine.isPending) return false;
      _close();
      return true;
    }

    if (!_machine.isOpen) return false;
    if (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      final target = _machine.confirm();
      setState(() {});
      if (target != null) unawaited(_commitIndex(target));
      return true;
    }
    return false;
  }

  /// The switcher is driven by `Ctrl` on every platform: macOS reserves
  /// `Cmd+Tab` for application switching, exactly like the reference client.
  static bool _isModifierKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.control ||
      key == LogicalKeyboardKey.controlLeft ||
      key == LogicalKeyboardKey.controlRight;

  void _scheduleReveal() {
    _revealTimer?.cancel();
    _revealTimer = Timer(RecentSwitcherMachine.revealDelay, () {
      if (!mounted || !_tabHeld) return;
      if (!_machine.revealIfHeld()) return;
      setState(() {});
      _armLostReleaseGuard();
      unawaited(_cubit.refreshAll());
    });
  }

  void _cancelReveal() {
    _revealTimer?.cancel();
    _revealTimer = null;
  }

  /// Arms the bounded fallback for a keyboard-opened window.
  ///
  /// Only a held `Ctrl` can lose its release, so a window opened by the pointer
  /// affordance never arms this: pointer dismissal stays explicit.
  void _armLostReleaseGuard() {
    _cancelLostReleaseGuard();
    if (!_tabHeld) return;
    _lostReleaseTimer = Timer(lostReleaseTimeout, () {
      if (!mounted) return;
      _abandon();
    });
  }

  void _cancelLostReleaseGuard() {
    _lostReleaseTimer?.cancel();
    _lostReleaseTimer = null;
  }

  /// Dismisses the window and forgets the pending press without committing.
  ///
  /// This is what every lost-release guard calls, so recovery can never change
  /// the open conversation.
  void _abandon() {
    if (!mounted) return;
    if (!_machine.isOpen && !_machine.isPending) return;
    _close();
  }

  void _close() {
    _cancelReveal();
    _cancelLostReleaseGuard();
    _tabHeld = false;
    if (!mounted) {
      _machine.cancel();
      return;
    }
    setState(_machine.cancel);
  }

  // ---------------------------------------------------------------------------
  // Navigation
  // ---------------------------------------------------------------------------

  /// Resolves [index] against the current window list, or null when the list is
  /// empty.
  RecentConversation? _entryAt(int index) {
    final items = _cubit.state.windowItems;
    if (items.isEmpty) return null;
    return items[_machine.clampIndex(index)];
  }

  /// Commits [index] and closes the window.
  Future<void> _commitIndex(int index) async {
    final entry = _entryAt(index);
    _close();
    if (entry == null) return;
    await _openEntry(entry);
  }

  /// Navigates to [index] while keeping the pending press alive, which is what a
  /// quick tap does before the hold window may open.
  Future<void> _navigateToIndex(int index) async {
    final entry = _entryAt(index);
    if (entry == null) return;
    await _openEntry(entry);
  }

  Future<void> _openEntry(RecentConversation entry) async {
    if (!mounted) return;
    final device = _deviceFor(entry.deviceId);
    if (device == null || !device.isOnline) return;

    final sessionCubit = context.read<SessionCubit>();
    final deviceCubit = context.read<DeviceCubit>();
    final selected = sessionCubit.state.selectedSession;
    if (selected?.id == entry.session.id && selected?.deviceId == device.id) {
      return;
    }

    final activeId = switch (deviceCubit.state) {
      DeviceActive(:final activeAgent) => activeAgent.id,
      _ => null,
    };
    if (activeId != device.id) {
      await sessionCubit.switchActiveDevice(device);
    }
    await sessionCubit.selectSession(entry.session);
    if (!mounted) return;
    context.go(AppRoutes.sessionLocation(device.id, entry.session.id));
  }

  DeviceConfig? _deviceFor(String deviceId) {
    final devices = switch (context.read<DeviceCubit>().state) {
      DeviceActive(:final agents, :final activeAgent) => agents.isEmpty ? <DeviceConfig>[activeAgent] : agents,
      DeviceNoActive(:final agents) => agents,
      _ => const <DeviceConfig>[],
    };
    for (final device in devices) {
      if (device.id == deviceId) return device;
    }
    return null;
  }

  int _selectedIndex(List<RecentConversation> items) {
    final selected = context.read<SessionCubit>().state.selectedSession;
    if (selected == null) return -1;
    for (var index = 0; index < items.length; index++) {
      final entry = items[index];
      if (entry.conversationId == selected.id && entry.deviceId == selected.deviceId) {
        return index;
      }
    }
    return -1;
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final state = context.watch<RecentConversationsCubit>().state;
    final isCompact = AppPlatform.isMobile || MediaQuery.sizeOf(context).width < 600;

    return Focus(
      // Only observes the subtree: it never takes focus itself, stays out of
      // traversal, and adds no semantics node, but it reports when nothing
      // inside the shell holds focus any more — the third lost-release guard.
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      onFocusChange: _onHostFocusChanged,
      child: RecentSwitcherScope(
        controller: this,
        child: Stack(
          children: [
            widget.child,
            if (_machine.isOpen)
              RecentSwitcherOverlay(
                state: state,
                highlightedIndex: _machine.highlighted,
                isCompact: isCompact,
                onSelected: (index) => unawaited(_commitIndex(index)),
                onDismiss: _close,
              ),
          ],
        ),
      ),
    );
  }
}

/// Exposes the switcher host to pointer affordances that live inside the shell,
/// such as the sidebar control next to the device selector.
class RecentSwitcherScope extends InheritedWidget {
  final RecentSwitcherHostState controller;

  const RecentSwitcherScope({
    super.key,
    required this.controller,
    required super.child,
  });

  static RecentSwitcherHostState? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RecentSwitcherScope>()?.controller;

  @override
  bool updateShouldNotify(RecentSwitcherScope oldWidget) => oldWidget.controller != controller;
}
