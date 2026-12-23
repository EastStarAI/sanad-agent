import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_resize_handle.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The docked panel's divider on its own: the arrow keys, the adjustable
/// semantics value, and the focus state.
void main() {
  setUp(() {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
  });
  tearDown(() {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  Future<ValueNotifier<double>> pumpHandle(
    WidgetTester tester, {
    double value = 380,
    double maxValue = 380,
    TextDirection direction = TextDirection.ltr,
    Locale locale = const Locale('en'),
  }) async {
    final width = ValueNotifier<double>(value);
    addTearDown(width.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Directionality(
            textDirection: direction,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: ValueListenableBuilder<double>(
                valueListenable: width,
                builder: (context, current, _) => RightPanelResizeHandle(
                  value: current,
                  minValue: 320,
                  maxValue: maxValue,
                  onChanged: (next) => width.value = next,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return width;
  }

  Future<void> focusHandle(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('right_panel_resize_handle')));
    await tester.pump();
  }

  testWidgets('arrow keys resize, mirrored in RTL', (tester) async {
    final width = await pumpHandle(tester);
    await focusHandle(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(width.value, 380 - RightPanelResizeHandle.keyboardStep, reason: 'LTR: right narrows the panel');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(width.value, 380);

    final rtlWidth = await pumpHandle(
      tester,
      value: 340,
      direction: TextDirection.rtl,
      locale: const Locale('ar'),
    );
    await focusHandle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(rtlWidth.value, 340 + RightPanelResizeHandle.keyboardStep, reason: 'RTL: right widens the panel');
  });

  testWidgets('semantics reports an adjustable value with its min and max', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpHandle(tester, value: 340);

    final data = tester.getSemantics(find.byKey(const Key('right_panel_resize_handle'))).getSemanticsData();
    expect(data.flagsCollection.isSlider, isTrue);
    expect(data.label, 'Resize panel');
    expect(data.value, '340 px');
    expect(data.minValue, '320 px');
    expect(data.maxValue, '380 px');
    expect(data.increasedValue, '356 px');
    expect(data.decreasedValue, '324 px');
    expect(data.hasAction(SemanticsAction.increase), isTrue);
    expect(data.hasAction(SemanticsAction.decrease), isTrue);
    semantics.dispose();
  });

  testWidgets('focus shows the divider', (tester) async {
    await pumpHandle(tester);
    final divider = find.byKey(const Key('right_panel_resize_divider'));
    expect(tester.getSize(divider).width, 0);

    await focusHandle(tester);
    await tester.pumpAndSettle();
    expect(tester.getSize(divider).width, 2);
  });
}
