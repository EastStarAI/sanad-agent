import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_cubit.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/presentation/widgets/app_background_wrapper.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/provider_manage_widgets.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppearanceCubit appearanceCubit;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    appearanceCubit = AppearanceCubit(const AppearanceState());
  });

  tearDown(() async {
    await appearanceCubit.close();
  });

  Widget buildTestApp({required Widget child}) {
    return BlocProvider.value(
      value: appearanceCubit,
      child: MaterialApp(
        home: child,
      ),
    );
  }

  testWidgets('window over a card captures its own backdrop under the shell BackdropGroup', (tester) async {
    tester.view.physicalSize = const Size(400, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => BackdropGroup(
          child: RepaintBoundary(key: boundaryKey, child: child!),
        ),
        home: Scaffold(
          backgroundColor: Colors.white,
          body: Stack(
            children: [
              const Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 200,
                child: ColoredBox(color: Color(0xFFFF0000)),
              ),
              Center(
                child: GlassDialogSurface(
                  borderRadius: BorderRadius.circular(16),
                  child: const SizedBox(width: 200, height: 120),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(boundaryKey));
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final bytes = data!.buffer.asUint8List();
      // Just right of the red card's edge, inside the window: a grouped
      // capture (background only, no card) stays neutral there, while
      // the window's own blurred capture bleeds the card's red in.
      const x = 212;
      const y = 200;
      final i = (y * 400 + x) * 4;
      expect(bytes[i], greaterThan(bytes[i + 1] + 12));
    });
  });

  testWidgets('glass alert scrolls to a focused field and returns a result with the keyboard up', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? result;
    const field = Key('alert_field');
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return TextButton(
              onPressed: () async {
                result = await showDialog<String>(
                  context: context,
                  builder: (dialogContext) {
                    return GlassAlertDialog(
                      title: const Text('Provider address'),
                      content: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(List.filled(15, 'A long explanation of the provider address.').join(' ')),
                          const TextField(key: field),
                        ],
                      ),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
                        FilledButton(onPressed: () => Navigator.pop(dialogContext, 'saved'), child: const Text('Save')),
                      ],
                    );
                  },
                );
              },
              child: const Text('Open'),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(field).hitTestable(), findsNothing);
    await tester.ensureVisible(find.byKey(field));
    await tester.pumpAndSettle();
    expect(find.byKey(field).hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(field));
    tester.view.viewInsets = const FakeViewPadding(bottom: 290);
    await tester.enterText(find.byKey(field), 'https://example.test');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);
    expect(find.byKey(field).hitTestable(), findsOneWidget);
    expect(find.text('Cancel').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(result, 'saved');
  });

  testWidgets('AppBackgroundWrapper renders defaultTheme scaffoldBackgroundColor', (tester) async {
    await tester.pumpWidget(
      buildTestApp(
        child: const AppBackgroundWrapper(
          child: Text('Content'),
        ),
      ),
    );

    expect(find.text('Content'), findsOneWidget);
    expect(find.byType(Material), findsWidgets);
  });

  testWidgets('AppBackgroundWrapper renders solid color when solid Slate is selected', (tester) async {
    await appearanceCubit.updateBackgroundOption(AppBackgroundOption.solidSlate);

    await tester.pumpWidget(
      buildTestApp(
        child: const AppBackgroundWrapper(
          child: Text('Content'),
        ),
      ),
    );

    expect(find.text('Content'), findsOneWidget);
  });

  testWidgets('Nested AppBackgroundWrapper does not duplicate background when scope exists', (tester) async {
    await tester.pumpWidget(
      buildTestApp(
        child: const AppBackgroundWrapper(
          child: AppBackgroundWrapper(
            child: Text('Nested Content'),
          ),
        ),
      ),
    );

    expect(find.text('Nested Content'), findsOneWidget);
  });

  testWidgets('SettingsCard renders frosted translucent container when wallpaper is active', (tester) async {
    await appearanceCubit.updateBackgroundOption(AppBackgroundOption.natureForest);

    await tester.pumpWidget(
      buildTestApp(
        child: const SettingsCard(
          child: Text('Setting Item'),
        ),
      ),
    );

    expect(find.text('Setting Item'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsOneWidget);
    // The shared card glass: blur 12, card colour at the card alpha for
    // this brightness, outline .25.
    final element = tester.element(find.byType(SettingsCard));
    final theme = Theme.of(element);
    final material = tester.widget<Material>(find.byType(Material).first);
    expect(
      material.color,
      (theme.cardTheme.color ?? theme.colorScheme.surface).withValues(
        alpha: AppGlass.cardAlphaFor(element),
      ),
    );
    final frame = material.child! as Container;
    expect(
      ((frame.decoration! as BoxDecoration).border! as Border).top.color,
      theme.colorScheme.outline.withValues(alpha: AppGlass.cardBorderAlpha),
    );
    final filter = tester.widget<BackdropFilter>(find.byType(BackdropFilter)).filter;
    expect(filter, AppGlass.cardFilter);
  });

  testWidgets('ManageCard uses the same frosted card glass over a wallpaper', (tester) async {
    await appearanceCubit.updateBackgroundOption(AppBackgroundOption.natureForest);

    await tester.pumpWidget(
      buildTestApp(
        child: const ManageCard(
          child: Text('Manage Item'),
        ),
      ),
    );

    expect(find.text('Manage Item'), findsOneWidget);
    final element = tester.element(find.byType(ManageCard));
    final theme = Theme.of(element);
    final container = tester.widget<Container>(
      find.descendant(of: find.byType(ManageCard), matching: find.byType(Container)).first,
    );
    final decoration = container.decoration! as BoxDecoration;
    expect(decoration.color!.a, AppGlass.cardAlphaFor(element));
    expect(
      (decoration.border! as Border).top.color,
      theme.colorScheme.outline.withValues(alpha: AppGlass.cardBorderAlpha),
    );
    expect(
      tester.widget<BackdropFilter>(find.byType(BackdropFilter)).filter,
      AppGlass.cardFilter,
    );
  });

  testWidgets('SettingsCard renders card when defaultTheme is active', (tester) async {
    await appearanceCubit.updateBackgroundOption(AppBackgroundOption.defaultTheme);

    await tester.pumpWidget(
      buildTestApp(
        child: const SettingsCard(
          child: Text('Setting Item'),
        ),
      ),
    );

    expect(find.text('Setting Item'), findsOneWidget);
    expect(find.byType(Container), findsWidgets);
  });
}
