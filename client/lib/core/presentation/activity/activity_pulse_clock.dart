import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// One shared sixteen-step-per-second clock for the low-cadence activity
/// animations the conversation view and sidebar use.
///
/// A running `AnimationController` schedules a frame on every vsync for as long
/// as it is mounted, which keeps a phone's display pipeline at its refresh rate
/// and warms the device. These indicators are designed as discrete steps
/// (three typing dots, a breathing dot), so they only need a handful of frames
/// per second to read as alive.
///
/// The clock pauses while the application does not have focus, and resumes from
/// the same step when focus returns, so an unfocused desktop window costs
/// nothing while the rest of the app keeps its own timers running.
class ActivityPulseClock with WidgetsBindingObserver {
  ActivityPulseClock({this.interval = const Duration(microseconds: 62500)});

  /// Steps per second: the cadence every indicator on this clock shares.
  static final ActivityPulseClock instance = ActivityPulseClock();

  /// Time between two steps (sixteen steps per second by default).
  final Duration interval;

  final ValueNotifier<int> _step = ValueNotifier<int>(0);
  Timer? _timer;
  int _retained = 0;
  bool _observing = false;
  bool _focused = true;

  /// Current step counter. Listeners repaint when it advances; widgets never
  /// rebuild because of it.
  ValueListenable<int> get steps => _step;

  /// Honour the platform Reduce Motion setting: callers render a static
  /// indicator instead of animating.
  static bool motionAllowed(BuildContext context) => !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);

  /// Registers a listener that wants to advance with this clock.
  void retain() {
    _retained++;
    if (_retained == 1) {
      _start();
    }
  }

  /// Unregisters a listener. The clock stops with the last one.
  void release() {
    if (_retained == 0) return;
    _retained--;
    if (_retained == 0) {
      _stop();
    }
  }

  @visibleForTesting
  bool get isRunning => _timer != null;

  @visibleForTesting
  int get retainCount => _retained;

  void _start() {
    try {
      if (!_observing) {
        WidgetsBinding.instance.addObserver(this);
        _observing = true;
      }
      final state = WidgetsBinding.instance.lifecycleState;
      _focused = state == null || state == AppLifecycleState.resumed;
    } catch (_) {
      // No binding (pure unit tests): the timer still runs.
      _focused = true;
    }
    if (_focused) {
      _schedule();
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _step.value = 0;
    if (_observing) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
      _observing = false;
    }
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => _step.value = _step.value + 1);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final focused = state == AppLifecycleState.resumed;
    if (focused == _focused) return;
    _focused = focused;
    if (_retained == 0) return;
    if (focused) {
      // Resume from the step we stopped on: the phase stays continuous.
      _schedule();
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }
}
