import 'package:http/http.dart' as http;

import '../../permissions/permission_manager.dart';
import '../../../core/provider_runtime/provider_abilities.dart';
import '../../../core/provider_runtime/serper_search_key.dart';
import 'duckduckgo_provider.dart';
import 'serper_provider.dart';
import 'url_safety_validator.dart';
import 'web_search_provider.dart';

// Re-export SearchHit for backward compatibility with other catalog classes
export 'web_search_provider.dart' show SearchHit, WebSearchResult;

/// One call-local search route: the provider that serves the call and the
/// nonsecret identity of the key source it uses.
///
/// The identity never contains a key or a part of one. It is bound into the
/// approval key and the replay arguments so an answer covers only this route.
class WebSearchRoute {
  const WebSearchRoute({
    required this.provider,
    required this.identity,
    required this.providerName,
    required this.place,
    required this.apiKey,
  });

  /// `serper` (paid) or `ddg` (free).
  final String provider;

  /// Nonsecret identity of the route, for example `serper:connection:<id>`.
  final String identity;

  /// Provider name shown in the permission card.
  final String providerName;

  /// Place shown in the permission card.
  final String place;

  /// The key for this route; never logged, displayed or passed to approval.
  final String apiKey;

  bool get isPaid => provider == WebSearchService.serperProvider;

  bool sameRoute(WebSearchRoute other) => identity == other.identity;
}

class WebSearchService {
  static const int _defaultResultLimit = 6;
  static const int _maxResultLimit = 10;
  static const String serperProvider = 'serper';
  static const String duckDuckGoProvider = 'ddg';

  final http.Client _client;
  final String Function() _preferredProvider;
  final SerperKeyResolution Function() _serperKey;

  WebSearchService({
    http.Client? client,
    String? preferredProvider,
    String Function()? preferredProviderResolver,
    SerperKeyResolution Function()? serperKeyResolver,
  }) : _client = client ?? http.Client(),
       _preferredProvider =
           preferredProviderResolver ??
           (() => preferredProvider?.trim().toLowerCase() ?? ''),
       _serperKey =
           serperKeyResolver ??
           (() => (
             key: '',
             connection: null,
             origin: SerperKeyOrigin.settings,
           ));

  /// Resolves the one route a call uses before any request: the preferred
  /// Serper when it has a key, otherwise the free DuckDuckGo provider.
  WebSearchRoute resolveRoute() {
    final preferred = _preferredProvider().trim().toLowerCase();
    if (preferred == serperProvider) {
      final serper = _serperKey();
      final key = serper.key.trim();
      if (key.isNotEmpty) {
        final connection = serper.connection;
        final address = connection?.baseUrl;
        if (address != null && address != SerperProvider.baseUrl) {
          throw const ToolPermissionDeniedException(
            'The saved Serper address is not supported; no search request was sent.',
          );
        }
        return WebSearchRoute(
          provider: serperProvider,
          identity: connection != null
              ? '$serperProvider:connection:${connection.id}'
              : serper.origin == SerperKeyOrigin.environment
              ? '$serperProvider:environment'
              : '$serperProvider:settings',
          providerName: connection?.displayName ?? 'Serper',
          place: ProviderPlace.cloud.wireName,
          apiKey: key,
        );
      }
    }
    return WebSearchRoute(
      provider: duckDuckGoProvider,
      identity: '$duckDuckGoProvider:free',
      providerName: 'DuckDuckGo',
      place: ProviderPlace.cloud.wireName,
      apiKey: '',
    );
  }

  /// Performs a search on [route] (or the resolved route when omitted).
  ///
  /// A free route never sends a paid request. A paid route tries Serper first
  /// and may fall back to the free provider. Safe results are returned as a
  /// markdown formatted string.
  /// Optional [allowedDomains] limits results to specific hosts.
  /// Optional [limit] sets maximum search results to return.
  Future<String> search(
    String query, {
    List<String>? allowedDomains,
    int? limit,
    WebSearchRoute? route,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('query is required');
    }

    final effectiveLimit = (limit ?? _defaultResultLimit).clamp(
      1,
      _maxResultLimit,
    );

    // Resolve configuration for every tool call so persisted changes apply to
    // an already-running daemon without rebuilding the service.
    final resolved = route ?? resolveRoute();
    final providers = <WebSearchProvider>[
      if (resolved.provider == serperProvider)
        SerperProvider(client: _client, apiKey: resolved.apiKey),
      DuckDuckGoProvider(client: _client),
    ];

    for (final provider in providers) {
      if (!provider.isConfigured) {
        continue;
      }

      try {
        final result = await provider.search(
          trimmed,
          allowedDomains: allowedDomains,
          limit: effectiveLimit,
        );

        if (result.hits.isNotEmpty) {
          // SSRF Protection: Filter out any unsafe/private URLs
          final safeHits = <SearchHit>[];
          for (final hit in result.hits) {
            if (await UrlSafetyValidator.isSafeUrl(hit.url)) {
              safeHits.add(hit);
            }
          }

          if (safeHits.isNotEmpty) {
            return _formatOutput(
              trimmed,
              safeHits,
              directAnswer: result.directAnswer,
            );
          }
        }
      } catch (_) {
        // Log or handle provider failure internally, proceed to next fallback
        continue;
      }
    }

    return _noResults(trimmed);
  }

  String _formatOutput(
    String query,
    List<SearchHit> hits, {
    String? directAnswer,
  }) {
    final buffer = StringBuffer();
    buffer.writeln('Search results for: "$query"');

    if (directAnswer != null && directAnswer.isNotEmpty) {
      buffer.writeln('\nDirect answer: $directAnswer');
    }

    buffer.writeln();
    for (final hit in hits) {
      buffer.writeln('**${hit.title}**');
      if (hit.snippet.isNotEmpty) {
        buffer.writeln(hit.snippet);
      }
      buffer.writeln(hit.url);
      buffer.writeln();
    }

    return buffer.toString().trimRight();
  }

  String _noResults(String query) =>
      'No web search results found for "$query".';
}
