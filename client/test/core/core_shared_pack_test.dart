import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/core/navigation/nav_trace.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/presentation/widgets/segmented_pill_bar.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'package:sanad_client/core/theme/app_color_contrast.dart';
import 'package:sanad_client/core/theme/app_color_scheme.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/driver/frame_stats_extension.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

void main() {
  group('ActivityAnimationPolicy', () {
    test('withContinuousActivityAnimationOverride overrides policy value', () {
      ActivityAnimationPolicy.withContinuousActivityAnimationOverride(true, () {
        expect(ActivityAnimationPolicy.allowContinuousActivityAnimation, isTrue);
      });

      ActivityAnimationPolicy.withContinuousActivityAnimationOverride(false, () {
        expect(ActivityAnimationPolicy.allowContinuousActivityAnimation, isFalse);
      });
    });

    test('resets override after callback finishes', () {
      final initial = ActivityAnimationPolicy.allowContinuousActivityAnimation;
      ActivityAnimationPolicy.withContinuousActivityAnimationOverride(!initial, () {
        expect(ActivityAnimationPolicy.allowContinuousActivityAnimation, equals(!initial));
      });
      expect(ActivityAnimationPolicy.allowContinuousActivityAnimation, equals(initial));
    });

    test('the caret never animates its opacity', () {
      // Flutter defaults this to true on iOS only, where the caret fade keeps
      // the engine awake for as long as a field holds focus.
      expect(ActivityAnimationPolicy.allowCaretOpacityAnimation, isFalse);
    });
  });

  test('navigation tracing stays silent unless SANAD_NAV_TRACE is enabled', () async {
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(() {
      Logger.root.level = previousLevel;
      return subscription.cancel();
    });

    navTrace('test.event', 'device=1234 session=5678');

    await Future<void>.delayed(Duration.zero);

    expect(navTraceEnabled, isFalse, reason: 'tracing is opt-in, never a default build output');
    expect(records, isEmpty, reason: 'no [NavTrace] line may reach the console by default');
  });

  test('navigation trace fragments stay bounded', () {
    expect(shortId(null), '-');
    expect(shortId(''), '-');
    expect(shortId('abc'), 'abc');
    expect(shortId('0123456789abcdef'), '01234567');
    expect(destTrace(null), 'null');
    expect(historyTrace(back: const [], current: null, forward: const []), 'back=[] current=null fwd=[]');
  });

  test('light and dark themes use the neutral default primary', () {
    const neutralPrimary = Color(0xFF252525);

    expect(AppColorScheme.light.primary, neutralPrimary);
    expect(AppColorScheme.dark.primary, neutralPrimary);
    expect(AppColorScheme.light.onPrimary, Colors.white);
    expect(AppColorScheme.dark.onPrimary, Colors.white);
    expect(AppColorScheme.midnight.primary, const Color(0xFFE8E8E8));
    expect(AppColorScheme.sepia.primary, const Color(0xFF3B2A18));
  });

  test('light theme provides distinct surface, card, and outline contrast levels', () {
    final light = AppColorScheme.light;
    final theme = AppThemes.light;

    // Card background should be elevated and pure white
    expect(theme.cardTheme.color, const Color(0xFFFFFFFF));
    // Scaffold background is separated from card and surface
    expect(theme.scaffoldBackgroundColor, const Color(0xFFEFEFEF));
    expect(light.surface, const Color(0xFFF7F7F7));
    expect(light.outline, const Color(0xFFD6D6D6));
    expect(theme.dividerTheme.color, const Color(0xFFDDDDDD));
  });

  test('dark theme provides distinct surface, card, and outline contrast levels', () {
    final dark = AppColorScheme.dark;
    final theme = AppThemes.dark;

    expect(theme.cardTheme.color, const Color(0xFF1A1A1A));
    expect(theme.scaffoldBackgroundColor, const Color(0xFF1E1E1E));
    expect(dark.surface, const Color(0xFF141414));
    expect(dark.outline, const Color(0xFF343434));
    expect(theme.dividerTheme.color, const Color(0xFF2C2C2C));
  });

  group('AppThemes TooltipTheme', () {
    test('light theme has inverted light-styled tooltip theme', () {
      final lightTheme = AppThemes.light;
      final tooltipTheme = lightTheme.tooltipTheme;

      expect(tooltipTheme, isNotNull);
      final decoration = tooltipTheme.decoration as BoxDecoration?;
      expect(decoration, isNotNull);
      expect(decoration!.color, const Color(0xFFFFFFFF));
      expect(tooltipTheme.textStyle?.color, const Color(0xFF1A1A1A));
    });

    test('dark theme has inverted dark-styled tooltip theme', () {
      final darkTheme = AppThemes.dark;
      final tooltipTheme = darkTheme.tooltipTheme;

      expect(tooltipTheme, isNotNull);
      final decoration = tooltipTheme.decoration as BoxDecoration?;
      expect(decoration, isNotNull);
      expect(decoration!.color, const Color(0xFF252525));
      expect(tooltipTheme.textStyle?.color, Colors.white);
    });

    test('midnight theme has true-black background and dark styling', () {
      final midnightTheme = AppThemes.midnight;
      expect(midnightTheme.brightness, Brightness.dark);
      expect(midnightTheme.scaffoldBackgroundColor, const Color(0xFF000000));
    });

    test('sepia theme has warm paper background and light styling', () {
      final sepiaTheme = AppThemes.sepia;
      expect(sepiaTheme.brightness, Brightness.light);
      expect(sepiaTheme.scaffoldBackgroundColor, const Color(0xFFFBF0D9));
    });

    test('themeForStyle applies customized primary color and segmentedButtonTheme', () {
      final customTheme = AppThemes.themeForStyle(
        AppThemeStyle.dark,
        primaryColor: AppPrimaryColor.rose,
      );
      expect(customTheme.colorScheme.primary, AppPrimaryColor.rose.darkColor);
      expect(customTheme.segmentedButtonTheme.style, isNotNull);
    });
  });

  final allThemes = <AppThemeStyle, ThemeData>{
    AppThemeStyle.light: AppThemes.light,
    AppThemeStyle.dark: AppThemes.dark,
    AppThemeStyle.midnight: AppThemes.midnight,
    AppThemeStyle.sepia: AppThemes.sepia,
  };

  group('AppThemes TabBar contrast', () {
    test('active label and indicator stay readable on every theme surface', () {
      allThemes.forEach((style, theme) {
        final surface = theme.scaffoldBackgroundColor;
        final tabBar = theme.tabBarTheme;

        expect(tabBar.labelColor, isNotNull, reason: '$style labelColor');
        expect(
          AppColorContrast.ratio(surface, tabBar.labelColor!),
          greaterThanOrEqualTo(AppColorContrast.minimumText),
          reason: '$style active label must be readable on its surface',
        );
        expect(tabBar.indicatorColor, isNotNull, reason: '$style indicator');
        expect(
          AppColorContrast.ratio(surface, tabBar.indicatorColor!),
          greaterThanOrEqualTo(AppColorContrast.minimumUi),
          reason: '$style indicator must be visible on its surface',
        );
        expect(tabBar.unselectedLabelColor, isNotNull);
        expect(
          AppColorContrast.ratio(surface, tabBar.unselectedLabelColor!),
          greaterThanOrEqualTo(AppColorContrast.minimumText),
          reason: '$style inactive label must stay readable',
        );
      });
    });

    test('dark and midnight active label never reuses an unreadable primary', () {
      // The neutral primary is the approved foundation; dark surfaces simply
      // cannot host it as text.
      expect(AppThemes.dark.colorScheme.primary, const Color(0xFF252525));
      expect(
        AppThemes.dark.tabBarTheme.labelColor,
        AppThemes.dark.colorScheme.onSurface,
      );
      expect(
        AppThemes.midnight.tabBarTheme.labelColor,
        AppThemes.midnight.colorScheme.primary,
      );
      expect(
        AppThemes.light.tabBarTheme.labelColor,
        AppThemes.light.colorScheme.primary,
      );
    });

    test('selected pill foreground keeps text contrast on its fill', () {
      allThemes.forEach((style, theme) {
        final scheme = theme.colorScheme;
        expect(
          AppColorContrast.ratio(scheme.primary, scheme.onPrimary),
          greaterThanOrEqualTo(AppColorContrast.minimumText),
          reason: '$style selected pill label',
        );
      });
    });

    testWidgets('dark TabBar paints the active label with the readable token', (
      tester,
    ) async {
      final theme = AppThemes.dark;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: const DefaultTabController(
            length: 2,
            child: Scaffold(
              body: TabBar(
                tabs: [Tab(text: 'First'), Tab(text: 'Second')],
              ),
            ),
          ),
        ),
      );

      final rendered = tester.widget<RichText>(
        find.descendant(
          of: find.text('First'),
          matching: find.byType(RichText),
        ),
      );
      final color = rendered.text.style!.color!;
      expect(color, theme.tabBarTheme.labelColor);
      expect(
        AppColorContrast.ratio(theme.scaffoldBackgroundColor, color),
        greaterThanOrEqualTo(AppColorContrast.minimumText),
      );
    });
  });

  group('SegmentedPillBar contrast', () {
    testWidgets('inactive segment label stays AA on the capsule in every theme', (
      tester,
    ) async {
      for (final entry in allThemes.entries) {
        final theme = entry.value;
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(entry.key),
            theme: theme,
            home: Scaffold(
              body: Center(
                child: SegmentedPillBar<String>(
                  segments: const [
                    SegmentedPillSegment(value: 'all', label: 'All'),
                    SegmentedPillSegment(
                      value: 'connected',
                      label: 'Connected',
                    ),
                  ],
                  selected: 'all',
                  onSelected: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final inactive = tester.widget<Text>(find.text('Connected'));
        final color = inactive.style!.color!;
        // The inactive pill is transparent over the capsule and steps up one
        // surface on hover/focus, so both backgrounds must clear AA.
        for (final background in [
          theme.colorScheme.surfaceContainerHigh,
          theme.colorScheme.surfaceContainerHighest,
        ]) {
          expect(
            AppColorContrast.ratio(color, background),
            greaterThanOrEqualTo(AppColorContrast.minimumText),
            reason: '${entry.key} inactive pill label $color on $background',
          );
        }
      }
    });
  });

  final blur = ImageFilter.blur(sigmaX: 4, sigmaY: 4);

  testWidgets('renders a plain backdrop filter outside a backdrop group', (
    tester,
  ) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: GlassBackdropFilter(
          filter: blur,
          child: const SizedBox(width: 10, height: 10),
        ),
      ),
    );

    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('joins the enclosing backdrop group when one is present', (
    tester,
  ) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: BackdropGroup(
          child: GlassBackdropFilter(
            filter: blur,
            child: const SizedBox(width: 10, height: 10),
          ),
        ),
      ),
    );

    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Future<String> assetFor(WidgetTester tester, String fileName) async {
    await tester.pumpWidget(MaterialApp(home: Center(child: FileExtensionIcon(fileName: fileName))));
    final picture = tester.widget<SvgPicture>(find.byType(SvgPicture));
    return (picture.bytesLoader as SvgAssetLoader).assetName;
  }

  testWidgets('HEIC, HEIF, TIFF, and AVIF images use the image icon (114 minor)', (tester) async {
    for (final name in ['photo114.heic', 'shot.HEIF', 'scan.tiff', 'scan.tif', 'still.avif']) {
      expect(await assetFor(tester, name), 'assets/file_icons/image.svg', reason: name);
    }
    expect(await assetFor(tester, 'img114_red.png'), 'assets/file_icons/image.svg');
  });

  group('summarizeFrameDurations', () {
    test('reports frame rate from the observed window', () {
      final summary = summarizeFrameDurations(
        builds: List<Duration>.filled(30, const Duration(milliseconds: 4)),
        rasters: List<Duration>.filled(30, const Duration(milliseconds: 2)),
        seconds: 1,
      );

      expect(summary.frames, 30);
      expect(summary.framesPerSecond, 30);
      expect(summary.averageBuildMs, 4);
      expect(summary.averageRasterMs, 2);
      expect(summary.jankyFrames, 0);
    });

    test('counts frames over the budget as janky', () {
      final summary = summarizeFrameDurations(
        builds: [
          const Duration(milliseconds: 10),
          const Duration(milliseconds: 30),
        ],
        rasters: [
          const Duration(milliseconds: 4),
          const Duration(milliseconds: 4),
        ],
        seconds: 2,
      );

      expect(summary.frames, 2);
      expect(summary.jankyFrames, 1);
      expect(summary.worstFrameMs, 34);
      expect(summary.framesPerSecond, 1);
    });

    test('answers zero for an empty window instead of dividing by zero', () {
      final summary = summarizeFrameDurations(
        builds: const [],
        rasters: const [],
        seconds: 0,
      );

      expect(summary.frames, 0);
      expect(summary.framesPerSecond, 0);
      expect(summary.averageBuildMs, 0);
    });
  });
}
