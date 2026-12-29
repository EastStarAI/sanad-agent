import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/driver/window_resize_extension.dart';
import 'package:sanad_client/utils/app_platform.dart';

void main() {
  tearDown(() {
    AppPlatform.overrideIsDesktop = null;
    AppPlatform.overrideIsMobile = null;
  });

  testWidgets('resize_window refuses phones with a clear reason', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;

    await expectLater(
      dispatchWindowResize(width: 800, height: 600),
      throwsA(
        isA<UnsupportedError>().having(
          (error) => error.message,
          'message',
          contains('only supported on desktop (macOS, Windows, Linux)'),
        ),
      ),
    );
  });

  testWidgets('resize_window resizes through windowManager.setBounds', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = true;
    AppPlatform.overrideIsMobile = false;
    final calls = <MethodCall>[];
    const channel = MethodChannel('window_manager');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'getBounds') {
        return {'x': 10.0, 'y': 20.0, 'width': 800.0, 'height': 600.0};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final kept = await dispatchWindowResize(width: 1200, height: 800);
    expect(kept, {
      'status': 'ok',
      'x': 10.0,
      'y': 20.0,
      'width': 1200.0,
      'height': 800.0,
    });
    expect(calls.map((call) => call.method), ['getBounds', 'setBounds']);
    final keptArgs = Map<String, dynamic>.from(calls.last.arguments as Map);
    expect(keptArgs['x'], 10.0);
    expect(keptArgs['y'], 20.0);
    expect(keptArgs['width'], 1200.0);
    expect(keptArgs['height'], 800.0);

    calls.clear();
    final moved = await dispatchWindowResize(
      width: 900,
      height: 700,
      x: 40,
      y: 60,
    );
    expect(moved['x'], 40.0);
    expect(moved['y'], 60.0);
    expect(calls.map((call) => call.method), ['setBounds']);
    final movedArgs = Map<String, dynamic>.from(calls.last.arguments as Map);
    expect(movedArgs['x'], 40.0);
    expect(movedArgs['y'], 60.0);
  });
}
