import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interactive_keyboard_dismiss/interactive_keyboard_dismiss.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final InteractiveKeyboardChannel bridge = InteractiveKeyboardChannel.instance;

  void setHandler(Future<Object?>? Function(MethodCall call)? handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      InteractiveKeyboardChannel.channel,
      handler == null ? null : (MethodCall call) => handler(call),
    );
  }

  tearDown(() => setHandler(null));

  test('begin degrades to not started on PlatformException and MissingPluginException', () async {
    setHandler((MethodCall call) async => throw PlatformException(code: 'refused'));
    final refused = await bridge.begin();
    expect(refused.started, isFalse);
    expect(refused.liveInsets, isFalse);
    expect(refused.systemDriven, isFalse);

    setHandler(null);
    final missing = await bridge.begin();
    expect(missing.started, isFalse);
    expect(missing.liveInsets, isFalse);
    expect(missing.systemDriven, isFalse);
  });

  test('end returns null on PlatformException and MissingPluginException', () async {
    setHandler((MethodCall call) async => throw PlatformException(code: 'end_failed'));
    expect(await bridge.end(dismiss: true, velocity: 1.2), isNull);

    setHandler(null);
    expect(await bridge.end(dismiss: true, velocity: 1.2), isNull);
  });

  test('end returns the native system decision and parses missing/unknown values safely', () async {
    setHandler((MethodCall call) async => <String, Object>{'dismissed': true, 'duration': 0.2});
    final dismissed = await bridge.end(dismiss: false, velocity: 0);
    expect(dismissed!.dismissed, isTrue);
    expect(dismissed.animationDuration, const Duration(milliseconds: 200));

    setHandler((MethodCall call) async => <String, Object>{'dismissed': false, 'duration': 0});
    final restored = await bridge.end(dismiss: true, velocity: 2);
    expect(restored!.dismissed, isFalse);
    expect(restored.animationDuration, Duration.zero);

    setHandler((MethodCall call) async => <String, Object>{});
    expect(await bridge.end(dismiss: true, velocity: 2), isNull);
    setHandler((MethodCall call) async => null);
    expect(await bridge.end(dismiss: true, velocity: 2), isNull);
  });

  test('diagnostics is non-fatal on PlatformException and MissingPluginException', () async {
    setHandler((MethodCall call) async => throw PlatformException(code: 'diag_failed'));
    expect(await bridge.diagnostics(), isEmpty);

    setHandler((MethodCall call) async => <String, Object>{'platform': 'ios'});
    expect(await bridge.diagnostics(), <String, Object>{'platform': 'ios'});

    setHandler(null);
    expect(await bridge.diagnostics(), isEmpty);
  });
}
