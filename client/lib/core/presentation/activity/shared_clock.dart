import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// A process-wide clock that advances a counter at a fixed, low cadence and is
/// shared by every widget that asks for it.
///
/// Flutter has no way to cap the frame rate of a subtree and no compositor-only
/// animation path: any running `AnimationController` requests a frame on every
/// vsync, so a decorative indicator pins the engine at 60-120 frames per second
/// for as long as it is mounted. A clock ticks a small number of times per
/// second instead, every listener repaints on the same frame, and the engine
/// returns to idle in between. The clock starts with the first listener and
/// stops with the last one, so a widget that is not mounted costs nothing.
class SharedClock with WidgetsBindingObserver {
  SharedClock(this.interval);

  /// Cadence between two ticks.
  final Duration interval;

  /// Activity indicators: about three visible steps per second.
  static final SharedClock activity = SharedClock(const Duration(milliseconds: 320));

  /// Continuous spinner rotation capped at roughly fifteen steps per second.
  ///
  /// A progress ring reads the same at this cadence while forcing half the
  /// frames of a thirty-step clock, and every extra frame on a phone is heat.
  static final SharedClock spinner = SharedClock(const Duration(milliseconds: 66));

  final ValueNotifier<int> _step = ValueNotifier<int>(0);
  int _retained = 0;
  Timer? _timer;
  bool _observingLifecycle = false;

  /// Advances once per [interval] while at least one listener is attached and
  /// the application is in the foreground.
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
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) {
      _step.value = _step.value + 1;
    });
    if (!_observingLifecycle) {
      try {
        WidgetsBinding.instance.addObserver(this);
        _observingLifecycle = true;
      } catch (_) {
        // No binding (pure unit tests): the timer still runs.
      }
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _step.value = 0;
    if (_observingLifecycle) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
      _observingLifecycle = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_retained == 0) return;
    if (state == AppLifecycleState.resumed) {
      _start();
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }
}
