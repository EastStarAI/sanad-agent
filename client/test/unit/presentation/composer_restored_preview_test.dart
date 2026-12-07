import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/utils/composer_restored_preview.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGP4z8DwH4QZYAwAR8oH+WdZbrcAAAAASUVORK5CYII=',
);

String _key(String id, {String session = 'session-1'}) =>
    ComposerRestoredPreviewCache.keyFor(
      deviceId: 'agent-1',
      sessionId: session,
      attachmentId: id,
    );

void main() {
  test('a thumbnail is built from the chosen bytes and junk decodes to null', () async {
    final thumbnail = await buildComposerThumbnail(_png);
    expect(thumbnail, isNotNull);
    expect(thumbnail!.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);

    expect(await buildComposerThumbnail(Uint8List.fromList([1, 2, 3])), isNull);
    expect(await buildComposerThumbnail(Uint8List(0)), isNull);
  });

  test('entries are bounded by count and bytes, evicting the oldest', () {
    final cache = ComposerRestoredPreviewCache(maximumEntries: 2, maximumBytes: 1024);
    cache.put(_key('a'), Uint8List.fromList([1]));
    cache.put(_key('b'), Uint8List.fromList([2]));
    expect(cache.get(_key('a')), isNotNull, reason: 'reading keeps it recent');
    cache.put(_key('c'), Uint8List.fromList([3]));

    expect(cache.length, 2);
    expect(cache.get(_key('a')), isNotNull);
    expect(cache.get(_key('b')), isNull, reason: 'the oldest entry was evicted');
    expect(cache.get(_key('c')), isNotNull);

    final byteBound = ComposerRestoredPreviewCache(maximumEntries: 8, maximumBytes: 4);
    byteBound.put(_key('a'), Uint8List.fromList([1, 2, 3]));
    byteBound.put(_key('b'), Uint8List.fromList([4, 5, 6]));
    expect(byteBound.get(_key('a')), isNull);
    expect(byteBound.get(_key('b')), isNotNull);
    expect(byteBound.bytes, lessThanOrEqualTo(4));
  });

  test('a scope prune keeps only referenced rows', () {
    final cache = ComposerRestoredPreviewCache();
    cache.put(_key('a'), Uint8List.fromList([1]));
    cache.put(_key('b'), Uint8List.fromList([2]));
    cache.put(_key('other', session: 'session-2'), Uint8List.fromList([3]));

    cache.removeScope('agent-1', 'session-1', keep: {'a'});

    expect(cache.get(_key('a')), isNotNull);
    expect(cache.get(_key('b')), isNull);
    expect(cache.get(_key('other', session: 'session-2')), isNotNull,
        reason: 'another session keeps its own pixels');
  });

  test('an account change drops every retained preview', () {
    final cache = ComposerRestoredPreviewCache();
    cache.bindAccount('account-a');
    cache.put(_key('a'), Uint8List.fromList([1]));
    expect(cache.length, 1);

    cache.bindAccount('account-a');
    expect(cache.length, 1, reason: 'the same account keeps its previews');

    cache.bindAccount('account-b');
    expect(cache.length, 0);
    expect(cache.bytes, 0);

    cache.put(_key('a'), Uint8List.fromList([1]));
    cache.bindAccount(null);
    expect(cache.length, 0, reason: 'sign-out evicts as well');
  });
}
