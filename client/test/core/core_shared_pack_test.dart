import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/core/navigation/nav_trace.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';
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

  test('light and dark themes use the application primary color', () {
    const applicationPrimary = Color(0xFF60A5FA);
    const onApplicationPrimary = Color(0xFF0A0A0A);

    expect(AppColorScheme.light.primary, applicationPrimary);
    expect(AppColorScheme.dark.primary, applicationPrimary);
    expect(AppColorScheme.light.onPrimary, onApplicationPrimary);
    expect(AppColorScheme.dark.onPrimary, onApplicationPrimary);
  });

  test('light theme provides distinct surface, card, and outline contrast levels', () {
    final light = AppColorScheme.light;
    final theme = AppThemes.light;

    // Card background should be elevated and pure white
    expect(theme.cardTheme.color, const Color(0xFFFFFFFF));
    // Scaffold background is separated from card and surface
    expect(theme.scaffoldBackgroundColor, const Color(0xFFEFEFEF));
    expect(light.surface, const Color(0xFFF4F4F5));
    expect(light.outline, const Color(0xFFDCDDE0));
    expect(theme.dividerTheme.color, const Color(0xFFDCDDE0));
  });

  test('dark theme provides distinct surface, card, and outline contrast levels', () {
    final dark = AppColorScheme.dark;
    final theme = AppThemes.dark;

    expect(theme.cardTheme.color, const Color(0xFF252525));
    expect(theme.scaffoldBackgroundColor, const Color(0xFF1E1E1E));
    expect(dark.surface, const Color(0xFF171717));
    expect(dark.outline, const Color(0xFF2D2D2D));
    expect(theme.dividerTheme.color, const Color(0xFF2D2D2D));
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
