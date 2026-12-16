import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_tap_dismiss_region.dart';

void main() {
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
