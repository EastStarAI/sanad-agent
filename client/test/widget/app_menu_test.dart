import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/shared/widgets/app_menu.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

const _buttonKey = Key('menu_button');

typedef _Selected = List<String>;

Future<_Selected> _pumpButtonHost(
  WidgetTester tester, {
  required AppMenu<String> Function(BuildContext) menuBuilder,
  ThemeData? theme,
  bool rtl = false,
  bool onCanceledTracks = false,
}) async {
  final selected = <String>[];
  final canceled = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: theme ?? ThemeData.dark(),
      builder: (context, child) =>
          rtl ? Directionality(textDirection: TextDirection.rtl, child: child!) : child!,
      home: Scaffold(
        body: Center(
          child: AppMenuButton<String>(
            key: _buttonKey,
            tooltip: 'menu',
            menuBuilder: menuBuilder,
            onSelected: selected.add,
            onCanceled: onCanceledTracks ? () => canceled.add('canceled') : null,
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(_buttonKey));
  await tester.pumpAndSettle();
  return selected;
}

Finder _panel() => find.byType(AppMenuPanel<String>);

void main() {
  testWidgets('one menu paints one glass layer: blur 22, saturated, see-through, corner 20, padding 6', (
    tester,
  ) async {
    await _pumpButtonHost(
      tester,
      menuBuilder: (context) => const AppMenu<String>(
        title: 'Level',
        showCheckSlot: true,
        entries: [
          AppMenuItem<String>(key: Key('row_a'), value: 'a', label: 'Alpha', selected: true),
          AppMenuItem<String>(key: Key('row_b'), value: 'b', label: 'Beta'),
        ],
      ),
    );

    expect(_panel(), findsOneWidget);
    // One blur layer for the whole menu, never one per row.
    final blur = find.descendant(of: _panel(), matching: find.byType(BackdropFilter));
    expect(blur, findsOneWidget);
    expect(tester.widget<BackdropFilter>(blur).filter, AppGlass.menuFilter);
    expect(AppGlass.menuBlurSigma, 22);

    // Never a solid colour: the surface is the theme surface at menu alpha.
    final scheme = Theme.of(tester.element(_panel())).colorScheme;
    final glassBox = tester.widget<DecoratedBox>(
      find
          .descendant(
            of: find.descendant(of: _panel(), matching: find.byType(ClipRRect)),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is DecoratedBox &&
                  widget.decoration is BoxDecoration &&
                  (widget.decoration as BoxDecoration).color != null,
            ),
          )
          .first,
    );
    final decoration = glassBox.decoration as BoxDecoration;
    expect(decoration.color, scheme.surface.withValues(alpha: AppGlass.menuSurfaceAlphaDark));
    expect(decoration.color!.a, lessThan(1.0));
    expect(decoration.borderRadius, BorderRadius.circular(20));
    expect(decoration.border, Border.all(color: AppGlass.menuBorder(tester.element(_panel()))));

    final clip = tester.widget<ClipRRect>(
      find.descendant(of: _panel(), matching: find.byType(ClipRRect)).first,
    );
    expect(clip.borderRadius, BorderRadius.circular(20));

    final scroll = tester.widget<SingleChildScrollView>(
      find.descendant(of: _panel(), matching: find.byType(SingleChildScrollView)),
    );
    expect(scroll.padding, const EdgeInsets.all(6));
  });

  testWidgets('rows are at least 42 high with corner 14; the chosen row has a light primary tint and a check at the end', (
    tester,
  ) async {
    final selected = await _pumpButtonHost(
      tester,
      menuBuilder: (context) => const AppMenu<String>(
        showCheckSlot: true,
        entries: [
          AppMenuItem<String>(key: Key('row_a'), value: 'a', label: 'Alpha', selected: true),
          AppMenuItem<String>(key: Key('row_b'), value: 'b', label: 'Beta'),
        ],
      ),
    );

    final scheme = Theme.of(tester.element(_panel())).colorScheme;
    for (final key in ['row_a', 'row_b']) {
      final row = find.byKey(Key(key));
      expect(tester.getRect(row).height, greaterThanOrEqualTo(42));
      final ink = tester.widget<Ink>(find.descendant(of: row, matching: find.byType(Ink)));
      final decoration = ink.decoration as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(14));
      if (key == 'row_a') {
        expect(decoration.color, scheme.primary.withValues(alpha: 0.15));
      } else {
        expect(decoration.color, isNull);
      }
    }

    final chosen = find.byKey(const Key('row_a'));
    final other = find.byKey(const Key('row_b'));
    expect(find.descendant(of: chosen, matching: find.byIcon(Icons.check)), findsOneWidget);
    expect(find.descendant(of: other, matching: find.byIcon(Icons.check)), findsNothing);
    final check = tester.getRect(find.descendant(of: chosen, matching: find.byIcon(Icons.check)));
    final label = tester.getRect(find.descendant(of: chosen, matching: find.text('Alpha')));
    expect(check.center.dx, greaterThan(label.center.dx), reason: 'LTR: the check sits at the end');

    await tester.tap(chosen);
    await tester.pumpAndSettle();
    expect(selected, ['a']);
    expect(_panel(), findsNothing);
  });

  testWidgets('RTL puts the chosen check at the end of the row, on the left', (tester) async {
    await _pumpButtonHost(
      tester,
      rtl: true,
      menuBuilder: (context) => const AppMenu<String>(
        showCheckSlot: true,
        entries: [
          AppMenuItem<String>(key: Key('row_a'), value: 'a', label: 'Alpha', selected: true),
        ],
      ),
    );
    final check = tester.getRect(
      find.descendant(of: find.byKey(const Key('row_a')), matching: find.byIcon(Icons.check)),
    );
    final label = tester.getRect(
      find.descendant(of: find.byKey(const Key('row_a')), matching: find.text('Alpha')),
    );
    expect(check.center.dx, lessThan(label.center.dx));
  });

  testWidgets('title, leading icon, second line, destructive and disabled rows', (tester) async {
    final selected = await _pumpButtonHost(
      tester,
      menuBuilder: (context) => AppMenu<String>(
        title: 'Actions',
        titleKey: const Key('menu_title'),
        entries: [
          AppMenuItem<String>(
            key: const Key('row_leading'),
            value: 'leading',
            label: 'With details',
            leading: const Icon(Icons.shield_outlined, key: Key('row_icon')),
            details: const [AppMenuDetail('Second line')],
          ),
          const AppMenuItem<String>(
            key: Key('row_destructive'),
            value: 'delete',
            label: 'Delete',
            destructive: true,
          ),
          const AppMenuItem<String>(
            key: Key('row_disabled'),
            label: 'Status only',
            enabled: false,
          ),
        ],
      ),
    );

    expect(find.byKey(const Key('menu_title')), findsOneWidget);
    expect(find.text('Actions'), findsOneWidget);
    expect(find.byKey(const Key('row_icon')), findsOneWidget);
    expect(find.text('Second line'), findsOneWidget);
    final scheme = Theme.of(tester.element(_panel())).colorScheme;
    final destructiveLabel = tester.widget<Text>(
      find.descendant(of: find.byKey(const Key('row_destructive')), matching: find.text('Delete')),
    );
    expect(destructiveLabel.style!.color, scheme.error);

    await tester.tap(find.byKey(const Key('row_disabled')));
    await tester.pumpAndSettle();
    expect(selected, isEmpty, reason: 'a disabled row selects nothing');
    expect(_panel(), findsOneWidget, reason: 'a disabled row keeps the menu open');

    await tester.tap(find.byKey(const Key('row_leading')));
    await tester.pumpAndSettle();
    expect(selected, ['leading']);
  });

  testWidgets('the framework menu route keeps semantics, focus, Escape, keyboard activation and closing outside', (
    tester,
  ) async {
    var canceled = 0;
    final selected = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Center(
            child: AppMenuButton<String>(
              key: _buttonKey,
              tooltip: 'menu',
              menuBuilder: (context) => const AppMenu<String>(
                entries: [
                  AppMenuItem<String>(key: Key('row_a'), value: 'a', label: 'Alpha'),
                  AppMenuItem<String>(key: Key('row_b'), value: 'b', label: 'Beta'),
                ],
              ),
              onSelected: selected.add,
              onCanceled: () => canceled++,
            ),
          ),
        ),
      ),
    );

    // Semantics: the route still names a menu and each row is a menu item.
    final semantics = tester.ensureSemantics();
    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.role == SemanticsRole.menu),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.role == SemanticsRole.menuItem),
      findsNWidgets(2),
    );

    // Arrow keys move focus onto the first row and Enter activates it.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    final focusContext = FocusManager.instance.primaryFocus?.context;
    expect(focusContext, isNotNull);
    expect(
      focusContext!.findAncestorWidgetOfExactType<AppMenuRow<String>>(),
      isNotNull,
      reason: 'keyboard focus lands on a menu row',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selected, ['a']);
    expect(_panel(), findsNothing);

    // Escape closes the menu without a selection.
    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_panel(), findsNothing);
    expect(canceled, 1);

    // Tapping outside closes the menu.
    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    expect(_panel(), findsNothing);
    expect(canceled, 2);

    // Tapping a row selects its value.
    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('row_b')));
    await tester.pumpAndSettle();
    expect(selected, ['a', 'b']);
    semantics.dispose();
  });

  testWidgets('a removed unanchored trigger does not leave a broken popup on resize', (tester) async {
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: visible,
            builder: (context, value, _) => value
                ? AppMenuButton<String>(
                    key: _buttonKey,
                    icon: const Icon(Icons.more_vert),
                    menuBuilder: (_) => const AppMenu(
                      entries: [AppMenuItem(value: 'a', label: 'A')],
                    ),
                  )
                : const SizedBox(),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();
    expect(_panel(), findsOneWidget);
    visible.value = false;
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(410, 710);
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(_panel(), findsNothing);
  });

  testWidgets('Tab skips disabled and native Back dismisses', (tester) async {
    String? chosen;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppMenuButton<String>(
            key: _buttonKey,
            icon: const Icon(Icons.more_vert),
            menuBuilder: (_) => const AppMenu(
              entries: [
                AppMenuItem(value: 'a', label: 'A'),
                AppMenuItem(value: 'b', label: 'B', enabled: false),
                AppMenuItem(value: 'c', label: 'C'),
              ],
            ),
            onSelected: (v) => chosen = v,
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(chosen, 'c');
    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_panel(), findsNothing);
  });

  testWidgets('a long list scrolls inside the glass and the panel stays inside the screen', (tester) async {
    tester.view.physicalSize = const Size(400, 320);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpButtonHost(
      tester,
      menuBuilder: (context) => AppMenu<String>(
        entries: [
          for (var i = 0; i < 24; i++)
            AppMenuItem<String>(key: Key('row_$i'), value: '$i', label: 'Row $i'),
        ],
      ),
    );

    final panelRect = tester.getRect(_panel());
    expect(panelRect.top, greaterThanOrEqualTo(8));
    expect(panelRect.bottom, lessThanOrEqualTo(320 - 8));
    final scroll = find.descendant(of: _panel(), matching: find.byType(Scrollable));
    expect(tester.state<ScrollableState>(scroll).position.maxScrollExtent, greaterThan(0));

    final before = tester.getRect(find.byKey(const Key('row_0'))).top;
    await tester.drag(find.byKey(const Key('row_3')), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(const Key('row_0'))).top, lessThan(before));
    expect(tester.getRect(_panel()), panelRect, reason: 'scrolling moves rows, not the glass');
  });

  testWidgets('measured height matches the laid-out panel height in English, Arabic and large text', (
    tester,
  ) async {
    const detail = 'Runs commands without asking';
    for (final rtl in [false, true]) {
      for (final scale in [1.0, 1.4]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final menu = AppMenu<String>(
          title: 'Permission level',
          width: 250,
          showCheckSlot: true,
          entries: const [
            AppMenuItem<String>(
              key: Key('row_a'),
              value: 'a',
              label: 'Full Access',
              leading: Icon(Icons.shield_outlined, size: 20),
              details: [AppMenuDetail(detail)],
              selected: true,
            ),
            AppMenuItem<String>(
              key: Key('row_b'),
              value: 'b',
              label: 'Default',
              leading: Icon(Icons.shield_outlined, size: 20),
              details: [AppMenuDetail('Asks before sensitive commands')],
            ),
          ],
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            builder: (context, child) =>
                Directionality(textDirection: rtl ? TextDirection.rtl : TextDirection.ltr, child: child!),
            home: Scaffold(
              body: Center(
                child: AppMenuButton<String>(
                  key: _buttonKey,
                  tooltip: 'menu',
                  menuBuilder: (context) => menu,
                ),
              ),
            ),
          ),
        );
        final buttonContext = tester.element(find.byKey(_buttonKey));
        final predicted = AppMenuMetrics.panelHeight(buttonContext, menu, 250);
        await tester.tap(find.byKey(_buttonKey));
        await tester.pumpAndSettle();
        final actual = tester.getRect(_panel());
        expect(actual.width, 250);
        expect(actual.height, closeTo(predicted, 0.01), reason: 'rtl=$rtl scale=$scale');
        await tester.tapAt(const Offset(2, 2));
        await tester.pumpAndSettle();
      }
    }
  });

  group('opens above its anchor', () {
    const anchorBoxKey = Key('menu_anchor');

    Future<Rect> pumpAnchored(
      WidgetTester tester, {
      required AppMenu<String> menu,
      Size size = const Size(420, 800),
      double keyboard = 0,
      bool anchored = true,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (keyboard > 0) {
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        addTearDown(tester.view.resetViewInsets);
      }
      final anchorKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: 8,
                  left: 20,
                  child: AppMenuButton<String>(
                    key: _buttonKey,
                    tooltip: 'menu',
                    openAboveAnchorKey: anchored ? anchorKey : null,
                    menuBuilder: (context) => menu,
                  ),
                ),
                Positioned(
                  left: 20,
                  right: 20,
                  bottom: 0,
                  child: SizedBox(
                    key: anchorBoxKey,
                    height: 120,
                    child: SizedBox.expand(key: anchorKey),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(_buttonKey));
      await tester.pumpAndSettle();
      expect(_panel(), findsOneWidget);
      return tester.getRect(find.byKey(anchorBoxKey));
    }

    testWidgets('bottom sits exactly 8 above the anchor and the menu stays on screen', (tester) async {
      const menu = AppMenu<String>(
        title: 'Thinking level',
        width: 210,
        showCheckSlot: true,
        entries: [
          AppMenuItem<String>(key: Key('row_a'), value: 'a', label: 'High', selected: true),
          AppMenuItem<String>(key: Key('row_b'), value: 'b', label: 'Medium'),
        ],
      );
      final anchor = await pumpAnchored(tester, menu: menu);
      final panel = tester.getRect(_panel());
      expect(panel.bottom, closeTo(anchor.top - 8, 0.01));
      expect(panel.top, greaterThanOrEqualTo(8));
      expect(panel.center.dx, closeTo(anchor.center.dx, 0.01));
      expect(panel.width, 210);
    });

    testWidgets('fits above the anchor with the keyboard open and never covers it', (tester) async {
      final menu = AppMenu<String>(
        width: 250,
        showCheckSlot: true,
        entries: [
          for (var i = 0; i < 10; i++)
            AppMenuItem<String>(key: Key('row_$i'), value: '$i', label: 'Row $i'),
        ],
      );
      final anchor = await pumpAnchored(tester, menu: menu, keyboard: 300);
      final panel = tester.getRect(_panel());
      expect(anchor.top, lessThan(800 - 300), reason: 'the keyboard lifts the composer anchor');
      expect(panel.bottom, closeTo(anchor.top - 8, 0.01));
      expect(panel.top, greaterThanOrEqualTo(8));
      final scroll = find.descendant(of: _panel(), matching: find.byType(Scrollable));
      expect(tester.state<ScrollableState>(scroll).position.maxScrollExtent, greaterThan(0));
    });

    testWidgets('a small window caps the height, keeps the gap and scrolls the long list', (tester) async {
      final menu = AppMenu<String>(
        width: 250,
        showCheckSlot: true,
        entries: [
          for (var i = 0; i < 12; i++)
            AppMenuItem<String>(key: Key('row_$i'), value: '$i', label: 'Row $i'),
        ],
      );
      final anchor = await pumpAnchored(tester, menu: menu, size: const Size(360, 420));
      final panel = tester.getRect(_panel());
      expect(panel.bottom, closeTo(anchor.top - 8, 0.01));
      expect(panel.top, greaterThanOrEqualTo(8));
      expect(panel.top, closeTo(8, 0.01), reason: 'the menu uses the whole space above the anchor');
      final scroll = find.descendant(of: _panel(), matching: find.byType(Scrollable));
      expect(tester.state<ScrollableState>(scroll).position.maxScrollExtent, greaterThan(0));
    });

    testWidgets('without an anchor the same button keeps the framework placement', (tester) async {
      const menu = AppMenu<String>(
        width: 210,
        entries: [AppMenuItem<String>(key: Key('row_a'), value: 'a', label: 'High')],
      );
      await pumpAnchored(tester, menu: menu, anchored: false);
      final button = tester.getRect(find.byKey(_buttonKey));
      final panel = tester.getRect(_panel());
      expect(
        (panel.top - button.top).abs(),
        lessThan(1),
        reason: 'framework PopupMenuPosition.over starts the menu at the button top',
      );
    });

    testWidgets('the menu follows an anchor that grows and shrinks and updates the height cap without a window resize', (tester) async {
      final anchor = GlobalKey();
      final height = ValueNotifier(120.0);
      addTearDown(height.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ValueListenableBuilder(
                valueListenable: height,
                builder: (context, h, trigger) =>
                    SizedBox(key: anchor, height: h, child: Center(child: trigger)),
                child: AppMenuButton<String>(
                  key: _buttonKey,
                  icon: const Icon(Icons.more_vert),
                  openAboveAnchorKey: anchor,
                  menuBuilder: (_) => AppMenu<String>(
                    width: 210,
                    entries: [for (var i = 0; i < 30; i++) AppMenuItem(value: '$i', label: 'Row $i')],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(_buttonKey));
      await tester.pumpAndSettle();
      expect(tester.getRect(_panel()).bottom, closeTo(tester.getRect(find.byKey(anchor)).top - 8, 0.01));

      height.value = 400;
      await tester.pumpAndSettle();
      expect(
        tester.getRect(_panel()).bottom,
        closeTo(tester.getRect(find.byKey(anchor)).top - 8, 0.01),
        reason: 'the menu follows the grown anchor instead of covering it',
      );

      height.value = 90;
      await tester.pumpAndSettle();
      expect(tester.getRect(_panel()).bottom, closeTo(tester.getRect(find.byKey(anchor)).top - 8, 0.01));
    });

    testWidgets('the menu follows the anchor on a window resize', (tester) async {
      tester.view.physicalSize = const Size(420, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final anchor = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: 8,
                  left: 20,
                  child: AppMenuButton<String>(
                    key: _buttonKey,
                    icon: const Icon(Icons.more_vert),
                    openAboveAnchorKey: anchor,
                    menuBuilder: (_) => const AppMenu(
                      width: 210,
                      entries: [AppMenuItem(value: 'a', label: 'A')],
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 120,
                  child: SizedBox.expand(key: anchor),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(_buttonKey));
      await tester.pumpAndSettle();
      expect(tester.getRect(_panel()).bottom, closeTo(800 - 120 - 8, 0.01));
      tester.view.physicalSize = const Size(420, 600);
      await tester.pumpAndSettle();
      expect(tester.getRect(_panel()).bottom, closeTo(600 - 120 - 8, 0.01));
    });
  });

  group('menu alignment', () {
    Future<Rect> pumpAligned(
      WidgetTester tester, {
      required AppMenuAlign align,
      required bool rtl,
      double? buttonLeft,
      double anchorLeft = 0,
      double anchorRightInset = 0,
    }) async {
      tester.view.physicalSize = const Size(440, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final anchorKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
            child: Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    top: 100,
                    left: buttonLeft ?? (rtl ? 300 : 140),
                    child: AppMenuButton<String>(
                      key: _buttonKey,
                      icon: const Icon(Icons.more_vert),
                      openAboveAnchorKey: anchorKey,
                      openAboveAlign: align,
                      menuBuilder: (_) => const AppMenu(
                        width: 210,
                        entries: [AppMenuItem(value: 'a', label: 'A')],
                      ),
                    ),
                  ),
                  Positioned(
                    left: anchorLeft,
                    right: anchorRightInset,
                    bottom: 0,
                    height: 120,
                    child: SizedBox.expand(key: anchorKey),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(_buttonKey));
      await tester.pumpAndSettle();
      return tester.getRect(_panel());
    }

    testWidgets('the permission alignment follows the button leading edge beside a panel', (tester) async {
      // RTL with a 140-wide sidebar on the right: the anchor starts 140
      // inside the screen, so the menu follows the button's leading edge.
      final rtlPanel = await pumpAligned(
        tester,
        align: AppMenuAlign.buttonStartInAnchor,
        rtl: true,
        buttonLeft: 200,
        anchorRightInset: 140,
      );
      expect(rtlPanel.right, closeTo(tester.getRect(find.byKey(_buttonKey)).right, 0.01));
      expect(rtlPanel.bottom, closeTo(800 - 120 - 8, 0.01), reason: 'the menu stays 8 above the anchor');
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();

      final ltrPanel = await pumpAligned(
        tester,
        align: AppMenuAlign.buttonStartInAnchor,
        rtl: false,
        buttonLeft: 200,
        anchorLeft: 140,
      );
      expect(ltrPanel.left, closeTo(tester.getRect(find.byKey(_buttonKey)).left, 0.01));
      expect(ltrPanel.bottom, closeTo(800 - 120 - 8, 0.01));
    });

    testWidgets('the permission alignment keeps the approved screen-start picture on a full-width anchor', (
      tester,
    ) async {
      // Phone/narrow window: the anchor fills the screen, so the menu stays
      // 16 from the screen start edge exactly as before, not button-aligned
      // (the button sits behind the row's leading controls).
      final rtlPanel = await pumpAligned(tester, align: AppMenuAlign.buttonStartInAnchor, rtl: true);
      expect(rtlPanel.right, closeTo(440 - 16, 0.01));
      expect(rtlPanel.bottom, closeTo(800 - 120 - 8, 0.01), reason: 'the menu stays 8 above the anchor');
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();

      final ltrPanel = await pumpAligned(tester, align: AppMenuAlign.buttonStartInAnchor, rtl: false);
      expect(ltrPanel.left, closeTo(16, 0.01));
      expect(ltrPanel.bottom, closeTo(800 - 120 - 8, 0.01));
    });

    testWidgets('the permission alignment moves only as far as needed to stay 16 inside the anchor', (
      tester,
    ) async {
      // RTL with a 140-wide sidebar on the right: the anchor (chat column)
      // ends at 300, so a button-aligned menu ending at the button's right
      // edge (288) moves to 16 inside the anchor's end edge (284).
      final rtlPanel = await pumpAligned(
        tester,
        align: AppMenuAlign.buttonStartInAnchor,
        rtl: true,
        buttonLeft: 240,
        anchorRightInset: 140,
      );
      expect(rtlPanel.right, closeTo(440 - 140 - 16, 0.01));
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();

      // LTR mirror: a 140-wide panel on the left, the menu moves to 16
      // inside the anchor's start edge.
      final ltrPanel = await pumpAligned(
        tester,
        align: AppMenuAlign.buttonStartInAnchor,
        rtl: false,
        buttonLeft: 150,
        anchorLeft: 140,
      );
      expect(ltrPanel.left, closeTo(140 + 16, 0.01));
    });

    testWidgets('button alignment follows the button leading edge in both directions', (tester) async {
      final rtlPanel = await pumpAligned(tester, align: AppMenuAlign.buttonStart, rtl: true);
      final rtlButton = tester.getRect(find.byKey(_buttonKey));
      expect(rtlPanel.right, closeTo(rtlButton.right, 0.01));
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();

      final ltrPanel = await pumpAligned(tester, align: AppMenuAlign.buttonStart, rtl: false);
      final ltrButton = tester.getRect(find.byKey(_buttonKey));
      expect(ltrPanel.left, closeTo(ltrButton.left, 0.01));
    });
  });

  testWidgets('the elevation shadow paints outside the panel only so the glass stays see-through', (tester) async {
    await _pumpButtonHost(
      tester,
      menuBuilder: (context) => const AppMenu<String>(
        entries: [AppMenuItem<String>(value: 'a', label: 'Alpha')],
      ),
    );
    // The glass decoration carries no box shadow behind its translucent fill.
    final shadowed = find.descendant(
      of: _panel(),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            ((widget.decoration as BoxDecoration).boxShadow?.isNotEmpty ?? false),
      ),
    );
    expect(shadowed, findsNothing);
    final shadowPaint = find.descendant(
      of: _panel(),
      matching: find.byWidgetPredicate((widget) => widget is CustomPaint && widget.painter != null),
    );
    expect(shadowPaint, findsOneWidget);
  });

  testWidgets('live preview shows one blur layer even when the panel sits over other glass', (tester) async {
    // A glass surface behind the menu must not be doubled by the menu itself.
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Stack(
            children: [
              Positioned.fill(
                child: GlassBackdropFilter(
                  filter: AppGlass.cardFilter,
                  child: const ColoredBox(color: Colors.transparent),
                ),
              ),
              Center(
                child: AppMenuButton<String>(
                  key: _buttonKey,
                  tooltip: 'menu',
                  menuBuilder: (context) => const AppMenu<String>(
                    entries: [AppMenuItem<String>(value: 'a', label: 'Alpha')],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: _panel(), matching: find.byType(BackdropFilter)),
      findsOneWidget,
    );
  });
}
