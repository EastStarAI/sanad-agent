import 'dart:convert';

import 'package:sanad_agent/capabilities/discovery/deferred_tool_catalog.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:test/test.dart';

import '../../support/deferred_connector_fixture.dart';

/// Builds [count] connector tools on one server, for scale and budget checks.
List<LocalToolSpec> _manySpecs(int count) => [
  for (var index = 0; index < count; index++)
    connectorToolSpec(
      server: 'bulk',
      name: 'operation_$index',
      description: 'Bulk operation number $index provided by the bulk server.',
      inputSchema: const {
        'type': 'object',
        'properties': {
          'id': {'type': 'string'},
        },
      },
    ),
];

void main() {
  group('DeferredToolCatalog', () {
    late DeferredToolCatalog catalog;

    setUp(() {
      catalog = DeferredToolCatalog(representativeConnectorSpecs());
    });

    test('lists every deferred name in one deterministic listing', () {
      final first = catalog.listing;
      final second = DeferredToolCatalog(
        representativeConnectorSpecs().reversed,
      ).listing;

      expect(first, equals(second));
      for (final spec in representativeConnectorSpecs()) {
        expect(first, contains(spec.name));
      }
      // Name sorted, so the listing starts with the first name in byte order.
      expect(first.startsWith('mcp__github__create_branch'), isTrue);
    });

    test('keeps a large listing inside its entry and character budgets', () {
      final large = DeferredToolCatalog(_manySpecs(120));

      final listing = large.listing;
      final listed = listing.split(', ').length - 1;

      expect(large.length, 120);
      expect(
        listed,
        lessThanOrEqualTo(DeferredToolCatalog.maxListingEntries),
      );
      expect(listed, DeferredToolCatalog.maxListingEntries);
      expect(
        listing.length,
        lessThanOrEqualTo(DeferredToolCatalog.maxListingCharacters),
      );
      expect(listing, endsWith(', +80 more'));
      // Byte-identical on a rebuild, truncation marker included.
      expect(DeferredToolCatalog(_manySpecs(120)).listing, equals(listing));
    });

    test('ranks a full namespaced tool name to exactly that tool', () {
      final search = catalog.search('mcp__github__create_issue');

      expect(search.matched, 1);
      expect(search.results.single.name, 'mcp__github__create_issue');
      expect(search.mostSelectiveToken, 'mcp__github__create_issue');
    });

    test('admits only results that match the most selective token', () {
      final search = catalog.search('github create issue');

      expect(search.mostSelectiveToken, 'create');
      expect(search.matched, 6);
      for (final entry in search.results) {
        final haystack = '${entry.name} ${entry.title}'.toLowerCase();
        expect(haystack, contains('create'), reason: entry.name);
      }
      expect(
        search.results.map((entry) => entry.name),
        isNot(contains('mcp__linear__list_issues')),
      );
    });

    test('admits nothing when no tool covers the query', () {
      final search = catalog.search('send email to a customer');

      expect(search.results, isEmpty);
      expect(search.matched, 0);
      expect(search.truncated, isFalse);
      expect(search.mostSelectiveToken, isNotNull);
      expect(search.toJson()['hint'], isNotNull);
    });

    test('a large catalog admits nothing for an uncovered query', () {
      final large = DeferredToolCatalog(_manySpecs(120));

      final uncovered = large.search('send email to a customer');
      expect(uncovered.results, isEmpty);
      expect(uncovered.matched, 0);
      expect(uncovered.mostSelectiveToken, 'customer');
      expect(uncovered.toJson()['hint'], isNotNull);

      // A query every tool covers is admitted by the gate and then bounded by
      // the result cap, so a broad query never floods the model.
      final broad = large.search('bulk');
      expect(broad.matched, 120);
      expect(broad.results, hasLength(DeferredToolCatalog.defaultResultCap));
      expect(broad.truncated, isTrue);
    });

    test('caps results, reports truncation, and honors a smaller limit', () {
      final capped = catalog.search('github');
      expect(capped.matched, 10);
      expect(capped.results, hasLength(DeferredToolCatalog.defaultResultCap));
      expect(capped.truncated, isTrue);

      final limited = catalog.search('github', limit: 3);
      expect(limited.results, hasLength(3));
      expect(limited.truncated, isTrue);

      final clamped = catalog.search('github', limit: 500);
      expect(clamped.results, hasLength(10));
      expect(clamped.truncated, isFalse);
    });

    test('returns a byte-identical payload for identical input', () {
      final first = jsonEncode(catalog.search('list issues').toJson());
      final second = jsonEncode(
        DeferredToolCatalog(representativeConnectorSpecs().reversed).search(
          'list issues',
        ).toJson(),
      );

      expect(first, equals(second));
    });

    test('describes one tool with its schema and no runtime metadata', () {
      final described = DeferredToolEntry(
        representativeConnectorSpecs().first,
      ).toDescribeJson();

      expect(described['name'], 'mcp__github__create_issue');
      expect(described['owner'], 'github');
      expect(described['deferred'], isTrue);
      expect(described['call_with'], 'tool_call');
      expect(described['input_schema'], isA<Map<String, dynamic>>());
      expect(described.containsKey('approval'), isFalse);
      expect(described.containsKey('execution'), isFalse);
      expect(described.containsKey('availability'), isFalse);
    });

    test('bounds a long summary', () {
      final entry = DeferredToolEntry(
        connectorToolSpec(
          server: 'bulk',
          name: 'verbose',
          description: 'x' * 500,
          inputSchema: const {'type': 'object'},
        ),
      );

      expect(
        entry.summary.length,
        lessThanOrEqualTo(DeferredToolCatalog.maxSummaryCharacters),
      );
      expect(entry.summary, endsWith('...'));
    });

    test('an empty catalog lists and searches nothing', () {
      final empty = DeferredToolCatalog(const []);

      expect(empty.isEmpty, isTrue);
      expect(empty.listing, isEmpty);
      expect(empty.search('anything').results, isEmpty);
    });
  });
}
