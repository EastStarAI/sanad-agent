import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interactive_keyboard_dismiss/interactive_keyboard_dismiss.dart';

/// Screen 400x800 logical px, keyboard 300 px tall -> keyboard top at y=500.
const double _screenHeight = 800;
const double _keyboardHeight = 300;
const double _keyboardTop = _screenHeight - _keyboardHeight;

class _Harness {
  _Harness(this.tester) {
    addTearDown(focus.dispose);
    addTearDown(controller.dispose);
    addTearDown(scroll.dispose);
  }

  final WidgetTester tester;
  final List<MethodCall> calls = <MethodCall>[];
  final List<Map<Object?, Object?>> regions = <Map<Object?, Object?>>[];
  final FocusNode focus = FocusNode();
  final InteractiveKeyboardDismissController controller = InteractiveKeyboardDismissController();
  final ScrollController scroll = ScrollController();
  Duration clock = Duration.zero;
  int dismissed = 0;
  int restored = 0;
  double mediaQueryBottom = 0;
  Map<String, Object> beginResult = <String, Object>{
    'started': true,
    'liveInsets': false,
    'systemDriven': false,
  };
  Map<String, Object> endResult = <String, Object>{'dismissed': false, 'duration': 0};

  Iterable<MethodCall> named(String method) => calls.where((MethodCall call) => call.method == method);

  Duration next([int ms = 16]) => clock += Duration(milliseconds: ms);

  Future<void> pump({ScrollPhysics? physics, bool requireScrollGesture = true}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, _screenHeight);
    tester.view.viewInsets = const FakeViewPadding(bottom: _keyboardHeight);
    addTearDown(tester.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      InteractiveKeyboardChannel.channel,
      (MethodCall call) async {
        if (call.method == 'setRegion') {
          regions.add(call.arguments as Map<Object?, Object?>);
          return null;
        }
        calls.add(call);
        if (call.method == 'begin') return beginResult;
        if (call.method == 'end') return endResult;
        return null;
      },
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        InteractiveKeyboardChannel.channel,
        null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: InteractiveKeyboardDismiss(
          controller: controller,
          requireScrollGesture: requireScrollGesture,
          onDismissed: () => dismissed++,
          onRestored: () => restored++,
          child: Builder(
            builder: (BuildContext context) {
              mediaQueryBottom = MediaQuery.viewInsetsOf(context).bottom;
              return Scaffold(
                body: Column(
                  children: <Widget>[
                    Expanded(
                      child: ListView.builder(
                        controller: scroll,
                        physics: physics,
                        itemCount: 60,
                        itemBuilder: (BuildContext context, int i) => SizedBox(height: 40, child: Text('message $i')),
                      ),
                    ),
                    TextField(key: const Key('input'), focusNode: focus),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isTrue);
  }

  Future<TestGesture> dragTo(double toY, {double startY = 100}) async {
    final TestGesture gesture = await tester.startGesture(
      Offset(200, startY),
      kind: PointerDeviceKind.touch,
    );
    await gesture.moveBy(Offset.zero, timeStamp: next());
    double y = startY;
    while (y < toY) {
      final double step = (toY - y).clamp(0, 10).toDouble();
      y += step;
      await gesture.moveBy(Offset(0, step), timeStamp: next());
      await tester.pump();
    }
    return gesture;
  }

  Future<void> holdAndRelease(TestGesture gesture, {required double y}) async {
    await gesture.moveTo(Offset(200, y), timeStamp: next(2000));
    await tester.pump();
    await gesture.up(timeStamp: next(200));
  }

  double get inputBottom => tester.getBottomLeft(find.byKey(const Key('input'))).dy;
}

void main() {
  final TargetPlatformVariant ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  final TargetPlatformVariant android = TargetPlatformVariant.only(TargetPlatform.android);

  testWidgets('live offset and MediaQuery follow the finger during an interactive drag', (tester) async {
    final _Harness h = _Harness(tester);
    await h.pump();
    expect(h.inputBottom, _keyboardTop);

    final TestGesture g = await h.dragTo(_keyboardTop + 150);
    await tester.pump();

    expect(h.named('begin'), hasLength(1));
    expect(h.controller.phase, KeyboardDragPhase.dragging);
    expect(h.controller.mode, KeyboardControlMode.interactive);
    expect(h.controller.keyboardOffset, 150);
    expect(h.controller.keyboardInset, 150);
    final double lastFraction = (h.named('update').last.arguments as Map<Object?, Object?>)['fraction']! as double;
    expect(lastFraction, closeTo(0.5, 1e-9));
    expect(h.mediaQueryBottom, 150);
    expect(h.inputBottom, _screenHeight - 150);

    await g.moveTo(const Offset(200, 300), timeStamp: h.next());
    await tester.pump();
    expect(h.controller.phase, KeyboardDragPhase.dragging);
    expect(h.controller.keyboardOffset, 0);
    expect(h.controller.keyboardInset, _keyboardHeight);
    expect(h.inputBottom, _keyboardTop);

    await h.holdAndRelease(g, y: 300);
    await tester.pumpAndSettle();
    expect(h.controller.phase, KeyboardDragPhase.idle);
    expect(h.restored, 1);
    expect(h.focus.hasFocus, isTrue);
  }, variant: ios);

  testWidgets('pointer cancel during a started session restores the keyboard', (tester) async {
    final _Harness h = _Harness(tester);
    await h.pump();

    final TestGesture g = await h.dragTo(_keyboardTop + 200);
    await tester.pump();
    expect(h.controller.phase, KeyboardDragPhase.dragging);
    expect(h.named('begin'), hasLength(1));

    await g.cancel();
    await tester.pump();
    expect((h.named('end').single.arguments as Map<Object?, Object?>)['dismiss'], isFalse);
    await tester.pumpAndSettle();

    expect(h.controller.phase, KeyboardDragPhase.idle);
    expect(h.restored, 1);
    expect(h.dismissed, 0);
    expect(h.focus.hasFocus, isTrue);
    expect(h.inputBottom, _keyboardTop);
  }, variant: ios);

  testWidgets('started system-driven session restores when UIKit reports no dismissal', (tester) async {
    final _Harness h = _Harness(tester)
      ..beginResult = <String, Object>{'started': true, 'liveInsets': false, 'systemDriven': true}
      ..endResult = <String, Object>{'dismissed': false, 'duration': 0};
    await h.pump();

    final TestGesture g = await h.dragTo(_keyboardTop + 250);
    await h.holdAndRelease(g, y: _keyboardTop + 250);
    await tester.pump();
    expect((h.named('end').single.arguments as Map<Object?, Object?>)['dismiss'], isTrue);
    await tester.pumpAndSettle();

    expect(h.controller.phase, KeyboardDragPhase.idle);
    expect(h.restored, 1);
    expect(h.dismissed, 0);
    expect(h.focus.hasFocus, isTrue);
    expect(h.controller.keyboardInset, _keyboardHeight);
    expect(h.inputBottom, _keyboardTop);
  }, variant: ios);

  testWidgets('Android live-insets branch follows engine viewInsets rather than Dart offset', (tester) async {
    final _Harness h = _Harness(tester)
      ..beginResult = <String, Object>{'started': true, 'liveInsets': true, 'systemDriven': false}
      ..endResult = <String, Object>{'dismissed': false, 'duration': 0};
    await h.pump(physics: const AlwaysScrollableScrollPhysics());

    final TestGesture g = await h.dragTo(_keyboardTop + 120);
    await tester.pump();
    expect(h.named('begin'), hasLength(1));
    expect(h.controller.mode, KeyboardControlMode.interactive);
    expect(h.controller.keyboardOffset, 120);
    expect(h.controller.keyboardInset, _keyboardHeight);
    expect(h.inputBottom, _keyboardTop);

    tester.view.viewInsets = const FakeViewPadding(bottom: _keyboardHeight - 120);
    await tester.pump();
    expect(h.controller.keyboardInset, _keyboardHeight - 120);
    expect(h.inputBottom, _screenHeight - (_keyboardHeight - 120));

    await h.holdAndRelease(g, y: _keyboardTop + 120);
    await tester.pumpAndSettle();
    expect(h.controller.phase, KeyboardDragPhase.idle);
    expect(h.restored, 1);
    expect(h.dismissed, 0);
    expect(h.focus.hasFocus, isTrue);
  }, variant: android);
}
