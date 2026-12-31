import 'dart:convert';

import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';

import '../web_search/web_fetch_service.dart';
import '../web_search/web_search_service.dart';

/// The sensitive approval spec used only for a paid search route.
///
/// The advertised `web_search` spec keeps its existing `web` class; this copy
/// exists so the shared permission path asks before a paid request is sent.
const LocalToolSpec _webSearchApprovalSpec = LocalToolSpec(
  name: 'web_search',
  displayName: 'Web Search',
  description: 'Search the web through a paid provider.',
  inputSchema: {'type': 'object', 'additionalProperties': true},
  source: {'type': 'builtin_local', 'id': 'sanad-agent.web'},
  category: 'web',
  workspaceRequired: false,
  approval: {
    'mode': 'ask',
    'sensitive': true,
    'scope': 'once',
    'permission_class': 'web',
  },
  execution: {'target': 'local_runtime', 'timeout_ms': 30000},
  serverName: 'web',
);

/// Web tool builders for `LocalRuntimeCatalog`: `web_search` and `web_fetch`.
///
/// Each builder receives the live service for the turn; the catalog still owns
/// per-turn assembly and never lets these functions become a second registry.
BaseTool buildWebSearchTool({
  required WebSearchService webSearchService,
  required PermissionManager permissionManager,
}) {
  return CallbackTool(
    toolSpec: const LocalToolSpec(
      name: 'web_search',
      displayName: 'Web Search',
      description:
          'Search the web from the local runtime with optional domain filtering and result limits.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string'},
          'allowed_domains': {
            'type': 'array',
            'items': {'type': 'string'},
            'description':
                'Optional list of domains to restrict search results to (e.g. ["wikipedia.org"]).',
          },
          'limit': {
            'type': 'integer',
            'minimum': 1,
            'maximum': 10,
            'description':
                'Optional limit on the number of search hits returned.',
          },
        },
        'required': ['query'],
        'additionalProperties': false,
      },
      source: {'type': 'builtin_local', 'id': 'sanad-agent.web'},
      category: 'web',
      workspaceRequired: false,
      approval: {'mode': 'default', 'sensitive': false},
      execution: {'target': 'local_runtime', 'timeout_ms': 30000},
      serverName: 'web',
    ),
    onExecute: (args, {context}) async {
      final query = args['query']?.toString() ?? '';
      final limit = args['limit'] is int ? args['limit'] as int : null;

      final domainsRaw = args['allowed_domains'];
      List<String>? allowedDomains;
      if (domainsRaw is List) {
        allowedDomains = domainsRaw.map((d) => d.toString()).toList();
      }

      final route = webSearchService.resolveRoute();
      if (route.isPaid) {
        // The nonsecret route identity binds the answer to this provider and
        // key source in both the grant key and the replay arguments.
        await permissionManager.ensureAuthorized(
          tool: _webSearchApprovalSpec,
          arguments: {...args, 'provider_identity': route.identity},
          context: context ?? ToolContext(sessionId: 'web-search-session'),
          approvalKeyOverride: 'web_search::${route.identity}',
          permissionDisplayArguments: {
            'query': query,
            'allowed_domains': ?allowedDomains,
            'limit': ?limit,
            'provider': route.providerName,
            'place': route.place,
          },
        );
        final current = webSearchService.resolveRoute();
        if (!current.sameRoute(route)) {
          throw const ToolPermissionDeniedException(
            'The search provider changed after approval; no search request '
            'was sent.',
          );
        }
        return webSearchService.search(
          query,
          allowedDomains: allowedDomains,
          limit: limit,
          route: current,
        );
      }

      return webSearchService.search(
        query,
        allowedDomains: allowedDomains,
        limit: limit,
        route: route,
      );
    },
  );
}

BaseTool buildWebFetchTool({required WebFetchService webFetchService}) {
  return CallbackTool(
    toolSpec: const LocalToolSpec(
      name: 'web_fetch',
      displayName: 'Web Fetch',
      description:
          'Fetch the content of specific URLs concurrently and summarize them.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'urls': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'List of URLs to fetch content from (max 5 URLs).',
          },
          'prompt': {'type': 'string'},
        },
        'required': ['urls'],
        'additionalProperties': false,
      },
      source: {'type': 'builtin_local', 'id': 'sanad-agent.web'},
      category: 'web',
      workspaceRequired: false,
      approval: {'mode': 'default', 'sensitive': false},
      execution: {'target': 'local_runtime', 'timeout_ms': 30000},
      serverName: 'web',
    ),
    onExecute: (args, {context}) async {
      final urlsRaw = args['urls'];
      List<String> urls = [];
      if (urlsRaw is List) {
        urls = urlsRaw.map((u) => u.toString()).toList();
      } else if (urlsRaw is String) {
        urls = [urlsRaw];
      }

      final results = await webFetchService.fetch(
        urls,
        prompt: args['prompt']?.toString() ?? '',
      );
      final jsonList = results.map((r) => r.toJson()).toList();
      return const JsonEncoder.withIndent(
        '  ',
      ).convert({'results': jsonList});
    },
  );
}
