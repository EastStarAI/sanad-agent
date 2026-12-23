import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/driver_main.dart';

void main() {
  testWidgets('pumps forced frames while hidden and stops when visible', (
    tester,
  ) async {
    var forced = 0;
    final keeper = DriverHiddenFrameKeeper(
      tester.binding,
      interval: const Duration(milliseconds: 100),
      scheduleForcedFrame: () => forced++,
    );
    addTearDown(keeper.dispose);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    // The app keeps the lifecycle macOS reports; only frames are pumped.
    expect(tester.binding.lifecycleState, AppLifecycleState.hidden);
    expect(tester.binding.framesEnabled, isFalse);

    await tester.pump(const Duration(milliseconds: 350));
    expect(forced, greaterThanOrEqualTo(3));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final pumped = forced;
    await tester.pump(const Duration(milliseconds: 500));
    expect(forced, pumped);
  });
}
