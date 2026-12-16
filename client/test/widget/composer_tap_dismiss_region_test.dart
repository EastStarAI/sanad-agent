import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_tap_dismiss_region.dart';
import 'package:sanad_client/utils/app_platform.dart';

void main() {
  setUp(() {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
  });

  tearDown(() {
    AppPlatform.overrideIsDesktop = null;
    AppPlatform.overrideIsMobile = null;
  });

  testWidgets('physical tap invokes onDismiss once on pointer-up, not pointer-down', (tester) async {
    final calls = await _pumpRegion(tester);
    final gesture = await tester.startGesture(const Offset(200, 200));
    await tester.pump();
    expect(calls, isEmpty);

    await gesture.up();
    await tester.pump();
    expect(calls, hasLength(1));
  });

  testWidgets('drag, drag-return, long hold, second pointer, and cancel never dismiss', (tester) async {
    final calls = await _pumpRegion(tester);

    final drag = await tester.startGesture(const Offset(200, 200));
    await drag.moveBy(const Offset(0, -40));
    await tester.pump();
    await drag.up();
    await tester.pump();
    expect(calls, isEmpty);

    final dragReturn = await tester.startGesture(const Offset(200, 200));
    await dragReturn.moveBy(const Offset(0, -40));
    await tester.pump();
    await dragReturn.moveBy(const Offset(0, 40));
    await tester.pump();
    await dragReturn.up();
    await tester.pump();
    expect(calls, isEmpty);

    final hold = await tester.startGesture(const Offset(200, 200));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    await hold.up();
    await tester.pump();
    expect(calls, isEmpty);

    final first = await tester.startGesture(const Offset(200, 200), pointer: 1);
    final second = await tester.startGesture(const Offset(260, 200), pointer: 2);
    await tester.pump();
    await first.up();
    await second.up();
    await tester.pump();
    expect(calls, isEmpty);

    final cancelled = await tester.startGesture(const Offset(200, 200));
    await cancelled.cancel();
    await tester.pump();
    expect(calls, isEmpty);
  });

  testWidgets('mouse drag never dismisses while a mouse tap does', (tester) async {
    final calls = await _pumpRegion(tester);
    final drag = await tester.startGesture(const Offset(200, 200), kind: PointerDeviceKind.mouse);
    await drag.moveBy(const Offset(0, -40));
    await tester.pump();
    await drag.moveBy(const Offset(0, 40));
    await tester.pump();
    await drag.up();
    await tester.pump();
    expect(calls, isEmpty);

    final tap = await tester.startGesture(const Offset(200, 200), kind: PointerDeviceKind.mouse);
    await tap.up();
    await tester.pump();
    expect(calls, hasLength(1));
  });

  testWidgets('wrapped TextFieldTapRegion controls stay inside while a child tap still runs', (tester) async {
    final calls = <int>[];
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    var buttonTaps = 0;
    await _pumpRegion(
      tester,
      calls: calls,
      child: Center(
        child: TextFieldTapRegion(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 120,
                child: TextField(controller: controller, focusNode: focusNode),
              ),
              TextButton(
                key: const Key('inside_control'),
                onPressed: () => buttonTaps += 1,
                child: const Text('Action'),
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('inside_control')));
    await tester.pump();
    expect(buttonTaps, 1);
    expect(calls, isEmpty, reason: 'TextFieldTapRegion puts its controls in the EditableText group');

    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    expect(calls, isEmpty);
  });

  testWidgets('child buttons still receive taps while the region dismisses', (tester) async {
    final calls = <int>[];
    var buttonTaps = 0;
    await _pumpRegion(
      tester,
      calls: calls,
      child: Center(
        child: TextButton(
          key: const Key('child_button'),
          onPressed: () => buttonTaps += 1,
          child: const Text('Child'),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('child_button')));
    await tester.pump();
    expect(buttonTaps, 1);
    expect(calls, hasLength(1));
  });

  testWidgets('a child long press still runs while the region does not dismiss', (tester) async {
    final calls = <int>[];
    var longPresses = 0;
    await _pumpRegion(
      tester,
      calls: calls,
      child: Center(
        child: GestureDetector(
          key: const Key('long_press_child'),
          behavior: HitTestBehavior.opaque,
          onLongPress: () => longPresses += 1,
          child: const SizedBox(width: 160, height: 80),
        ),
      ),
    );

    final gesture = await tester.startGesture(tester.getCenter(find.byKey(const Key('long_press_child'))));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    await gesture.up();
    await tester.pump();
    expect(longPresses, 1);
    expect(calls, isEmpty);
  });

  testWidgets('semantics tap inside dismisses without a physical pointer', (tester) async {
    final calls = <int>[];
    await _pumpRegion(
      tester,
      calls: calls,
      child: Center(
        child: Semantics(
          key: const Key('semantics_message'),
          button: true,
          label: 'Message',
          child: const SizedBox(width: 160, height: 60, child: Text('Message')),
        ),
      ),
    );
    final semanticsHandle = tester.ensureSemantics();
    final node = tester.semantics.find(find.byKey(const Key('semantics_message')));
    tester.binding.platformDispatcher.onSemanticsActionEvent!(
      SemanticsActionEvent(type: SemanticsAction.tap, nodeId: node.id, viewId: tester.view.viewId),
    );
    await tester.pump();
    expect(calls, hasLength(1));
    semanticsHandle.dispose();
  });

  testWidgets('desktop and web render the child unchanged without classification', (tester) async {
    AppPlatform.overrideIsDesktop = true;
    AppPlatform.overrideIsMobile = false;
    final calls = await _pumpRegion(tester);
    await tester.tapAt(const Offset(200, 200));
    await tester.pump();
    expect(calls, isEmpty, reason: 'desktop/web keep main onTapOutside behavior');
  });

  testWidgets('active contact outside the region or in an EditableText group blocks a second-pointer tap', (
    tester,
  ) async {
    final calls = <int>[];
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Expanded(
                child: ComposerTapDismissRegion(
                  onDismiss: () => calls.add(1),
                  child: Stack(
                    children: [
                      Positioned(
                        left: 20,
                        top: 20,
                        width: 160,
                        child: TextFieldTapRegion(
                          child: TextField(controller: controller, focusNode: focusNode),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(
                height: 120,
                child: ColoredBox(color: Colors.grey, child: Text('outside')),
              ),
            ],
          ),
        ),
      ),
    );

    final editorHold = await tester.startGesture(const Offset(80, 80), pointer: 10);
    final messageTap = await tester.startGesture(const Offset(400, 300), pointer: 11);
    await tester.pump();
    await messageTap.up();
    await editorHold.up();
    await tester.pump();
    expect(calls, isEmpty, reason: 'a held EditableText pointer is still an active contact');

    final outsideHold = await tester.startGesture(const Offset(400, 560), pointer: 12);
    final secondTap = await tester.startGesture(const Offset(400, 300), pointer: 13);
    await tester.pump();
    await secondTap.up();
    await outsideHold.up();
    await tester.pump();
    expect(calls, isEmpty, reason: 'a held pointer outside this region is still an active contact');

    await tester.tapAt(const Offset(400, 300));
    await tester.pump();
    expect(calls, hasLength(1), reason: 'a clean single-pointer tap still dismisses');
  });

  testWidgets('all active contacts must lift and reordered up never dismisses', (tester) async {
    final calls = await _pumpRegion(tester);
    final first = await tester.startGesture(const Offset(200, 200), pointer: 1);
    final second = await tester.startGesture(const Offset(260, 200), pointer: 2);
    await tester.pump();
    await second.up();
    await tester.pump();
    expect(calls, isEmpty);
    final thirdTap = await tester.startGesture(const Offset(320, 200), pointer: 3);
    await tester.pump();
    await thirdTap.up();
    await tester.pump();
    expect(calls, isEmpty, reason: 'still-down pointer 1 blocks a fresh tap');
    await first.up();
    await tester.pump();
    expect(calls, isEmpty);
  });

  testWidgets('secondary mouse buttons and short precise-pointer drags do not dismiss', (tester) async {
    final calls = await _pumpRegion(tester);
    final secondary = await tester.startGesture(
      const Offset(200, 200),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await secondary.up();
    await tester.pump();
    expect(calls, isEmpty);

    final shortDrag = await tester.startGesture(const Offset(200, 200), kind: PointerDeviceKind.mouse);
    await shortDrag.moveBy(const Offset(4, 0));
    await tester.pump();
    await shortDrag.up();
    await tester.pump();
    expect(calls, isEmpty, reason: 'mouse slop is precise, so even a 4px drag is a drag');

    final primary = await tester.startGesture(const Offset(200, 200), kind: PointerDeviceKind.mouse);
    await primary.up();
    await tester.pump();
    expect(calls, hasLength(1));
  });

  testWidgets('semantics long press never dismisses while semantics tap does', (tester) async {
    final calls = <int>[];
    await _pumpRegion(
      tester,
      calls: calls,
      child: Center(
        child: Semantics(
          key: const Key('semantics_message'),
          button: true,
          label: 'Message',
          child: const SizedBox(width: 160, height: 60, child: Text('Message')),
        ),
      ),
    );
    final semanticsHandle = tester.ensureSemantics();
    final node = tester.semantics.find(find.byKey(const Key('semantics_message')));
    tester.binding.platformDispatcher.onSemanticsActionEvent!(
      SemanticsActionEvent(type: SemanticsAction.longPress, nodeId: node.id, viewId: tester.view.viewId),
    );
    await tester.pump();
    expect(calls, isEmpty, reason: 'VoiceOver long press belongs to the child action');
    tester.binding.platformDispatcher.onSemanticsActionEvent!(
      SemanticsActionEvent(type: SemanticsAction.tap, nodeId: node.id, viewId: tester.view.viewId),
    );
    await tester.pump();
    expect(calls, hasLength(1));
    semanticsHandle.dispose();
  });

  testWidgets('semantics tap outside this region is ignored', (tester) async {
    final calls = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Expanded(
                child: ComposerTapDismissRegion(
                  onDismiss: () => calls.add(1),
                  child: const SizedBox.expand(),
                ),
              ),
              Semantics(
                key: const Key('outside_semantics'),
                button: true,
                label: 'Outside',
                child: const SizedBox(height: 100, child: Text('Outside')),
              ),
            ],
          ),
        ),
      ),
    );
    final semanticsHandle = tester.ensureSemantics();
    final node = tester.semantics.find(find.byKey(const Key('outside_semantics')));
    tester.binding.platformDispatcher.onSemanticsActionEvent!(
      SemanticsActionEvent(type: SemanticsAction.tap, nodeId: node.id, viewId: tester.view.viewId),
    );
    await tester.pump();
    expect(calls, isEmpty);
    semanticsHandle.dispose();
  });

  testWidgets('a held physical pointer suppresses duplicate semantics dismissal', (tester) async {
    final calls = <int>[];
    await _pumpRegion(
      tester,
      calls: calls,
      child: Center(
        child: Semantics(
          key: const Key('semantics_message'),
          button: true,
          label: 'Message',
          child: const SizedBox(width: 160, height: 60, child: Text('Message')),
        ),
      ),
    );
    final semanticsHandle = tester.ensureSemantics();
    final center = tester.getCenter(find.byKey(const Key('semantics_message')));
    final gesture = await tester.startGesture(center);
    await tester.pump();
    final node = tester.semantics.find(find.byKey(const Key('semantics_message')));
    tester.binding.platformDispatcher.onSemanticsActionEvent!(
      SemanticsActionEvent(type: SemanticsAction.tap, nodeId: node.id, viewId: tester.view.viewId),
    );
    await tester.pump();
    expect(calls, isEmpty, reason: 'the inner Listener marks the physical gesture active first');

    await gesture.up();
    await tester.pump();
    expect(calls, hasLength(1), reason: 'only the physical tap dismisses on pointer-up');
    semanticsHandle.dispose();
  });
}

Future<List<int>> _pumpRegion(
  WidgetTester tester, {
  List<int>? calls,
  Widget? child,
}) async {
  final dismissals = calls ?? <int>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ComposerTapDismissRegion(
          onDismiss: () => dismissals.add(1),
          child: child ?? const SizedBox.expand(),
        ),
      ),
    ),
  );
  return dismissals;
}
