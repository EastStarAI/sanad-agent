/// The dictation meter, drawn inside the composer's bottom action row.
///
/// While the user speaks, bars travel from the microphone side across the row:
/// each bar is born as a small tick, grows with the voice level captured when
/// it was born, and shrinks again before it vanishes at the other end. Motion
/// comes from a [Ticker], never from state changes, so a constant loud voice
/// keeps moving even when the level does not change.
///
/// The strip is painted by one [CustomPaint] inside a [RepaintBoundary]; the
/// ticker updates the shared model and asks the painter to repaint without
/// rebuilding widgets. The ticker runs only while the meter is visible and
/// stops on dispose, when the session ends, or when `TickerMode` is disabled,
/// so an idle composer never schedules frames and widget tests settle.
library;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';

import 'dictation_meter_painter.dart';

export 'dictation_meter_painter.dart';

class DictationComposerBackdrop extends StatefulWidget {
  const DictationComposerBackdrop({super.key, this.progress = 1.0, this.visible});

  /// Height of the strip inside the row (design strip is 30 px).
  static const double height = 30;

  /// 0..1 progress of the composer mode change; scales heights and opacity.
  /// The meter is fully shown by default.
  final double progress;

  /// When supplied, the row owns visibility (it stays up while the change
  /// reverses); without it the meter follows the session's recording state.
  final bool? visible;

  @override
  State<DictationComposerBackdrop> createState() =>
      _DictationComposerBackdropState();
}

class _DictationComposerBackdropState extends State<DictationComposerBackdrop>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static final _logger = Logger('DictationMeter');

  final DictationMeterModel _model = DictationMeterModel();
  late final Ticker _ticker = createTicker(_onTick);

  DictationCubit? _cubit;
  bool _visible = false;
  bool _tickerModeEnabled = true;
  bool _mediaDisableAnimations = false;
  double _tickBase = 0;

  bool get _reduceMotion =>
      _mediaDisableAnimations ||
      WidgetsBinding.instance.platformDispatcher.accessibilityFeatures
          .reduceMotion;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _logger.info('meter mounted');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cubit = context.read<DictationCubit>();
    if (!identical(cubit, _cubit)) {
      _cubit?.levelNotifier.removeListener(_onLevel);
      _cubit = cubit;
      cubit.levelNotifier.addListener(_onLevel);
      _model.setLevel(cubit.levelNotifier.value);
    }
    _mediaDisableAnimations = MediaQuery.disableAnimationsOf(context);
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    final reduced = _reduceMotion;
    final reducedChanged = reduced != _model.reducedMotion;
    _model.reducedMotion = reduced;
    _setVisible(_targetVisible());
    _syncTicker();
    if (reducedChanged && mounted) _model.repaint();
  }

  bool _targetVisible() => widget.visible ?? (_cubit?.state.isRecording ?? false);

  @override
  void didUpdateWidget(covariant DictationComposerBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress || oldWidget.visible != widget.visible) {
      _setVisible(_targetVisible());
      _syncTicker();
    }
  }

  @override
  void didChangeAccessibilityFeatures() {
    super.didChangeAccessibilityFeatures();
    if (!mounted) return;
    final reduced = _reduceMotion;
    if (reduced == _model.reducedMotion) return;
    _model.reducedMotion = reduced;
    _syncTicker();
    _model.repaint();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cubit?.levelNotifier.removeListener(_onLevel);
    _ticker.stop();
    _ticker.dispose();
    _model.dispose();
    super.dispose();
  }

  void _resetMeter() {
    _model.reset();
    _model.setLevel(_cubit?.levelNotifier.value ?? 0);
    _tickBase = 0;
  }

  void _setVisible(bool visible) {
    if (_visible == visible) {
      _syncTicker();
      return;
    }
    _visible = visible;
    if (visible) {
      _resetMeter();
    } else {
      _model.reset();
    }
    _logger.info(
      'meter visible=$visible reduced=${_model.reducedMotion} tickerMode=$_tickerModeEnabled',
    );
    _syncTicker();
  }

  void _syncTicker() {
    final shouldRun =
        mounted &&
        _visible &&
        _tickerModeEnabled &&
        !_model.reducedMotion &&
        widget.progress > 0;
    if (shouldRun) {
      if (!_ticker.isActive) {
        _tickBase = _model.time;
        _ticker.start();
      }
      return;
    }
    if (_ticker.isActive) _ticker.stop();
    // Reduced motion has no ticker: repaint the static level once.
    if (_visible && _model.reducedMotion) _model.repaint();
  }

  void _onTick(Duration elapsed) {
    final seconds = _tickBase + elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    _model.tick(seconds);
  }

  void _onLevel() {
    final cubit = _cubit;
    if (cubit == null) return;
    _model.setLevel(cubit.levelNotifier.value);
    if (_model.reducedMotion) _model.repaint();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return BlocConsumer<DictationCubit, DictationState>(
      listenWhen: (previous, current) =>
          previous.status != current.status ||
          previous.isActive != current.isActive,
      listener: (context, state) => _setVisible(_targetVisible()),
      buildWhen: (previous, current) =>
          previous.status != current.status ||
          previous.isActive != current.isActive,
      builder: (context, state) {
        final visible = _targetVisible();
        if (!visible) return const SizedBox.shrink();
        final loading = state.status == DictationStatus.preparing;
        // The newest bars are born beside the microphone and travel away from
        // it: left-to-right in Arabic, mirrored right-to-left in English. The
        // painter's natural direction is Arabic, so English flips the strip.
        return IgnorePointer(
          child: SizedBox(
            height: DictationComposerBackdrop.height,
            child: Row(
              children: [
                if (loading) ...[
                  SizedBox(
                    key: const Key('dictation_loading_mark'),
                    width: 12,
                    height: 12,
                    child: AppProgressIndicator(
                      strokeWidth: 2,
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Transform.flip(
                    flipX: !rtl,
                    child: RepaintBoundary(
                      child: CustomPaint(
                        key: const Key('dictation_row_meter'),
                        painter: DictationMeterPainter(
                          model: _model,
                          color: colors.primary,
                          progress: widget.progress,
                        ),
                        size: Size.infinite,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
