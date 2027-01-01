import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ClipRRectLayer, ContainerLayer, Layer, RenderObject;
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

Widget _app(Widget child, {TextDirection direction = TextDirection.ltr}) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Directionality(
      textDirection: direction,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  testWidgets(
    'PickerWindow glass is blurred and not opaque, with grab handle',
    (tester) async {
      await tester.pumpWidget(
        _app(
          GlassDialogSurface(
            borderRadius: BorderRadius.circular(18),
            child: const PickerWindow(
              isSheet: true,
              title: Text('اختر النموذج'),
              slivers: [SliverToBoxAdapter(child: SizedBox(height: 10))],
            ),
          ),
        ),
      );
      expect(find.byType(GlassBackdropFilter), findsWidgets);
      final context = tester.element(find.byType(PickerWindow));
      expect(AppGlass.dialogSurface(context).a, lessThan(1));
      expect(
        AppGlass.dialogSurface(context).a,
        AppGlass.dialogSurfaceAlphaFor(context),
      );
    },
  );

  testWidgets('desktop fit-content window leaves 12px under its last content; a sheet does not', (
    tester,
  ) async {
    const lastKey = Key('last-content');
    Widget window({required bool isSheet, Widget? footer}) => _app(
      Align(
        alignment: Alignment.topLeft,
        child: Container(
          width: 480,
          constraints: const BoxConstraints(maxHeight: 600),
          child: PickerWindow(
            isSheet: isSheet,
            fitContent: true,
            footer: footer,
            title: const Text('window'),
            slivers: const [SliverToBoxAdapter(child: SizedBox(key: lastKey, height: 40))],
          ),
        ),
      ),
    );
    double gapBelowLast() =>
        tester.getBottomLeft(find.byType(PickerWindow)).dy - tester.getBottomLeft(find.byKey(lastKey)).dy;

    await tester.pumpWidget(window(isSheet: false));
    expect(gapBelowLast(), closeTo(12, 0.5));

    // A footer pads its own bottom (18 on desktop); no second gap is added.
    await tester.pumpWidget(window(isSheet: false, footer: const SizedBox(height: 20)));
    expect(gapBelowLast(), closeTo(20 + 10 + 18, 0.5));

    await tester.pumpWidget(window(isSheet: true));
    expect(gapBelowLast(), closeTo(0, 0.5));
  });

  testWidgets('header and row show exactly one check only when chosen', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        const PickerProviderHeader(
          name: 'ChatGPT',
          selected: true,
          countLabel: '5',
        ),
      ),
    );
    expect(find.byIcon(Icons.check_circle), findsOneWidget);

    await tester.pumpWidget(
      _app(const PickerProviderHeader(name: 'ChatGPT', countLabel: '5')),
    );
    expect(find.byIcon(Icons.check_circle), findsNothing);

    await tester.pumpWidget(
      _app(const PickerRow(title: 'gpt-6.2-sol', selected: true)),
    );
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
  });

  testWidgets('sticky header stays pinned and opaque over scrolled rows', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        CustomScrollView(
          slivers: [
            SliverPersistentHeader(
              pinned: true,
              delegate: PickerProviderHeaderDelegate(
                name: 'OpenCode Go',
                countLabel: '14',
              ),
            ),
            SliverList.builder(
              itemCount: 40,
              itemBuilder: (_, i) => SizedBox(height: 44, child: Text('model $i')),
            ),
          ],
        ),
      ),
    );
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('OpenCode Go'), findsOneWidget);
    expect(tester.getTopLeft(find.text('OpenCode Go')).dy, lessThan(20));
    final header = tester.widget<Container>(
      find
          .descendant(
            of: find.byType(PickerProviderHeader),
            matching: find.byType(Container),
          )
          .first,
    );
    final color = (header.decoration! as BoxDecoration).color!;
    expect(
      color.a,
      1,
      reason: 'rows under a stuck header must not read through it',
    );
  });

  testWidgets('single-line row content is vertically centred; a second line stays top-aligned', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            PickerRow(
              key: Key('row-single'),
              title: 'single-model',
              centerSingleLine: true,
              leading: SizedBox(width: 24, height: 24),
              selected: true,
            ),
            PickerRow(
              key: Key('row-default'),
              title: 'default-model',
              leading: SizedBox(width: 24, height: 24),
            ),
            PickerRow(
              key: Key('row-double'),
              title: 'double-model',
              subtitle: 'second line',
              centerSingleLine: true,
              leading: SizedBox(width: 24, height: 24),
              selected: true,
            ),
          ],
        ),
      ),
    );
    final singleRow = find.byKey(const Key('row-single'));
    final singleOffset =
        (tester.getCenter(find.descendant(of: singleRow, matching: find.text('single-model'))).dy -
                tester.getCenter(singleRow).dy)
            .abs();
    expect(singleOffset, lessThan(2), reason: 'title, leading slot and check centre in the 58 pt row');
    final defaultRow = find.byKey(const Key('row-default'));
    expect(
      tester.getCenter(defaultRow).dy - tester.getCenter(find.text('default-model')).dy,
      closeTo(10, 0.1),
      reason: 'unchanged for callers that do not opt into centring',
    );
    final doubleRow = find.byKey(const Key('row-double'));
    final doubleOffset =
        tester.getCenter(doubleRow).dy -
        tester.getCenter(find.descendant(of: doubleRow, matching: find.text('double-model'))).dy;
    expect(doubleOffset, greaterThan(4), reason: 'a row with a second line keeps its top alignment');
  });

  testWidgets('provider header count sits at the far edge in both directions', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        const SizedBox(
          width: 320,
          child: PickerProviderHeader(name: 'Groq', countLabel: '2'),
        ),
      ),
    );
    final count = find.text('2');
    expect(tester.getCenter(count).dx, greaterThan(280));

    await tester.pumpWidget(
      _app(
        const SizedBox(
          width: 320,
          child: PickerProviderHeader(name: 'Groq', countLabel: '2'),
        ),
        direction: TextDirection.rtl,
      ),
    );
    expect(tester.getCenter(find.text('2')).dx, lessThan(40));
  });

  testWidgets('provider header band is clipped to the group round corners including pinned', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        const SizedBox(
          width: 320,
          child: PickerProviderHeader(name: 'Groq', countLabel: '2'),
        ),
      ),
    );
    final clip = tester.widget<ClipRRect>(
      find
          .ancestor(
            of: find.byType(Container).first,
            matching: find.byType(ClipRRect),
          )
          .first,
    );
    expect(
      clip.borderRadius,
      const BorderRadius.vertical(top: Radius.circular(14)),
    );

    await tester.pumpWidget(
      _app(
        CustomScrollView(
          slivers: [
            SliverPickerGroup(
              headerName: 'Pinned',
              itemCount: 40,
              itemBuilder: (_, i) => SizedBox(
                height: 44,
                child: PickerRow(title: 'model $i'),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.text('Pinned'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('Pinned'),
        matching: find.byType(ClipRRect),
      ),
      findsWidgets,
    );
  });

  testWidgets('provider header draws its 1px line even when not stuck', (tester) async {
    await tester.pumpWidget(
      _app(const PickerProviderHeader(name: 'ChatGPT', countLabel: '5')),
    );
    final header = tester.widget<Container>(
      find
          .descendant(
            of: find.byType(PickerProviderHeader),
            matching: find.byType(Container),
          )
          .first,
    );
    final border = (header.decoration! as BoxDecoration).border! as Border;
    expect(border.bottom.width, 1);
    expect(border.bottom.color.a, closeTo(0.5, 0.01));
  });

  testWidgets('PickerGroup does not duplicate the provider header line', (tester) async {
    await tester.pumpWidget(
      _app(
        const PickerGroup(
          header: PickerProviderHeader(name: 'ChatGPT'),
          children: [PickerRow(title: 'gpt-6.2-sol')],
        ),
      ),
    );
    expect(find.byType(Divider), findsNothing);
  });

  testWidgets('picker group card clips rows in a rounded clip layer, not a canvas clip', (tester) async {
    await tester.pumpWidget(
      _app(
        CustomScrollView(
          slivers: [
            SliverPickerGroup(
              itemCount: 2,
              itemBuilder: (_, i) => PickerRow(
                title: 'row $i',
                selected: i == 0,
                onTap: _noop,
              ),
            ),
          ],
        ),
      ),
    );
    // A canvas clip never reaches the layers rows paint for hover/focus, so
    // the card must clip through an actual ClipRRectLayer over the whole
    // group (all four corners rounded while the group is fully on screen).
    final clips = <ClipRRectLayer>[];
    void walk(Layer layer) {
      if (layer is ClipRRectLayer) clips.add(layer);
      if (layer is ContainerLayer) {
        for (Layer? child = layer.firstChild; child != null; child = child.nextSibling) {
          walk(child);
        }
      }
    }

    // Walk every layer ancestors of the group own, from the group up to the
    // root render object (most ancestors own no layer of their own).
    RenderObject? node = tester.renderObject(find.byType(SliverPickerGroup).first);
    while (node != null) {
      final layer = node.debugLayer;
      if (layer != null) walk(layer);
      node = node.parent;
    }
    bool isGroupClip(ClipRRectLayer clip) {
      final r = clip.clipRRect;
      return r != null && r.height > 80 && r.tlRadiusX == 14 && r.blRadiusX == 14;
    }

    expect(
      clips.any(isGroupClip),
      isTrue,
      reason: 'chosen first/last row tint and ink must stay inside the card corners',
    );
  });

  testWidgets('long row title wraps instead of being cut', (tester) async {
    const longTitle =
        'a-very-long-model-name-with-many-segments-that-keeps-going-and-going '
        'and continues on another visual line when the available width runs out';
    await tester.pumpWidget(
      _app(const SizedBox(width: 220, child: PickerRow(title: longTitle))),
    );
    final size = tester.getSize(find.text(longTitle));
    expect(size.height, greaterThan(40));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Latin name keeps LTR direction and start slot in RTL', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        PickerRow(
          title: 'deepseek-v4.1-flash',
          leading: const SizedBox(key: Key('lead'), width: 24, height: 24),
        ),
        direction: TextDirection.rtl,
      ),
    );
    final text = tester.widget<Text>(find.text('deepseek-v4.1-flash'));
    expect(text.textDirection, TextDirection.ltr);
    final leadX = tester.getCenter(find.byKey(const Key('lead'))).dx;
    final titleX = tester.getCenter(find.text('deepseek-v4.1-flash')).dx;
    expect(
      leadX,
      greaterThan(titleX),
      reason: 'leading slot sits at the start (right in RTL)',
    );
  });

  testWidgets('usage ring turns orange at 70% and red at 90%', (tester) async {
    late BuildContext captured;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            captured = context;
            return const PickerUsageRing(value: 0.5);
          },
        ),
      ),
    );
    expect(
      PickerUsageRing.colorFor(captured, 0.69),
      Theme.of(captured).colorScheme.primary,
    );
    expect(PickerUsageRing.colorFor(captured, 0.7), PickerUsageRing.warnColor);
    expect(
      PickerUsageRing.colorFor(captured, 0.9),
      PickerUsageRing.dangerColor,
    );
  });

  testWidgets('SliverPickerGroup: header sticks per group, rows lazy', (tester) async {
    final controller = ScrollController();
    var built = 0;
    Widget group(String name, int offset) => SliverPickerGroup(
      headerName: name,
      itemCount: 300,
      itemBuilder: (context, i) {
        built++;
        return SizedBox(height: 44, child: PickerRow(title: 'model ${offset + i}'));
      },
    );
    await tester.pumpWidget(
      _app(
        CustomScrollView(
          controller: controller,
          slivers: [group('ProviderOne', 0), group('ProviderTwo', 300)],
        ),
      ),
    );
    // Laziness: 600 declared rows, only the visible head was built.
    expect(built, lessThan(60));
    expect(find.text('model 299'), findsNothing);

    // Scroll inside group 1: its header sticks at the top.
    controller.jumpTo(300);
    await tester.pump();
    expect(find.text('ProviderOne'), findsOneWidget);
    expect(tester.getTopLeft(find.text('ProviderOne')).dy, lessThan(20));

    // Group 2 arrives: group 1's heading leaves, group 2's sticks.
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(find.text('ProviderOne'), findsNothing);
    expect(find.text('ProviderTwo'), findsOneWidget);
    controller.dispose();
  });

  testWidgets('open picker window rebuilds from its builder, glass stays', (tester) async {
    final state = ValueNotifier<int>(0);
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => showPickerWindow<void>(
              context,
              builder: (context, isSheet) => ValueListenableBuilder<int>(
                valueListenable: state,
                builder: (context, value, _) => PickerWindow(
                  title: Text('state $value'),
                  slivers: const [SliverToBoxAdapter(child: SizedBox(height: 40))],
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('state 0'), findsOneWidget);
    expect(find.byType(GlassBackdropFilter), findsWidgets);

    state.value = 2;
    await tester.pump();
    expect(find.text('state 2'), findsOneWidget);
    expect(find.byType(GlassBackdropFilter), findsWidgets);
    state.dispose();
  });

  testWidgets('row label is read once; long header name has a tooltip', (tester) async {
    await tester.pumpWidget(
      _app(const PickerRow(title: 'unique-model-name', onTap: _noop)),
    );
    // Exactly one semantics owner carries the label (the text itself);
    // a Semantics label on top of it would show up as a second match.
    expect(find.bySemanticsLabel('unique-model-name'), findsOneWidget);

    const longName = 'a-provider-with-a-very-long-name-that-does-not-fit-the-header-row';
    await tester.pumpWidget(_app(const PickerProviderHeader(name: longName)));
    final tooltip = tester.widget<Tooltip>(
      find.ancestor(of: find.text(longName), matching: find.byType(Tooltip)),
    );
    expect(tooltip.message, longName);
  });

  testWidgets('isUpdating shows the 2px line without moving the list', (tester) async {
    Widget window({required bool updating}) => _app(
      PickerWindow(
        title: const Text('اختر النموذج'),
        isRefreshing: true,
        onRefresh: () {},
        isUpdating: updating,
        slivers: const [
          SliverToBoxAdapter(child: SizedBox(key: Key('body'), height: 40)),
        ],
      ),
    );
    await tester.pumpWidget(window(updating: false));
    final before = tester.getTopLeft(find.byKey(const Key('body'))).dy;
    expect(find.byType(LinearProgressIndicator), findsNothing);

    await tester.pumpWidget(window(updating: true));
    final progress = tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    expect(progress.minHeight, 2);
    expect(tester.getTopLeft(find.byKey(const Key('body'))).dy, before);
    // Refresh button stays in place, disabled, glyph only (no spinner):
    // only the line shows that work runs.
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    final refresh = tester.widget<IconButton>(find.byKey(const Key('picker_window_refresh_btn')));
    expect(refresh.onPressed, isNull);
  });

  testWidgets('a given scrollController drives the window list to reveal a row', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _app(
        PickerWindow(
          title: const Text('title'),
          scrollController: controller,
          slivers: const [
            SliverToBoxAdapter(child: SizedBox(key: Key('top'), height: 40)),
            SliverToBoxAdapter(child: SizedBox(key: Key('deep'), height: 2000)),
          ],
        ),
      ),
    );
    expect(controller.hasClients, isTrue);
    expect(controller.position.pixels, 0);
    controller.jumpTo(600);
    await tester.pump();
    expect(controller.position.pixels, 600);
  });
}

void _noop() {}
