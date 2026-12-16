import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interactive_keyboard_dismiss/interactive_keyboard_dismiss.dart';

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
  Map<String, Object> beginResult = <String, Object>{
    'started': false,
    'liveInsets': false,
    'systemDriven': false,
  };
  Future<Object?> Function(MethodCall call)? beginHandler;
  Object? endResult;
  Future<Object?> Function(MethodCall call)? endHandler;

  Iterable<MethodCall> named(String method) => calls.where((MethodCall call) => call.method == method);

  Duration next([int ms = 16]) => clock += Duration(milliseconds: ms);

  Future<void> pump({bool installHandler = true}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, _screenHeight);
    tester.view.viewInsets = const FakeViewPadding(bottom: _keyboardHeight);
    addTearDown(tester.view.reset);
    if (installHandler) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        InteractiveKeyboardChannel.channel,
        (MethodCall call) async {
          if (call.method == 'setRegion') {
            regions.add(call.arguments as Map<Object?, Object?>);
            return null;
          }
          calls.add(call);
          if (call.method == 'begin') {
            final handler = beginHandler;
            if (handler != null) return handler(call);
            return beginResult;
          }
          if (call.method == 'end') {
            final handler = endHandler;
            if (handler != null) return handler(call);
            return endResult;
          }
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          InteractiveKeyboardChannel.channel,
          null,
        ),
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        home: InteractiveKeyboardDismiss(
          controller: controller,
          onDismissed: () => dismissed++,
          onRestored: () => restored++,
          child: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: ListView.builder(
                    controller: scroll,
                    itemCount: 60,
                    itemBuilder: (context, index) => SizedBox(height: 40, child: Text('message $index')),
                  ),
                ),
                TextField(key: const Key('input'), focusNode: focus),
              ],
            ),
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

  double get inputBottom => tester.getBottomLeft(find.byKey(const Key('input'))).dy;
}

void main() {
  final TargetPlatformVariant ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  testWidgets('refused begin never dismisses mid-drag; release inside keyboard dismisses only on release', (
    tester,
  ) async {
    final harness = _Harness(tester);
    await harness.pump();

    final gesture = await harness.dragTo(_keyboardTop + 150);
    await tester.pump();
    expect(harness.named('begin'), hasLength(1));
    expect(harness.controller.mode, KeyboardControlMode.dismissOnRelease);
    expect(harness.controller.phase, KeyboardDragPhase.dragging);
    expect(harness.controller.keyboardOffset, 0);
    expect(harness.controller.keyboardInset, _keyboardHeight);
    expect(harness.inputBottom, _keyboardTop);
    expect(harness.focus.hasFocus, isTrue, reason: 'a refused native begin must not dismiss during the drag');
    expect(harness.dismissed, 0);
    expect(harness.named('end'), isEmpty);

    await gesture.up();
    await tester.pump();
    expect(harness.focus.hasFocus, isFalse);
    expect(harness.dismissed, 1);
    expect(harness.restored, 0);
    expect(harness.named('end'), isEmpty, reason: 'the fallback release closes without native end');

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(harness.controller.phase, KeyboardDragPhase.idle);
  }, variant: ios);

  testWidgets('refused begin reversed drag restores and keeps focus and keyboard', (tester) async {
    final harness = _Harness(tester);
    await harness.pump();

    final gesture = await harness.dragTo(_keyboardTop + 180);
    await tester.pump();
    expect(harness.focus.hasFocus, isTrue);
    await gesture.moveTo(const Offset(200, 300), timeStamp: harness.next());
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(harness.focus.hasFocus, isTrue);
    expect(harness.dismissed, 0);
    expect(harness.restored, 1);
    expect(harness.controller.phase, KeyboardDragPhase.idle);
    expect(harness.inputBottom, _keyboardTop);
  }, variant: ios);

  testWidgets('refused begin cancelled drag restores and keeps focus and keyboard', (tester) async {
    final harness = _Harness(tester);
    await harness.pump();

    final gesture = await harness.dragTo(_keyboardTop + 180);
    await tester.pump();
    expect(harness.focus.hasFocus, isTrue);
    await gesture.cancel();
    await tester.pumpAndSettle();

    expect(harness.focus.hasFocus, isTrue);
    expect(harness.dismissed, 0);
    expect(harness.restored, 1);
    expect(harness.controller.phase, KeyboardDragPhase.idle);
    expect(harness.inputBottom, _keyboardTop);
  }, variant: ios);

  testWidgets('late refused begin after release uses the release position instead of dismissing mid-drag', (
    tester,
  ) async {
    final harness = _Harness(tester);
    final begin = Completer<Object?>();
    harness.beginHandler = (_) => begin.future;
    await harness.pump();

    final gesture = await harness.dragTo(_keyboardTop + 180);
    await tester.pump();
    expect(harness.focus.hasFocus, isTrue);
    expect(harness.dismissed, 0);
    expect(harness.controller.phase, KeyboardDragPhase.dragging);
    await gesture.up();
    await tester.pump();
    expect(harness.focus.hasFocus, isTrue, reason: 'no decision before native begin answers');

    begin.complete(<String, Object>{'started': false, 'liveInsets': false, 'systemDriven': false});
    await tester.pump();
    await tester.pump();
    expect(harness.controller.mode, KeyboardControlMode.dismissOnRelease);
    expect(harness.focus.hasFocus, isFalse);
    expect(harness.dismissed, 1);
    expect(harness.restored, 0);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(harness.controller.phase, KeyboardDragPhase.idle);
  }, variant: ios);

  testWidgets('missing plugin begin acts as refused fallback: no mid-drag close and reverse restores', (
    tester,
  ) async {
    final harness = _Harness(tester);
    harness.beginHandler = (MethodCall call) async => throw MissingPluginException();
    await harness.pump();

    final gesture = await harness.dragTo(_keyboardTop + 160);
    await tester.pump();
    await tester.pump();
    expect(harness.named('begin'), hasLength(1));
    expect(harness.controller.mode, KeyboardControlMode.dismissOnRelease);
    expect(harness.focus.hasFocus, isTrue);
    expect(harness.dismissed, 0);

    await gesture.moveTo(const Offset(200, 300), timeStamp: harness.next());
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(harness.focus.hasFocus, isTrue);
    expect(harness.dismissed, 0);
    expect(harness.restored, 1);

    final second = await harness.dragTo(_keyboardTop + 160);
    await tester.pump();
    await tester.pump();
    expect(harness.focus.hasFocus, isTrue);
    await second.up();
    await tester.pump();
    expect(harness.focus.hasFocus, isFalse);
    expect(harness.dismissed, 1);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
  }, variant: ios);

  testWidgets('systemDriven begin with failed native end restores instead of dismissing', (tester) async {
    final harness = _Harness(tester)
      ..beginResult = <String, Object>{
        'started': true,
        'liveInsets': false,
        'systemDriven': true,
      };
    harness.endHandler = (MethodCall call) async => throw PlatformException(code: 'end_failed');
    await harness.pump();

    final gesture = await harness.dragTo(_keyboardTop + 220);
    await tester.pump();
    expect(harness.controller.mode, KeyboardControlMode.interactive);
    await gesture.up();
    await tester.pump();
    expect(harness.named('end'), hasLength(1));
    await tester.pumpAndSettle();

    expect(harness.focus.hasFocus, isTrue, reason: 'unknown native decision must restore');
    expect(harness.dismissed, 0);
    expect(harness.restored, 1);
    expect(harness.controller.phase, KeyboardDragPhase.idle);
    expect(harness.controller.keyboardOffset, 0);
    expect(harness.inputBottom, _keyboardTop);
  }, variant: ios);

  testWidgets('systemDriven begin with affirmative native dismissal closes the keyboard', (tester) async {
    final harness = _Harness(tester)
      ..beginResult = <String, Object>{
        'started': true,
        'liveInsets': false,
        'systemDriven': true,
      };
    harness.endResult = <String, Object>{'dismissed': true, 'duration': 0};
    await harness.pump();

    final gesture = await harness.dragTo(_keyboardTop + 220);
    await tester.pump();
    expect(harness.controller.mode, KeyboardControlMode.interactive);
    await gesture.up();
    await tester.pump();
    expect(harness.named('end'), hasLength(1));
    await tester.pumpAndSettle();

    expect(harness.focus.hasFocus, isFalse);
    expect(harness.dismissed, 1);
    expect(harness.restored, 0);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(harness.controller.phase, KeyboardDragPhase.idle);
  }, variant: ios);

  testWidgets('native interaction cancellation restores without dismissing', (tester) async {
    final harness = _Harness(tester)
      ..beginResult = <String, Object>{
        'started': true,
        'liveInsets': true,
        'systemDriven': false,
      };
    await harness.pump();

    final gesture = await harness.dragTo(_keyboardTop + 180);
    await tester.pump();
    expect(harness.controller.phase, KeyboardDragPhase.dragging);
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
      InteractiveKeyboardChannel.channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('onInteractionCancelled')),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(harness.focus.hasFocus, isTrue);
    expect(harness.dismissed, 0);
    expect(harness.restored, 1);
    expect(harness.controller.phase, KeyboardDragPhase.idle);
    await gesture.cancel();
    await tester.pump();
  }, variant: ios);
}
