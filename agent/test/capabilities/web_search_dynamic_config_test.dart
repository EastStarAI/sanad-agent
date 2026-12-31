import 'package:sanad_agent/capabilities/runtime/web_search/web_search_provider.dart';
import 'package:sanad_agent/capabilities/runtime/web_search/web_search_service.dart';
import 'package:test/test.dart';

class _RecordingProvider implements WebSearchProvider {
  _RecordingProvider(this.name, this.calls, {this.configured = true});

  @override
  final String name;
  final List<String> calls;
  final bool configured;

  @override
  bool get isConfigured => configured;

  @override
  Future<WebSearchResult> search(
    String query, {
    List<String>? allowedDomains,
    int? limit,
  }) async {
    calls.add(name);
    throw StateError('Continue to fallback');
  }
}

void main() {
  test('resolves the preferred provider for every search call', () async {
    final calls = <String>[];
    var preferred = 'ddg';
    final service = WebSearchService(
      providers: [
        _RecordingProvider('serper', calls),
        _RecordingProvider('ddg', calls),
      ],
      preferredProviderResolver: () => preferred,
    );

    // Plan 746d: DuckDuckGo is free only; a free default never falls through
    // to a paid provider.
    await service.search('first');
    expect(calls, ['ddg']);

    calls.clear();
    preferred = 'serper';
    await service.search('second');
    expect(calls, ['serper', 'ddg']);
  });

  test('a keyless Serper leaves DuckDuckGo effective', () async {
    final calls = <String>[];
    final service = WebSearchService(
      providers: [
        _RecordingProvider('serper', calls, configured: false),
        _RecordingProvider('ddg', calls),
      ],
      preferredProviderResolver: () => 'serper',
    );

    await service.search('query');

    expect(calls, ['ddg']);
  });

  test('an unknown preference never reaches the paid provider', () async {
    final calls = <String>[];
    final service = WebSearchService(
      providers: [
        _RecordingProvider('serper', calls),
        _RecordingProvider('ddg', calls),
      ],
      preferredProviderResolver: () => 'brave',
    );

    await service.search('query');

    expect(calls, ['ddg']);
  });
}
