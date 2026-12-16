import 'package:sanad_agent/interfaces/wire_instant.dart';
import 'package:test/test.dart';

void main() {
  group('WireInstant', () {
    test('encode emits UTC ISO-8601 with Z for local and UTC instants', () {
      final local = DateTime(2026, 11, 13, 14, 50, 20, 123);
      final encoded = WireInstant.encode(local);
      expect(encoded, endsWith('Z'));
      expect(encoded, local.toUtc().toIso8601String());
      expect(DateTime.parse(encoded).isUtc, isTrue);
      expect(DateTime.parse(encoded), local.toUtc());

      final utc = DateTime.utc(2026, 11, 13, 14, 50, 20, 123);
      expect(WireInstant.encode(utc), '2026-11-13T14:50:20.123Z');
    });

    test('encodeOrNull encodes only present instants', () {
      expect(WireInstant.encodeOrNull(null), isNull);
      final local = DateTime(2026, 11, 13, 14, 50, 20);
      expect(WireInstant.encodeOrNull(local), local.toUtc().toIso8601String());
    });

    test('normalize converts zone-less and offset strings to UTC Z', () {
      final local = DateTime(2026, 11, 13, 14, 50, 20, 123);
      final naive = local.toIso8601String();
      expect(naive, isNot(endsWith('Z')));

      final normalized = WireInstant.normalize(naive) as String;
      expect(normalized, endsWith('Z'));
      expect(DateTime.parse(normalized), local.toUtc());

      final offset =
          WireInstant.normalize('2026-11-13T17:50:20.123+03:00') as String;
      expect(offset, '2026-11-13T14:50:20.123Z');

      final zulu = WireInstant.normalize('2026-11-13T14:50:20.123Z') as String;
      expect(zulu, '2026-11-13T14:50:20.123Z');
      expect(
        WireInstant.normalize('2026-08-29T00:00:00Z'),
        '2026-08-29T00:00:00Z',
      );
    });

    test('normalize leaves opaque and unparseable metadata unchanged', () {
      expect(WireInstant.normalize(null), isNull);
      expect(WireInstant.normalizeOrNull(null), isNull);
      expect(WireInstant.normalize('not-a-date'), 'not-a-date');
      expect(WireInstant.normalize(42), 42);
      expect(WireInstant.normalize(const {'key': 'value'}), const {
        'key': 'value',
      });
      final local = DateTime(2026, 11, 13, 14, 50, 20);
      expect(WireInstant.normalize(local), WireInstant.encode(local));
    });

    test('normalizeMetadata copies only when instant keys are present', () {
      final naive = DateTime(2026, 11, 13, 14, 50, 20).toIso8601String();
      const plain = <String, dynamic>{'request_id': 'req-1'};
      expect(identical(WireInstant.normalizeMetadata(plain), plain), isTrue);
      expect(WireInstant.normalizeMetadata(null), isNull);

      final metadata = <String, dynamic>{
        'request_id': 'req-1',
        'received_at': naive,
      };
      final normalized = WireInstant.normalizeMetadata(metadata)!;
      expect(identical(normalized, metadata), isFalse);
      expect(normalized['request_id'], 'req-1');
      expect(normalized['received_at'], endsWith('Z'));
      expect(metadata['received_at'], naive);
    });
  });
}
