import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_composer_backdrop.dart';

import '../../helpers/dictation_fakes.dart';

/// A cubit the widget test can drive between session states without a socket
/// or a microphone: only the meter's visibility and level channel matter here.
class _TestCubit extends DictationCubit {
  _TestCubit()
      : super(
          resolver: FakeDictationResolver(),
          capture: SilentDictationCapture(),
        );

  void enter(DictationStatus status) => emit(DictationState(status: status));

  void leave() => emit(const DictationState());
}

DictationMeterPainter _painter(WidgetTester tester) => tester
    .widget<CustomPaint>(find.byKey(const Key('dictation_row_meter')))
    .painter! as DictationMeterPainter;

String _signature(WidgetTester tester, double progress) {
  final painter = _painter(tester);
  final bars = computeMeterBars(
    width: 250,
    height: DictationComposerBackdrop.height,
    time: painter.model.time,
    progress: progress,
    level: painter.model.level,
    history: painter.model.history,
    reducedMotion: painter.model.reducedMotion,
  );
  return bars
      .map((b) => '${b.x.toStringAsFixed(2)}/${b.height.toStringAsFixed(2)}')
      .join(',');
}

Widget _controlsApp(_TestCubit cubit, Widget Function() build) {
  return BlocProvider<DictationCubit>.value(
    value: cubit,
    child: MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 250,
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: build(),
            ),
          ),
        ),
      ),
    ),
  );
}

Widget _app(
  _TestCubit cubit, {
  bool reduceMotion = false,
  TextDirection direction = TextDirection.rtl,
}) {
  return BlocProvider<DictationCubit>.value(
    value: cubit,
    child: MaterialApp(
      home: Builder(
        builder: (context) {
          final data = MediaQuery.of(context).copyWith(
            disableAnimations: reduceMotion,
          );
          return MediaQuery(
            data: data,
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 250,
                  child: Directionality(
                    textDirection: direction,
                    child: const DictationComposerBackdrop(),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

void main() {
  late _TestCubit cubit;

  setUp(() {
    cubit = _TestCubit();
  });

  tearDown(() async {
    await cubit.close();
  });

  testWidgets('the ticker moves every frame while listening and stops when the meter hides', (
    tester,
  ) async {
    await tester.pumpWidget(_app(cubit));
    expect(find.byKey(const Key('dictation_row_meter')), findsNothing);

    cubit.enter(DictationStatus.listening);
    await tester.pump();
    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
    expect(_painter(tester).progress, 1.0, reason: 'mode progress defaults to fully visible');

    cubit.levelNotifier.value = 0.9;
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.hasScheduledFrame, isTrue, reason: 'the ticker keeps scheduling frames');
    final signatures = <String>[];
    for (var i = 0; i < 10; i++) {
      signatures.add(_signature(tester, 1));
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var i = 1; i < signatures.length; i++) {
      expect(signatures[i], isNot(equals(signatures[i - 1])), reason: 'constant input still moves frame $i');
    }

    cubit.leave();
    await tester.pump();
    expect(find.byKey(const Key('dictation_row_meter')), findsNothing);
    // The ticker stopped: no endless frames remain to hang pumpAndSettle.
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 2),
    );
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('progress 0 stops the meter ticker, keeps the loading mark, and restarts above 0', (
    tester,
  ) async {
    var progress = 1.0;
    late StateSetter rebuild;
    await tester.pumpWidget(
      _controlsApp(
        cubit,
        () => StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return DictationComposerBackdrop(progress: progress);
          },
        ),
      ),
    );
    cubit.enter(DictationStatus.preparing);
    await tester.pump();
    expect(find.byKey(const Key('dictation_loading_mark')), findsOneWidget);
    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    expect(_painter(tester).model.time, greaterThan(0), reason: 'meter ticker runs at progress 1');

    rebuild(() => progress = 0);
    await tester.pump();
    expect(find.byKey(const Key('dictation_loading_mark')), findsOneWidget);
    final frozenAt = _painter(tester).model.time;
    await tester.pump(const Duration(milliseconds: 200));
    expect(_painter(tester).model.time, frozenAt, reason: 'progress 0 stops the meter ticker');

    // Listening drops the loading mark, so no other animation can schedule frames.
    cubit.enter(DictationStatus.listening);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_painter(tester).model.time, frozenAt);
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'no scheduled meter frame at progress 0');

    rebuild(() => progress = 0.5);
    await tester.pump();
    expect(_painter(tester).progress, 0.5);
    expect(tester.binding.hasScheduledFrame, isTrue, reason: 'progress above 0 restarts the ticker');
    await tester.pump(const Duration(milliseconds: 50));
    expect(_painter(tester).model.time, greaterThan(frozenAt));

    cubit.leave();
    await tester.pump();
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 2),
    );
  });

  testWidgets('TickerMode disable stops the ticker and re-enable resumes it', (tester) async {
    final enabled = ValueNotifier<bool>(true);
    addTearDown(enabled.dispose);
    await tester.pumpWidget(
      _controlsApp(
        cubit,
        () => ValueListenableBuilder<bool>(
          valueListenable: enabled,
          builder: (context, on, _) => TickerMode(
            enabled: on,
            child: const DictationComposerBackdrop(),
          ),
        ),
      ),
    );
    cubit.enter(DictationStatus.listening);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isTrue);
    final before = _painter(tester).model.time;
    await tester.pump(const Duration(milliseconds: 100));
    expect(_painter(tester).model.time, greaterThan(before));

    enabled.value = false;
    await tester.pump();
    final mutedAt = _painter(tester).model.time;
    await tester.pump(const Duration(milliseconds: 200));
    expect(_painter(tester).model.time, mutedAt, reason: 'no ticks while TickerMode is disabled');
    expect(tester.binding.hasScheduledFrame, isFalse);

    enabled.value = true;
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump(const Duration(milliseconds: 100));
    expect(_painter(tester).model.time, greaterThan(mutedAt), reason: 'ticker resumes after re-enable');

    cubit.leave();
    await tester.pump();
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 2),
    );
  });

  testWidgets('two consecutive takes restart clean and disposal stops the ticker', (tester) async {
    await tester.pumpWidget(_app(cubit));
    cubit.enter(DictationStatus.listening);
    await tester.pump();
    cubit.levelNotifier.value = 0.8;
    await tester.pump(const Duration(milliseconds: 150));
    expect(_painter(tester).model.time, greaterThan(0));

    cubit.leave();
    await tester.pump();
    expect(find.byKey(const Key('dictation_row_meter')), findsNothing);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 2),
    );

    // Second take: the meter starts its own clock and history again.
    cubit.enter(DictationStatus.listening);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
    expect(_painter(tester).model.time, lessThan(0.05));
    expect(tester.binding.hasScheduledFrame, isTrue);

    // Disposing the meter (e.g. a scope switch) stops its ticker.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('the loading mark stays while preparing beside the moving meter', (tester) async {
    await tester.pumpWidget(_app(cubit));
    cubit.enter(DictationStatus.preparing);
    await tester.pump();
    expect(find.byKey(const Key('dictation_loading_mark')), findsOneWidget);
    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isTrue);

    cubit.enter(DictationStatus.listening);
    await tester.pump();
    expect(find.byKey(const Key('dictation_loading_mark')), findsNothing);
    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
  });

  testWidgets('reduced motion shows only the present level without a ticker', (tester) async {
    await tester.pumpWidget(_app(cubit, reduceMotion: true));
    cubit.enter(DictationStatus.listening);
    await tester.pump();
    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
    expect(_painter(tester).model.reducedMotion, isTrue);
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'no ticker under reduced motion');

    cubit.levelNotifier.value = 0.4;
    await tester.pump();
    expect(_painter(tester).model.level, closeTo(0.4, 0.001));
    final before = _signature(tester, 1);
    await tester.pump(const Duration(milliseconds: 500));
    expect(_painter(tester).model.time, 0, reason: 'no travel clock under reduced motion');
    expect(_signature(tester, 1), before);

    cubit.levelNotifier.value = 0.9;
    await tester.pump();
    expect(_signature(tester, 1), isNot(equals(before)));
  });

  testWidgets('Arabic is not flipped: newest bars are born at the left beside the microphone', (tester) async {
    await tester.pumpWidget(_app(cubit));
    cubit.enter(DictationStatus.listening);
    await tester.pump();
    final rtlTransform = tester.widget<Transform>(
      find.ancestor(
        of: find.byKey(const Key('dictation_row_meter')),
        matching: find.byType(Transform),
      ).first,
    );
    expect(rtlTransform.transform.storage[0], 1);
  });

  testWidgets('English mirrors the strip: newest bars are born at the right beside the microphone', (tester) async {
    await tester.pumpWidget(_app(cubit, direction: TextDirection.ltr));
    cubit.enter(DictationStatus.listening);
    await tester.pump();
    final ltrTransform = tester.widget<Transform>(
      find.ancestor(
        of: find.byKey(const Key('dictation_row_meter')),
        matching: find.byType(Transform),
      ).first,
    );
    expect(ltrTransform.transform.storage[0], -1);
  });
}
