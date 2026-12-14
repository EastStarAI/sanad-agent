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

/// Intent for the next recent conversation.
class RecentNextIntent extends Intent {
  const RecentNextIntent();
}

/// Intent for the previous recent conversation.
class RecentPreviousIntent extends Intent {
  const RecentPreviousIntent();
}

/// Hosts the cross-device switcher: shortcuts, reveal/commit wiring, and the
/// overlay itself.
///
/// The keyboard contract follows the reference desktop client and VS Code:
/// a quick `Ctrl+Tab` jumps immediately, holding it past
/// [RecentSwitcherMachine.revealDelay] (or pressing `Tab` again while `Ctrl` is
/// down) reveals the window, releasing `Ctrl` commits the highlighted
/// conversation, `Enter` commits, and `Esc` cancels. A key-up that never
/// arrives only clears transient state, so a lost release can never strand the
/// overlay or block keyboard traversal.
class RecentSwitcherHost extends StatefulWidget {
  final Widget child;

  const RecentSwitcherHost({super.key, required this.child});

  @override
  State<RecentSwitcherHost> createState() => RecentSwitcherHostState();
}

class RecentSwitcherHostState extends State<RecentSwitcherHost> {
  final RecentSwitcherMachine _machine = RecentSwitcherMachine();
  bool _tabHeld = false;
  Timer? _revealTimer;

  RecentConversationsCubit get _cubit => context.read<RecentConversationsCubit>();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _revealTimer?.cancel();
    super.dispose();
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
    if (items.length < 2) return;
    _tabHeld = true;

    final jump = _machine.tabDown(
      direction: direction,
      count: items.length,
      selectedIndex: _selectedIndex(items),
    );
    setState(() {});

    if (jump != null) {
      unawaited(_commitIndex(jump));
      _scheduleReveal();
      return;
    }
    if (_machine.isOpen) {
      _cancelReveal();
      unawaited(_cubit.refreshAll());
    }
  }

  // ---------------------------------------------------------------------------
  // Keyboard
  // ---------------------------------------------------------------------------

  bool _onHardwareKey(KeyEvent event) {
    if (event is KeyUpEvent) {
      if (!_isModifierKey(event.logicalKey)) return false;
      _tabHeld = false;
      _cancelReveal();
      final target = _machine.releaseModifier();
      if (target == null) {
        setState(() {});
        return false;
      }
      setState(() {});
      unawaited(_commitIndex(target));
      return true;
    }

    if (event is! KeyDownEvent || !_machine.isOpen) return false;

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      setState(_machine.cancel);
      return true;
    }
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
      unawaited(_cubit.refreshAll());
    });
  }

  void _cancelReveal() {
    _revealTimer?.cancel();
    _revealTimer = null;
  }

  void _close() {
    _cancelReveal();
    _tabHeld = false;
    setState(_machine.cancel);
  }

  // ---------------------------------------------------------------------------
  // Navigation
  // ---------------------------------------------------------------------------

  Future<void> _commitIndex(int index) async {
    final items = _cubit.state.windowItems;
    if (items.isEmpty) {
      _close();
      return;
    }
    _close();
    await _commitEntry(items[_machine.clampIndex(index)]);
  }

  Future<void> _commitEntry(RecentConversation entry) async {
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

    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.tab, control: true, includeRepeats: false): RecentNextIntent(),
        SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true, includeRepeats: false):
            RecentPreviousIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          RecentNextIntent: CallbackAction<RecentNextIntent>(
            onInvoke: (_) {
              handleTabDown(1);
              return null;
            },
          ),
          RecentPreviousIntent: CallbackAction<RecentPreviousIntent>(
            onInvoke: (_) {
              handleTabDown(-1);
              return null;
            },
          ),
        },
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
                  onSelected: (index) {
                    _close();
                    unawaited(_commitIndex(index));
                  },
                  onDismiss: _close,
                ),
            ],
          ),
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
