import 'package:flutter/material.dart';
// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/utils/markdown_block_splitter.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/incremental_markdown_body.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_block_cache.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';

void main() {
  const config = MarkdownParserConfig();

  group('lifetime, tail slots, and settle handoff', () {
    test('tail slot keeps one current revision and replaces on growth', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);

      final first = cache.acquireTail(
        slot: 'row-1',
        source: 'Hello',
        config: config,
        owner: 'row-1',
        probe: probe,
      );
      expect(first.hit, isFalse);
      expect(first.missReason, isNotNull);
      expect(probe.parseCalls, 1);
      expect(cache.entryCount, 1);

      final same = cache.acquireTail(
        slot: 'row-1',
        source: 'Hello',
        config: config,
        owner: 'row-1',
        probe: probe,
      );
      expect(same.hit, isTrue);
      expect(identical(same.entry, first.entry), isTrue);
      expect(probe.parseCalls, 1);

      final grown = cache.acquireTail(
        slot: 'row-1',
        source: 'Hello world',
        config: config,
        owner: 'row-1',
        probe: probe,
      );
      expect(grown.hit, isFalse);
      expect(probe.parseCalls, 2);
      expect(cache.entryCount, 1, reason: 'growing tail must not retain old revisions');
      expect(probe.cacheHits, 1);
      expect(probe.cacheMisses, 2);
    });

    test('settle grace survives owner release and is consumed by the terminal row', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);

      final thinking = cache.acquire(
        source: 'Completed paragraph',
        config: config,
        owner: 'thinking-row',
        probe: probe,
      );
      expect(thinking.hit, isFalse);
      expect(thinking.entry.isPinned, isTrue);

      // The thinking row unmounts before the distinct terminal row looks up.
      cache.retainForSettle('thinking-row');
      expect(thinking.entry.isPinned, isFalse);
      expect(thinking.entry.inSettleGrace, isTrue);
      expect(probe.parseCalls, 1);

      final settled = cache.acquire(
        source: 'Completed paragraph',
        config: config,
        owner: 'answer-row',
        probe: probe,
      );
      expect(settled.hit, isTrue);
      expect(identical(settled.entry, thinking.entry), isTrue);
      expect(probe.parseCalls, 1, reason: 'settle must not parse eligible blocks again');
      expect(settled.entry.isPinned, isTrue);
      expect(settled.entry.inSettleGrace, isFalse);
      expect(settled.entry.pinOwners, contains('answer-row'));
    });

    test('unconsumed settle grace expires under bounded pressure', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(
        maxSourceChars: 40,
        maxNodes: 20,
        settleGraceAdmissions: 3,
        probe: probe,
      );

      final grace = cache.acquire(
        source: 'Grace source',
        config: config,
        owner: 'thinking-row',
        probe: probe,
      );
      cache.retainForSettle('thinking-row');
      expect(grace.entry.inSettleGrace, isTrue);

      for (var i = 0; i < 3; i++) {
        cache.acquire(
          source: 'Evictor $i',
          config: config,
          owner: 'other-$i',
          probe: probe,
        );
        cache.releaseOwner('other-$i');
      }
      expect(grace.entry.inSettleGrace, isFalse);
    });

    test('releaseOwner unpins, retainForSettle keeps through lookup, clear empties', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);
      final entry = cache
          .acquire(
            source: 'Content',
            config: config,
            owner: 'row-a',
            probe: probe,
          )
          .entry;
      expect(entry.isPinned, isTrue);
      cache.releaseOwner('row-a');
      expect(entry.isPinned, isFalse);
      expect(entry.inSettleGrace, isFalse);

      cache.acquire(source: 'Content', config: config, owner: 'row-b', probe: probe);
      cache.retainForSettle('row-b');
      expect(entry.inSettleGrace, isTrue);

      cache.clear();
      expect(cache.entryCount, 0);
      expect(cache.totalSourceChars, 0);
      expect(cache.totalNodes, 0);
    });
  });

  group('bounded accounting and lookup identity', () {
    test('oversize blocks bypass the cache and still return a parse', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(
        maxSourceChars: 10,
        maxNodes: 50,
        probe: probe,
      );
      final result = cache.acquire(
        source: 'This source is longer than ten characters.',
        config: config,
        owner: 'row',
        probe: probe,
      );
      expect(result.missReason, MarkdownBlockCache.missOversize);
      expect(cache.entryCount, 0);
      expect(probe.parseCalls, 1);
      expect(probe.missReasons[MarkdownBlockCache.missOversize], 1);

      final second = cache.acquire(
        source: 'This source is longer than ten characters.',
        config: config,
        owner: 'row',
        probe: probe,
      );
      expect(second.missReason, MarkdownBlockCache.missOversize);
      expect(probe.parseCalls, 2);
    });

    test('oversize and budget-bypassed tails are never indexed as tail slots', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(
        maxSourceChars: 10,
        maxNodes: 100,
        maxEntries: 2,
        probe: probe,
      );
      const longSource = 'This source is longer than ten characters.';
      final oversize = cache.acquireTail(
        slot: 'row-oversize',
        source: longSource,
        config: config,
        owner: 'row-oversize',
        probe: probe,
      );
      expect(oversize.missReason, MarkdownBlockCache.missOversize);
      expect(cache.entryCount, 0);
      expect(cache.tailSlotCount, 0);

      final again = cache.acquireTail(
        slot: 'row-oversize',
        source: longSource,
        config: config,
        owner: 'row-oversize',
        probe: probe,
      );
      expect(again.hit, isFalse);
      expect(probe.parseCalls, 2);

      final pinned = cache.acquire(
        source: '1111111111',
        config: config,
        owner: 'active',
        probe: probe,
      );
      expect(pinned.hit, isFalse);
      expect(cache.tailSlotCount, 0);
      final budgetTail = cache.acquireTail(
        slot: 'row-budget',
        source: '2222222222',
        config: config,
        owner: 'row-budget',
        probe: probe,
      );
      expect(budgetTail.missReason, MarkdownBlockCache.missBudget);
      expect(cache.tailSlotCount, 0);
      expect(cache.entryCount, 1);
    });

    test('LRU evicts least recently used unpinned entries and reports eviction misses', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(
        maxSourceChars: 12,
        maxNodes: 100,
        maxEntries: 2,
        probe: probe,
      );
      final a = cache.acquire(source: 'AAAA', config: config, owner: 'owner-a', probe: probe);
      cache.releaseOwner('owner-a');
      final b = cache.acquire(source: 'BBBB', config: config, owner: 'owner-b', probe: probe);
      cache.releaseOwner('owner-b');
      expect(a.hit, isFalse);
      expect(b.hit, isFalse);
      expect(cache.entryCount, 2);

      // Touch A so B is the least recently used.
      expect(
        cache.acquire(source: 'AAAA', config: config, owner: 'owner-a', probe: probe).hit,
        isTrue,
      );
      cache.releaseOwner('owner-a');

      cache.acquire(source: 'CCCC', config: config, owner: 'owner-c', probe: probe);
      cache.releaseOwner('owner-c');
      expect(cache.entryCount, 2);
      expect(cache.totalSourceChars, lessThanOrEqualTo(cache.maxSourceChars));
      expect(cache.totalNodes, lessThanOrEqualTo(cache.maxNodes));

      final bAgain = cache.acquire(
        source: 'BBBB',
        config: config,
        owner: 'owner-b',
        probe: probe,
      );
      expect(bAgain.hit, isFalse);
      expect(probe.missReasons[MarkdownBlockCache.missEvicted], 1);
    });

    test('pinned active-turn entries stay within budget and force bypass on pressure', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(
        maxSourceChars: 20,
        maxNodes: 100,
        maxEntries: 2,
        probe: probe,
      );
      final pinned = cache.acquire(
        source: '1111111111',
        config: config,
        owner: 'active',
        probe: probe,
      );
      expect(pinned.hit, isFalse);
      final other = cache.acquire(
        source: '2222222222',
        config: config,
        owner: 'active',
        probe: probe,
      );
      expect(other.hit, isFalse);

      final pressure = cache.acquire(
        source: '3333333333',
        config: config,
        owner: 'other-row',
        probe: probe,
      );
      expect(pressure.missReason, MarkdownBlockCache.missBudget);
      expect(pressure.entry.source, '3333333333');
      expect(cache.entryCount, 2);
      expect(pinned.entry.isPinned, isTrue);
      expect(identical(cache.entries.firstWhere((e) => e.source == '1111111111'), pinned.entry), isTrue);
      expect(
        cache.acquire(source: '1111111111', config: config, owner: 'active', probe: probe).hit,
        isTrue,
      );
    });

    test('forced parsing does not evict another row shared pinned entry', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);
      final active = cache.acquire(
        source: 'Shared block',
        config: config,
        owner: 'row-a',
        probe: probe,
      );
      expect(active.entry.isPinned, isTrue);
      final parsesBefore = probe.parseCalls;

      final forced = cache.acquire(
        source: 'Shared block',
        config: config,
        owner: 'row-b',
        probe: probe,
        forceParse: true,
      );
      expect(forced.hit, isFalse);
      expect(identical(forced.entry, active.entry), isFalse);
      expect(probe.parseCalls, parsesBefore + 1);
      expect(cache.entryCount, 1);
      expect(active.entry.isPinned, isTrue);
      expect(active.entry.pinOwners, contains('row-a'));

      final activeAgain = cache.acquire(
        source: 'Shared block',
        config: config,
        owner: 'row-a',
        probe: probe,
      );
      expect(activeAgain.hit, isTrue);
      expect(identical(activeAgain.entry, active.entry), isTrue);
      expect(probe.parseCalls, parsesBefore + 1);
    });

    test('settle grace survives a competing admission for terminal lookup', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);
      final thinking = cache.acquire(
        source: 'Completed paragraph',
        config: config,
        owner: 'thinking-row',
        probe: probe,
      );
      cache.retainForSettle('thinking-row');
      final competing = cache.acquire(
        source: 'Other block',
        config: config,
        owner: 'other-row',
        probe: probe,
      );
      expect(competing.hit, isFalse);
      expect(competing.entry.isPinned, isTrue);

      final terminal = cache.acquire(
        source: 'Completed paragraph',
        config: config,
        owner: 'answer-row',
        probe: probe,
      );
      expect(terminal.hit, isTrue);
      expect(identical(terminal.entry, thinking.entry), isTrue);
      expect(probe.parseCalls, 2);
    });

    test('forced hash collisions verify exact source and configuration', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(
        hasher: (source, fingerprint) => 7,
        probe: probe,
      );
      final first = cache.acquire(
        source: 'Alpha',
        config: config,
        owner: 'row',
        probe: probe,
      );
      final second = cache.acquire(
        source: 'Beta',
        config: config,
        owner: 'row',
        probe: probe,
      );
      expect(first.hit, isFalse);
      expect(second.hit, isFalse);
      expect(cache.entryCount, 2);
      expect(first.entry.source, 'Alpha');
      expect(second.entry.source, 'Beta');

      final firstAgain = cache.acquire(
        source: 'Alpha',
        config: config,
        owner: 'row',
        probe: probe,
      );
      expect(firstAgain.hit, isTrue);
      expect(identical(firstAgain.entry, first.entry), isTrue);
      expect(firstAgain.entry.source, 'Alpha');

      final otherConfig = cache.acquire(
        source: 'Alpha',
        config: const MarkdownParserConfig(softLineBreak: true),
        owner: 'row',
        probe: probe,
      );
      expect(otherConfig.hit, isFalse);
      expect(otherConfig.missReason, MarkdownBlockCache.missConfigMismatch);
      expect(cache.entryCount, 3);
    });

    test('churn across consecutive long turns stays bounded after teardown', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(
        maxSourceChars: 120,
        maxNodes: 300,
        maxEntries: 6,
        settleGraceAdmissions: 4,
        probe: probe,
      );
      for (var turn = 0; turn < 25; turn++) {
        final owner = 'turn-$turn';
        for (var block = 0; block < 4; block++) {
          cache.acquire(
            source: 'Turn $turn block $block ${'x' * 8}',
            config: config,
            owner: owner,
            probe: probe,
          );
        }
        cache.retainForSettle(owner);
        expect(cache.totalSourceChars, lessThanOrEqualTo(cache.maxSourceChars));
        expect(cache.totalNodes, lessThanOrEqualTo(cache.maxNodes));
        expect(cache.entryCount, lessThanOrEqualTo(cache.maxEntries));
      }
      cache.clear();
      expect(cache.entryCount, 0);
      expect(cache.totalSourceChars, 0);
      expect(cache.totalNodes, 0);
    });
  });

  group('protected AST survives repeated builds and duplicate consumers', () {
    test('defensive deep clone isolates shared parse data from node mutation', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);
      const source = '| a |  |\n| - | - |\n\n- item\n-';
      final acquired = cache.acquire(
        source: source,
        config: config,
        owner: 'row',
        probe: probe,
      );
      final entry = acquired.entry;
      expect(entry.ast, isNotEmpty);
      expect(entry.cloneCount, 0);

      final firstClone = cache.cloneNodes(entry);
      final secondClone = cache.cloneNodes(entry);
      expect(entry.cloneCount, 2);
      expect(identical(firstClone.first, secondClone.first), isFalse);

      // Simulate MarkdownBuilder mutating empty table-cell/list children.
      md.Element? emptyCell;
      void findEmptyCell(md.Node node) {
        if (emptyCell != null) return;
        if (node is md.Element) {
          if (node.tag == 'td' && (node.children == null || node.children!.isEmpty)) {
            emptyCell = node;
            return;
          }
          for (final child in node.children ?? const <md.Node>[]) {
            findEmptyCell(child);
          }
        }
      }

      for (final node in firstClone) {
        findEmptyCell(node);
      }
      final target = emptyCell;
      if (target != null) {
        target.children!.add(md.Text('mutated'));
      }

      final thirdClone = cache.cloneNodes(entry);
      String signature(List<md.Node> nodes) {
        final buffer = StringBuffer();
        void walk(md.Node node) {
          if (node is md.Text) {
            buffer.write('T:${node.text};');
          } else if (node is md.Element) {
            buffer.write('E:${node.tag}(');
            for (final child in node.children ?? const <md.Node>[]) {
              walk(child);
            }
            buffer.write(');');
          }
        }

        for (final node in nodes) {
          walk(node);
        }
        return buffer.toString();
      }

      expect(signature(thirdClone), signature(secondClone));
      expect(signature(entry.ast), isNot(contains('mutated')));
    });

    test('duplicate equal blocks share one parse entry with distinct consumers', () {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);
      final first = cache.acquire(
        source: 'Same',
        config: config,
        owner: 'row',
        probe: probe,
      );
      final second = cache.acquire(
        source: 'Same',
        config: config,
        owner: 'row',
        probe: probe,
      );
      expect(first.hit, isFalse);
      expect(second.hit, isTrue);
      expect(identical(first.entry, second.entry), isTrue);
      expect(cache.entryCount, 1);
      cache.cloneNodes(first.entry);
      cache.cloneNodes(second.entry);
      expect(first.entry.cloneCount, 2);
    });
  });

  group('MarkdownRenderScope lifecycle', () {
    testWidgets('scope key change clears cache without remounting the child', (tester) async {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);
      final childStateKeys = <String>[];
      var childBuildCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: MarkdownRenderScope(
            scopeKey: 'device-1|session-1|0|user-1',
            probe: probe,
            cache: cache,
            child: _ScopeProbe(
              onBuild: () => childBuildCount += 1,
              onStateKey: (key) => childStateKeys.add(key),
            ),
          ),
        ),
      );

      cache.acquire(source: 'Retained', config: config, owner: 'row', probe: probe);
      expect(cache.entryCount, 1);
      expect(childBuildCount, 1);

      // Ownership epoch changes while device/session/history ids stay the same.
      await tester.pumpWidget(
        MaterialApp(
          home: MarkdownRenderScope(
            scopeKey: 'device-1|session-1|0|user-2',
            probe: probe,
            cache: cache,
            child: _ScopeProbe(
              onBuild: () => childBuildCount += 1,
              onStateKey: (key) => childStateKeys.add(key),
            ),
          ),
        ),
      );

      expect(cache.entryCount, 0);
      expect(childBuildCount, 2);
      expect(childStateKeys.length, 2);
      expect(childStateKeys[0], childStateKeys[1]);
      expect(
        MarkdownRenderScope.maybeOf(tester.element(find.byType(_ScopeProbe)))?.scopeKey,
        'device-1|session-1|0|user-2',
      );

      cache.acquire(source: 'Temp', config: config, owner: 'row', probe: probe);
      expect(cache.entryCount, 1);
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      expect(cache.entryCount, 0);
    });

    testWidgets('scope epoch change publishes a fresh cache and resets mounted consumer', (
      tester,
    ) async {
      final probe = MarkdownRenderProbe();
      final bodyKey = GlobalKey<MarkdownBlockBodyState>();
      await tester.pumpWidget(
        MaterialApp(
          home: MarkdownRenderScope(
            scopeKey: 'device-1|session-1|0|user-1:1',
            probe: probe,
            child: MarkdownBlockBody(
              key: bodyKey,
              data: 'First\n\nSecond',
              isFinal: true,
            ),
          ),
        ),
      );
      final handle1 = MarkdownRenderScope.maybeOf(bodyKey.currentContext!)!;
      final generation1 = bodyKey.currentState!.debugGeneration;
      expect(handle1.cache.entryCount, 2);

      // Same user/device/session IDs, new ownership generation.
      await tester.pumpWidget(
        MaterialApp(
          home: MarkdownRenderScope(
            scopeKey: 'device-1|session-1|0|user-1:2',
            probe: probe,
            child: MarkdownBlockBody(
              key: bodyKey,
              data: 'First\n\nSecond',
              isFinal: true,
            ),
          ),
        ),
      );
      final handle2 = MarkdownRenderScope.maybeOf(bodyKey.currentContext!)!;
      expect(identical(handle1, handle2), isFalse);
      expect(identical(handle1.cache, handle2.cache), isFalse);
      expect(handle1.cache.entryCount, 0);
      expect(handle2.cache.entryCount, 2);
      expect(bodyKey.currentState!.debugGeneration, greaterThan(generation1));
      expect(bodyKey.currentState!.debugEntryCount, 2);
      expect(
        MarkdownRenderScope.maybeOf(bodyKey.currentContext!)?.scopeKey,
        'device-1|session-1|0|user-1:2',
      );
    });

    testWidgets('scope epoch replacement clears the outgoing injected cache A', (
      tester,
    ) async {
      final probe = MarkdownRenderProbe();
      final bodyKey = GlobalKey<MarkdownBlockBodyState>();
      final cacheA = MarkdownBlockCache(probe: probe);
      final cacheB = MarkdownBlockCache(probe: probe);
      await tester.pumpWidget(
        MaterialApp(
          home: MarkdownRenderScope(
            scopeKey: 'device-1|session-1|0|user-1:1',
            probe: probe,
            cache: cacheA,
            child: MarkdownBlockBody(
              key: bodyKey,
              data: 'First\n\nSecond',
              isFinal: true,
            ),
          ),
        ),
      );
      final handleA = MarkdownRenderScope.maybeOf(bodyKey.currentContext!)!;
      expect(handleA.cache, same(cacheA));
      expect(cacheA.entryCount, 2);

      await tester.pumpWidget(
        MaterialApp(
          home: MarkdownRenderScope(
            scopeKey: 'device-1|session-1|0|user-1:2',
            probe: probe,
            cache: cacheB,
            child: MarkdownBlockBody(
              key: bodyKey,
              data: 'First\n\nSecond',
              isFinal: true,
            ),
          ),
        ),
      );
      final handleB = MarkdownRenderScope.maybeOf(bodyKey.currentContext!)!;
      expect(handleB.cache, same(cacheB));
      expect(cacheA.entryCount, 0);
      expect(cacheB.entryCount, 2);
    });

    testWidgets('scope exposes its handle and clears on dispose', (tester) async {
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);
      await tester.pumpWidget(
        MaterialApp(
          home: MarkdownRenderScope(
            scopeKey: 'k1',
            probe: probe,
            cache: cache,
            child: Builder(
              builder: (context) {
                final handle = MarkdownRenderScope.maybeOf(context);
                expect(handle, isNotNull);
                expect(handle!.cache, same(cache));
                expect(handle.probe, same(probe));
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      cache.acquire(source: 'X', config: config, owner: 'row', probe: probe);
      expect(cache.entryCount, 1);
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      expect(cache.entryCount, 0);
    });
  });
}

class _ScopeProbe extends StatefulWidget {
  const _ScopeProbe({required this.onBuild, required this.onStateKey});

  final VoidCallback onBuild;
  final ValueChanged<String> onStateKey;

  @override
  State<_ScopeProbe> createState() => _ScopeProbeState();
}

class _ScopeProbeState extends State<_ScopeProbe> {
  late final String stateKey = 'state-${identityHashCode(this)}';

  @override
  Widget build(BuildContext context) {
    widget.onBuild();
    widget.onStateKey(stateKey);
    MarkdownRenderScope.maybeOf(context);
    return const SizedBox.shrink();
  }
}
