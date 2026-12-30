import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/driver/drag_extension.dart';
import 'package:sanad_client/driver/interaction_extensions.dart';
import 'package:sanad_client/driver/key_press_extension.dart';
import 'package:sanad_client/driver/ui_bounds.dart';
import 'package:sanad_client/driver/ui_inspection_text.dart';

void main() {
  group('tap hold request', () {
    test('defaults to the short press delay', () {
      final request = parseTapHoldMs(null);
      expect(request.error, isNull);
      expect(request.holdMs, tapPressDelayMs);
    });

    test('accepts a bounded long press', () {
      final request = parseTapHoldMs('800');
      expect(request.error, isNull);
      expect(request.holdMs, 800);
    });

    test('accepts an explicit zero hold', () {
      expect(parseTapHoldMs('0').holdMs, 0);
    });

    test('accepts the bound itself', () {
      expect(parseTapHoldMs('$maxTapHoldMs').holdMs, maxTapHoldMs);
    });

    test('rejects a hold beyond the bound', () {
      final request = parseTapHoldMs('${maxTapHoldMs + 1}');
      expect(request.holdMs, tapPressDelayMs);
      expect(request.error, contains('$maxTapHoldMs'));
    });

    test('rejects a negative hold', () {
      expect(parseTapHoldMs('-1').error, isNotNull);
    });

    test('rejects a non-numeric hold', () {
      expect(parseTapHoldMs('long').error, isNotNull);
    });
  });

  group('obscured target detection', () {
    /// A keyed button with an optional opaque overlay painted above it.
    Widget scene({required bool covered}) => MaterialApp(
      home: Scaffold(
        body: Stack(
          children: [
            Center(
              child: FilledButton(
                key: const ValueKey('target_btn'),
                onPressed: () {},
                child: const Text('Target'),
              ),
            ),
            if (covered)
              const Positioned.fill(
                child: ColoredBox(
                  key: ValueKey('settings_overlay'),
                  color: Color(0xFFFFFFFF),
                ),
              ),
          ],
        ),
      ),
    );

    testWidgets('resolveScrollableForTarget prefers a nested ListView over its enclosing horizontal scroller', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              key: const Key('outer_h'),
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: 400,
                child: ListView.builder(
                  key: const Key('inner_v'),
                  itemCount: 80,
                  itemExtent: 20,
                  itemBuilder: (context, index) => Text('line $index', key: Key('row_$index')),
                ),
              ),
            ),
          ),
        ),
      );

      final inner = tester.element(find.byKey(const Key('inner_v')));
      final resolved = resolveScrollableForTarget(inner)!;
      expect(resolved.position.axis, Axis.vertical);
      expect(resolved.position.maxScrollExtent, greaterThan(0));

      final leaf = tester.element(find.byKey(const Key('row_0')));
      expect(resolveScrollableForTarget(leaf)?.position.axis, Axis.vertical);
    });

    testWidgets('a covered target is reported as obstructed', (
      tester,
    ) async {
      await tester.pumpWidget(scene(covered: true));

      final target = tester.element(find.byKey(const ValueKey('target_btn')));
      final position = tester.getCenter(
        find.byKey(const ValueKey('target_btn')),
      );

      expect(describeObstruction(target, position), isNotNull);
    });

    testWidgets('an uncovered target is reported as ready', (
      tester,
    ) async {
      await tester.pumpWidget(scene(covered: false));

      final target = tester.element(find.byKey(const ValueKey('target_btn')));
      final position = tester.getCenter(
        find.byKey(const ValueKey('target_btn')),
      );

      expect(describeObstruction(target, position), isNull);
    });

    testWidgets('an empty hit path is treated as obscured', (tester) async {
      await tester.pumpWidget(scene(covered: false));

      final target = tester.element(find.byKey(const ValueKey('target_btn')));
      // A point outside the window cannot reach the target at all.
      final blockage = describeObstruction(target, const Offset(-1, -1));

      expect(blockage, isNotNull);
      expect(blockage!['obscured'], isTrue);
    });

    testWidgets('describes the topmost blocker by key and bounds', (
      tester,
    ) async {
      await tester.pumpWidget(scene(covered: true));

      final target = tester.element(find.byKey(const ValueKey('target_btn')));
      final position = tester.getCenter(
        find.byKey(const ValueKey('target_btn')),
      );
      final blockage = describeObstruction(target, position);

      expect(blockage, isNotNull);
      expect(blockage!['obscured'], isTrue);
      expect(blockage['blocker_key'], 'settings_overlay');
      expect(blockage['blocker_probe_truncated'], isNull);
      final blocker = blockage['blocker'] as Map<String, dynamic>;
      expect(blocker['type'], isNotEmpty);
      expect(blocker['bounds'], isA<Map<String, dynamic>>());
      expect(blockage['target_bounds'], isA<Map<String, dynamic>>());
    });

    testWidgets('reports no blockage for a hit that reaches the target', (
      tester,
    ) async {
      await tester.pumpWidget(scene(covered: false));

      final target = tester.element(find.byKey(const ValueKey('target_btn')));
      final position = tester.getCenter(
        find.byKey(const ValueKey('target_btn')),
      );

      expect(describeObstruction(target, position), isNull);
    });

    testWidgets('an enclosing opaque gesture detector is not an obstruction', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {},
                child: const SizedBox(
                  key: ValueKey('toolbar_icon'),
                  width: 32,
                  height: 32,
                ),
              ),
            ),
          ),
        ),
      );

      final target = tester.element(find.byKey(const ValueKey('toolbar_icon')));
      final position = tester.getCenter(
        find.byKey(const ValueKey('toolbar_icon')),
      );

      expect(describeObstruction(target, position), isNull);
    });

    testWidgets('an enclosing AbsorbPointer still obscures its child', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: AbsorbPointer(
                absorbing: true,
                child: FilledButton(
                  key: const ValueKey('absorbed_btn'),
                  onPressed: () {},
                  child: const Text('Blocked'),
                ),
              ),
            ),
          ),
        ),
      );

      final target = tester.element(find.byKey(const ValueKey('absorbed_btn')));
      final position = tester.getCenter(
        find.byKey(const ValueKey('absorbed_btn')),
      );
      final blockage = describeObstruction(target, position);

      expect(blockage, isNotNull);
      expect(blockage!['obscured'], isTrue);
    });

    testWidgets(
      'a sibling RawGestureDetector overlay still obscures the target',
      (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Center(
                  child: FilledButton(
                    key: const ValueKey('under_btn'),
                    onPressed: () {},
                    child: const Text('Under'),
                  ),
                ),
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {},
                    child: const SizedBox.expand(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final target = tester.element(find.byKey(const ValueKey('under_btn')));
        final position = tester.getCenter(
          find.byKey(const ValueKey('under_btn')),
        );
      final blockage = describeObstruction(target, position);

      expect(blockage, isNotNull);
      expect(blockage!['obscured'], isTrue);
      },
    );

    testWidgets('a covering unkeyed dialog names the covering page', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Center(
                  child: FilledButton(
                    key: const ValueKey('behind_dialog_btn'),
                    onPressed: () {},
                    child: const Text('Behind'),
                  ),
                ),
                const AlertDialog(
                  content: Text('Blocking dialog'),
                ),
              ],
            ),
          ),
        ),
      );

      final target = tester.element(
        find.byKey(const ValueKey('behind_dialog_btn')),
      );
      final position = tester.getCenter(
        find.byKey(const ValueKey('behind_dialog_btn')),
      );
      final blockage = describeObstruction(target, position);

      expect(blockage, isNotNull);
      expect(blockage!['obscured'], isTrue);
      expect(blockage['blocker_page'], 'Dialog');
    });

    testWidgets('a disabled target is refused', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: FilledButton(
                key: ValueKey('disabled_btn'),
                onPressed: null,
                child: Text('Disabled'),
              ),
            ),
          ),
        ),
      );

      final target = tester.element(find.byKey(const ValueKey('disabled_btn')));
      final position = tester.getCenter(
        find.byKey(const ValueKey('disabled_btn')),
      );
      final blockage = describeObstruction(target, position);

      expect(blockage, isNotNull);
      expect(blockage!['obscured'], isTrue);
      expect(blockage['reason'], 'disabled');
    });

    testWidgets(
      'an enclosing IgnorePointer inside a gesture wrapper obscures target',
      (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {},
                child: IgnorePointer(
                  ignoring: true,
                  child: FilledButton(
                    key: const ValueKey('ignored_btn'),
                    onPressed: () {},
                    child: const Text('Ignored'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

        final target = tester.element(
          find.byKey(const ValueKey('ignored_btn')),
        );
        final position = tester.getCenter(
          find.byKey(const ValueKey('ignored_btn')),
        );
      final blockage = describeObstruction(target, position);

      expect(blockage, isNotNull);
      expect(blockage!['obscured'], isTrue);
      },
    );

    testWidgets(
      'a point outside the actual rounded clip inside a gesture wrapper is refused',
      (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {},
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(32),
                  child: const SizedBox(
                    key: ValueKey('clipped_rounded_target'),
                    width: 100,
                    height: 100,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final finder = find.byKey(const ValueKey('clipped_rounded_target'));
      final target = tester.element(finder);
      final topLeftCorner = tester.getTopLeft(finder) + const Offset(2, 2);

      // Inside the bounding box, outside the rounded corner.
      expect(describeObstruction(target, topLeftCorner), isNotNull);
      // Inside the rounded clip.
      expect(describeObstruction(target, tester.getCenter(finder)), isNull);
      },
    );

    testWidgets('a translucent listener above the target obscures it', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Center(
                  child: FilledButton(
                    key: const ValueKey('under_translucent_btn'),
                    onPressed: () {},
                    child: const Text('Under'),
                  ),
                ),
                Positioned.fill(
                  child: Listener(
                    key: const ValueKey('translucent_layer'),
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: (_) {},
                    child: const SizedBox.expand(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final finder = find.byKey(const ValueKey('under_translucent_btn'));
      final target = tester.element(finder);
      final position = tester.getCenter(finder);

      final blockage = describeObstruction(target, position);
      expect(blockage, isNotNull);
      expect(blockage!['obscured'], isTrue);
      expect(blockage['blocker_key'], 'translucent_layer');
    });

    testWidgets(
      'a dialog ModalBarrier obscures targets behind it and names the barrier',
      (tester) async {
      late BuildContext homeContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              homeContext = context;
              return Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: FilledButton(
                    key: const ValueKey('under_barrier_btn'),
                    onPressed: () {},
                    child: const Text('Behind barrier'),
                  ),
                ),
              );
            },
          ),
        ),
      );

      unawaited(
        showDialog<void>(
          context: homeContext,
          builder: (_) => const AlertDialog(content: Text('Open dialog')),
        ),
      );
      await tester.pumpAndSettle();

      final finder = find.byKey(const ValueKey('under_barrier_btn'));
      final target = tester.element(finder);
      final blockage = describeObstruction(target, tester.getCenter(finder));

      expect(blockage, isNotNull);
      expect(blockage!['obscured'], isTrue);
      expect(blockage['blocker_page'], 'ModalBarrier');
      },
    );

    testWidgets(
      'a covering SettingsScreen above a large background tree is named',
      (tester) async {
      late BuildContext homeContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              homeContext = context;
              return Scaffold(
                body: Stack(
                  children: [
                    Column(
                      children: [
                        for (var i = 0; i < 4200; i++) const SizedBox.shrink(),
                      ],
                    ),
                    Center(
                      child: FilledButton(
                        key: const ValueKey('behind_settings_btn'),
                        onPressed: () {},
                        child: const Text('Behind settings'),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );

      unawaited(
        Navigator.of(homeContext).push(
            MaterialPageRoute<void>(
              builder: (_) => const _FakeSettingsScreen(),
            ),
        ),
      );
      await tester.pumpAndSettle();

      final finder = find.byKey(
        const ValueKey('behind_settings_btn'),
        skipOffstage: false,
      );
      final target = tester.element(finder);
      final blockage = describeObstruction(target, tester.getCenter(finder));

      expect(blockage, isNotNull);
      expect(blockage!['obscured'], isTrue);
      expect(blockage['blocker_page'], '_FakeSettingsScreen');
      expect(blockage['blocker_probe_truncated'], isNull);
      },
    );

    testWidgets(
      'a visible IconButton in ConnectorDirectory inside CapabilitiesPage TabBarView is not obscured',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Row(
                children: [
                  SizedBox(width: 333),
                  Expanded(child: _FakeCapabilitiesPage()),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final finder = find.byKey(const Key('connectors_add_custom_server'));
        final target = tester.element(finder);
        final beforeBounds = globalBoundsOf(target.renderObject);

        // Ensure the reveal helper leaves an already-visible icon inside
        // TabBarView in place instead of scrolling the page sideways and
        // leaving Scrollable's IgnorePointer active.
        final scrolled = await ensureTapTargetVisible(target);
        await tester.pump();
        expect(scrolled, isFalse);
        expect(globalBoundsOf(target.renderObject), beforeBounds);
        final blockage = describeObstruction(target, tester.getCenter(finder));
        expect(
          blockage,
          isNull,
          reason: 'after ensureTapTargetVisible: $blockage',
        );
      },
    );

    testWidgets(
      'ensureTapTargetVisible scrolls an offscreen list row without moving TabBarView',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final tabController = PageController();
        final listController = ScrollController();
        addTearDown(tabController.dispose);
        addTearDown(listController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PageView(
                controller: tabController,
                children: [
                  ListView.builder(
                    controller: listController,
                    itemCount: 40,
                    itemBuilder: (_, index) => SizedBox(
                      height: 80,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: IconButton(
                          key: ValueKey('row_btn_$index'),
                          onPressed: () {},
                          icon: const Icon(Icons.add),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox.shrink(),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final offscreen = find.byKey(
          const ValueKey('row_btn_35'),
          skipOffstage: false,
        );
        // Jump near the item so it is built in the ListView cache yet still
        // below the 900px viewport (row 35 sits at y=2800..2880).
        listController.jumpTo(35 * 80.0 - 1000);
        await tester.pump();
        expect(offscreen, findsOneWidget);

        final target = tester.element(offscreen);
        final scrolled = await ensureTapTargetVisible(target);
        await tester.pump();

        expect(scrolled, isTrue);
        expect(tabController.offset, 0.0);
        expect(
          describeObstruction(target, tester.getCenter(offscreen)),
          isNull,
        );
      },
    );

    testWidgets(
      'settleTapTargetFrame yields the laid-out position after an auto-scroll',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final listController = ScrollController();
        addTearDown(listController.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView.builder(
                controller: listController,
                itemCount: 40,
                itemBuilder: (_, index) => SizedBox(
                  height: 80,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: IconButton(
                      key: ValueKey('settle_btn_$index'),
                      onPressed: () {},
                      icon: const Icon(Icons.add),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        listController.jumpTo(35 * 80.0 - 1000);
        await tester.pump();

        final offscreen = find.byKey(
          const ValueKey('settle_btn_35'),
          skipOffstage: false,
        );
        final target = tester.element(offscreen);
        expect(await ensureTapTargetVisible(target), isTrue);
        // The scroll only moves the viewport offset; the render tree still
        // holds the pre-scroll transform until the next frame.
        final stale = globalBoundsOf(target.renderObject);

        final settled = settleTapTargetFrame();
        await tester.pump();
        await settled;

        expect(globalBoundsOf(target.renderObject), isNot(stale));
      },
    );

    testWidgets('dispatchSyntheticTap delivers one complete tap', (
      tester,
    ) async {
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: FilledButton(
                key: const ValueKey('tap_target'),
                onPressed: () => taps++,
                child: const Text('Tap'),
              ),
            ),
          ),
        ),
      );

      final target = find.byKey(const ValueKey('tap_target'));
      final dispatched = dispatchSyntheticTap(tester.getCenter(target));
      await tester.pump(const Duration(milliseconds: tapPressDelayMs));
      await dispatched;
      await tester.pump();

      expect(taps, 1);
    });
  });

  group('synthetic key press', () {
    testWidgets(
      'meta+enter reaches a queue shortcut and plain enter does not',
      (tester) async {
        var queued = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: CallbackShortcuts(
              bindings: {
                const SingleActivator(
                  LogicalKeyboardKey.enter,
                  meta: true,
                ): () => queued++,
              },
              child: const Focus(autofocus: true, child: SizedBox()),
            ),
          ),
        );

        dispatchSyntheticKeyPress('enter', {'meta'});
        expect(queued, 1);

        dispatchSyntheticKeyPress('enter', {});
        expect(queued, 1);
      },
    );

    test('an unknown key or modifier dispatches nothing', () {
      expect(() => dispatchSyntheticKeyPress('nope', {}), throwsArgumentError);
      expect(
        () => dispatchSyntheticKeyPress('enter', {'hyper'}),
        throwsArgumentError,
      );
    });

    testWidgets('letters and digits press like named keys', (tester) async {
      var lowerA = 0;
      var metaV = 0;
      String? character;
      await tester.pumpWidget(
        MaterialApp(
          home: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyA): () => lowerA++,
              const SingleActivator(LogicalKeyboardKey.keyV, meta: true):
                  () => metaV++,
            },
            child: Focus(
              autofocus: true,
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent) character = event.character;
                return KeyEventResult.ignored;
              },
              child: const SizedBox(),
            ),
          ),
        ),
      );

      dispatchSyntheticKeyPress('a', {});
      expect(lowerA, 1);
      expect(character, 'a');

      dispatchSyntheticKeyPress('a', {'meta'});
      dispatchSyntheticKeyPress('v', {'meta'});
      expect(metaV, 1);
      expect(character, 'v');
    });

    testWidgets(
      'printable keys do not edit a focused read-only field',
      (tester) async {
        final controller = TextEditingController(text: 'read only');
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: TextField(controller: controller, readOnly: true),
            ),
          ),
        );
        await tester.tap(find.byType(TextField));
        await tester.pump();
        final field = tester.widget<EditableText>(find.byType(EditableText));
        expect(field.focusNode.hasFocus, isTrue);

        dispatchSyntheticKeyPress('7', {});
        expect(controller.text, 'read only');
      },
    );

    testWidgets('letters and digits type into a focused field and shortcuts still fire', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);
      var pasteShortcut = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.keyV, meta: true):
                    () => pasteShortcut++,
              },
              child: TextField(controller: controller, focusNode: focusNode),
            ),
          ),
        ),
      );
      focusNode.requestFocus();
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);

      dispatchSyntheticKeyPress('a', {});
      dispatchSyntheticKeyPress('7', {});
      dispatchSyntheticKeyPress('z', {'shift'});
      await tester.pump();
      expect(controller.text, 'a7Z');

      dispatchSyntheticKeyPress('v', {'meta'});
      await tester.pump();
      expect(pasteShortcut, 1);
      expect(controller.text, 'a7Z');
    });
  });

  group('blocker probing', () {
    testWidgets('finds the element that owns a render object', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                key: const ValueKey('probe_target'),
                width: 40,
                height: 40,
              ),
            ),
          ),
        ),
      );

      final element = tester.element(
        find.byKey(const ValueKey('probe_target')),
      );
      final probe = probeElementForRenderObject(
        tester.element(find.byType(Scaffold)),
        element.renderObject!,
      );

      expect(probe.element, same(element));
      expect(probe.truncated, isFalse);
    });

    testWidgets('reports truncation when the bound is reached', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                key: const ValueKey('far_target'),
                width: 40,
                height: 40,
              ),
            ),
          ),
        ),
      );

      final element = tester.element(find.byKey(const ValueKey('far_target')));
      final probe = probeElementForRenderObject(
        tester.element(find.byType(Scaffold)),
        element.renderObject!,
        maxVisited: 1,
      );

      expect(probe.element, isNull);
      expect(probe.truncated, isTrue);
    });

    testWidgets('names the nearest keyed ancestor', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                key: const ValueKey('outer_key'),
                width: 40,
                height: 40,
                child: const Padding(
                  padding: EdgeInsets.all(2),
                  child: SizedBox(
                    key: ValueKey('inner_key'),
                    width: 10,
                    height: 10,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final inner = tester.element(find.byKey(const ValueKey('inner_key')));
      expect(nearestKeyedLabel(inner), 'inner_key');

      final unkeyed = tester.element(
        find
            .descendant(
              of: find.byKey(const ValueKey('outer_key')),
              matching: find.byType(Padding),
            )
            .first,
      );
      expect(nearestKeyedLabel(unkeyed), 'outer_key');
    });
  });

  group('synthetic hover dwell', () {
    test('defaults to the shared dwell', () {
      final request = parseHoverMs(null);
      expect(request.error, isNull);
      expect(request.ms, hoverDefaultMs);
    });

    test('treats an empty value as the default', () {
      expect(parseHoverMs('   ').ms, hoverDefaultMs);
      expect(parseHoverMs('   ').error, isNull);
    });

    test('accepts an explicit dwell', () {
      final request = parseHoverMs('800');
      expect(request.error, isNull);
      expect(request.ms, 800);
    });

    test('accepts a zero dwell', () {
      expect(parseHoverMs('0').ms, 0);
      expect(parseHoverMs('0').error, isNull);
    });

    test('accepts the bound itself', () {
      expect(parseHoverMs('$maxHoverMs').ms, maxHoverMs);
      expect(parseHoverMs('$maxHoverMs').error, isNull);
    });

    test('rejects a dwell beyond the bound', () {
      final request = parseHoverMs('${maxHoverMs + 1}');
      expect(request.ms, hoverDefaultMs);
      expect(request.error, contains('$maxHoverMs'));
    });

    test('rejects a negative dwell', () {
      expect(parseHoverMs('-1').error, isNotNull);
    });

    test('rejects a non-numeric dwell', () {
      expect(parseHoverMs('long').error, isNotNull);
    });
  });

  group('synthetic hover dispatch', () {
    /// A hover probe that records both callbacks, so a test proves the pointer
    /// genuinely entered the frame's own mouse-tracking pipeline and left it
    /// again, rather than only that a helper was called.
    Widget probe(List<String> events) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: MouseRegion(
            key: const ValueKey('hover_probe'),
            onEnter: (_) => events.add('enter'),
            onExit: (_) => events.add('exit'),
            child: const SizedBox(width: 80, height: 80),
          ),
        ),
      ),
    );

    testWidgets('entering and exiting fire onEnter and onExit', (tester) async {
      final events = <String>[];
      await tester.pumpWidget(probe(events));
      final center = tester.getCenter(
        find.byKey(const ValueKey('hover_probe')),
      );

      dispatchSyntheticHoverEnter(41, center);
      await tester.pump();
      expect(events, ['enter']);

      dispatchSyntheticHoverExit(41);
      await tester.pump();
      expect(events, ['enter', 'exit']);
    });

    testWidgets('the scheduled exit releases the hover on its own', (
      tester,
    ) async {
      final events = <String>[];
      await tester.pumpWidget(probe(events));
      final center = tester.getCenter(
        find.byKey(const ValueKey('hover_probe')),
      );

      dispatchSyntheticHoverEnter(42, center);
      await tester.pump();
      expect(events, ['enter']);

      scheduleSyntheticHoverExit(42, 300);
      expect(hasScheduledHoverExit(42), isTrue);

      await tester.pump(const Duration(milliseconds: 299));
      expect(events, ['enter']);

      await tester.pump(const Duration(milliseconds: 1));
      expect(events, ['enter', 'exit']);
      expect(hasScheduledHoverExit(42), isFalse);
    });

    testWidgets('an explicit exit cancels the automatic one', (tester) async {
      final events = <String>[];
      await tester.pumpWidget(probe(events));
      final center = tester.getCenter(
        find.byKey(const ValueKey('hover_probe')),
      );

      dispatchSyntheticHoverEnter(43, center);
      await tester.pump();
      scheduleSyntheticHoverExit(43, 300);

      cancelSyntheticHoverExit(43);
      expect(hasScheduledHoverExit(43), isFalse);

      await tester.pump(const Duration(seconds: 1));
      // The pointer is still over the probe, so no exit fired and none is
      // pending: the caller owns releasing it from here.
      expect(events, ['enter']);

      dispatchSyntheticHoverExit(43);
      await tester.pump();
      expect(events, ['enter', 'exit']);
    });

    testWidgets('a reveal-only hover moves the projected bounds', (
      tester,
    ) async {
      // The desktop sidebar reveals its session menu with
      // `Visibility(maintainState: true)`, so the button stays mounted while it
      // is hidden and its key cannot distinguish the two states. What changes
      // is its layout, and projected bounds are part of the tree signature, so
      // this is the evidence a `hover --verify` on such a row can rely on.
      var hovered = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) => MouseRegion(
                  key: const ValueKey('reveal_row'),
                  onEnter: (_) => setState(() => hovered = true),
                  onExit: (_) => setState(() => hovered = false),
                  child: SizedBox(
                    width: 200,
                    height: 40,
                    child: Stack(
                      alignment: Alignment.centerRight,
                      children: [
                        Visibility(
                          visible: hovered,
                          maintainState: true,
                          maintainAnimation: true,
                          child: PopupMenuButton<String>(
                            key: const ValueKey('reveal_only_menu'),
                            tooltip: '',
                            itemBuilder: (context) => const [
                              PopupMenuItem(
                                value: 'rename',
                                child: Text('Rename'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      // The button is mounted but offstage, so the projection still sees it in
      // both states; only its bounds differ.
      final menu = find.byKey(
        const ValueKey('reveal_only_menu'),
        skipOffstage: false,
      );
      expect(menu, findsOneWidget);
      final hiddenBounds = globalBoundsOf(tester.renderObject(menu));
      expect(hiddenBounds, isNotNull);

      final row = tester.getCenter(find.byKey(const ValueKey('reveal_row')));
      dispatchSyntheticHoverEnter(44, row);
      await tester.pumpAndSettle();

      expect(hovered, isTrue);
      final revealedBounds = globalBoundsOf(tester.renderObject(menu));
      expect(revealedBounds, isNotNull);
      expect(revealedBounds, isNot(hiddenBounds));

      dispatchSyntheticHoverExit(44);
      await tester.pumpAndSettle();

      expect(hovered, isFalse);
      expect(globalBoundsOf(tester.renderObject(menu)), hiddenBounds);
    });
  });

  group('text field inspection', () {
    testWidgets('reads non-obscured TextFormField controller text and hint', (
      tester,
    ) async {
      final controller = TextEditingController(text: 'custom-provider');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TextFormField(
              key: const ValueKey('provider_display_name_field'),
              controller: controller,
              decoration: const InputDecoration(hintText: 'Display name'),
            ),
          ),
        ),
      );

      final element = tester.element(
        find.byKey(const ValueKey('provider_display_name_field')),
      );
      final details = inspectableTextFieldDetails(element);
      expect(details.text, 'custom-provider');
      expect(details.hint, 'Display name');
    });

    testWidgets('never exposes obscured TextFormField controller text', (
      tester,
    ) async {
      final controller = TextEditingController(text: 'secret-value');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TextFormField(
              key: const ValueKey('secret_field'),
              controller: controller,
              obscureText: true,
            ),
          ),
        ),
      );

      final element = tester.element(
        find.byKey(const ValueKey('secret_field')),
      );
      final details = inspectableTextFieldDetails(element);
      expect(details.text, isNull);
    });
  });

  group('synthetic drag', () {
    testWidgets('a drag updates a pan gesture target without OS input', (
      tester,
    ) async {
      final updates = <Offset>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: GestureDetector(
                key: const ValueKey('drag_target'),
                behavior: HitTestBehavior.opaque,
                onPanUpdate: (details) => updates.add(details.delta),
                child: const SizedBox(width: 120, height: 80),
              ),
            ),
          ),
        ),
      );
      final center = tester.getCenter(
        find.byKey(const ValueKey('drag_target')),
      );

      await dispatchSyntheticDrag(
        center,
        const Offset(80, 0),
        durationMs: 0,
      );
      await tester.pump();

      expect(updates, isNotEmpty);
      final total = updates.fold(Offset.zero, (sum, delta) => sum + delta);
      expect(total.dx, greaterThan(30));
      expect(total.dx, lessThanOrEqualTo(80));
      expect(total.dy.abs(), lessThan(1));
    });

    test('rejects a duration beyond the Client bound', () async {
      await expectLater(
        dispatchSyntheticDrag(
          Offset.zero,
          const Offset(10, 0),
          durationMs: maxDragDurationMs + 1,
        ),
        throwsArgumentError,
      );
    });
  });

  group('scroll offset resolution', () {
    testWidgets('positive deltas move vertical down and horizontal right', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView.builder(
              key: const ValueKey('vertical_list'),
              itemCount: 50,
              itemBuilder: (context, index) =>
                  SizedBox(height: 40, child: Text('row $index')),
            ),
          ),
        ),
      );
      final vertical = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey('vertical_list')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(
        resolveScrollTargetOffset(
          position: vertical.position,
          dx: 0,
          dy: 300,
        ),
        closeTo(300, 0.01),
      );
      expect(
        resolveScrollTargetOffset(
          position: vertical.position,
          dx: 0,
          dy: -300,
        ),
        0,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              key: const ValueKey('horizontal_list'),
              scrollDirection: Axis.horizontal,
              children: [
                for (var index = 0; index < 50; index++)
                  SizedBox(width: 80, height: 50, child: Text('col $index')),
              ],
            ),
          ),
        ),
      );
      final horizontal = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey('horizontal_list')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(
        resolveScrollTargetOffset(
          position: horizontal.position,
          dx: 300,
          dy: 0,
        ),
        closeTo(300, 0.01),
      );
      expect(
        resolveScrollTargetOffset(
          position: horizontal.position,
          dx: -300,
          dy: 0,
        ),
        0,
      );
    });
  });

  group('synthetic key press', () {
    testWidgets('meta+enter reaches a queue shortcut and plain enter does not', (
      tester,
    ) async {
      var queued = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.enter, meta: true): () =>
                  queued++,
            },
            child: const Focus(autofocus: true, child: SizedBox()),
          ),
        ),
      );

      dispatchSyntheticKeyPress('enter', {'meta'});
      expect(queued, 1);

      dispatchSyntheticKeyPress('enter', {});
      expect(queued, 1);
    });

    test('an unknown key or modifier dispatches nothing', () {
      expect(() => dispatchSyntheticKeyPress('nope', {}), throwsArgumentError);
      expect(
        () => dispatchSyntheticKeyPress('enter', {'hyper'}),
        throwsArgumentError,
      );
    });
  });
}

class _FakeSettingsScreen extends StatelessWidget {
  const _FakeSettingsScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) {},
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _FakeCapabilitiesPage extends StatelessWidget {
  const _FakeCapabilitiesPage();

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Column(
        children: [
          const SizedBox(height: 96),
          const TabBar(
            tabs: [
              Tab(text: 'Connectors'),
              Tab(text: 'Skills'),
              Tab(text: 'Tools'),
            ],
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: TabBarView(
                children: const [
                  _FakeConnectorDirectory(key: Key('connectors_tab_directory')),
                  SizedBox.shrink(),
                  SizedBox.shrink(),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FakeConnectorDirectory extends StatelessWidget {
  const _FakeConnectorDirectory({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Row(
            children: [
              const Expanded(child: TextField()),
              const SizedBox(width: 8),
              IconButton(onPressed: () {}, icon: const Icon(Icons.filter_list)),
              const SizedBox(width: 4),
              IconButton(
                key: const Key('connectors_add_custom_server'),
                tooltip: 'Add custom server',
                onPressed: () {},
                icon: const Icon(Icons.add_circle_outline),
              ),
              const SizedBox(width: 4),
              IconButton(
                key: const Key('connectors_manage_custom_servers'),
                onPressed: () {},
                icon: const Icon(Icons.tune_outlined),
              ),
            ],
          ),
        ),
        const Expanded(child: SizedBox.shrink()),
      ],
    );
  }
}
