import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/core/navigation/nav_trace.dart';

void main() {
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
}
