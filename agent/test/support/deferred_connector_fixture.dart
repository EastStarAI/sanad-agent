import 'dart:convert';

import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';

/// A representative connector set for deferred-tool coverage.
///
/// Three MCP servers contribute twenty-four tools, which is a small but
/// realistic catalog: enough to exercise ranking, the selectivity gate, the
/// listing budget, and a per-turn payload that is worth bounding.
LocalToolSpec connectorToolSpec({
  required String server,
  required String name,
  required String description,
  required Map<String, dynamic> inputSchema,
}) => LocalToolSpec(
  name: 'mcp__${server}__$name',
  displayName: name,
  description: description,
  inputSchema: inputSchema,
  source: {
    'type': 'mcp_server',
    'id': server,
    'original_name': name,
  },
  category: 'mcp',
  workspaceRequired: false,
  approval: const {'mode': 'default', 'sensitive': true},
  execution: const {'target': 'local_runtime', 'timeout_ms': 60000},
  serverName: server,
);

const Map<String, dynamic> _stringProperty = {'type': 'string'};

Map<String, dynamic> _objectSchema(Map<String, Map<String, dynamic>> properties) => {
  'type': 'object',
  'properties': properties,
  'required': properties.keys.isEmpty ? const <String>[] : [properties.keys.first],
  'additionalProperties': false,
};

List<LocalToolSpec> representativeConnectorSpecs() => [
  connectorToolSpec(
    server: 'github',
    name: 'create_issue',
    description:
        'Create a GitHub issue in a repository with a title, body, and labels.',
    inputSchema: _objectSchema({
      'owner': _stringProperty,
      'repo': _stringProperty,
      'title': _stringProperty,
      'body': _stringProperty,
      'labels': {
        'type': 'array',
        'items': {'type': 'string'},
      },
    }),
  ),
  connectorToolSpec(
    server: 'github',
    name: 'list_issues',
    description: 'List the issues of a repository filtered by state and label.',
    inputSchema: _objectSchema({
      'owner': _stringProperty,
      'repo': _stringProperty,
      'state': {
        'type': 'string',
        'enum': ['open', 'closed', 'all'],
      },
      'label': _stringProperty,
    }),
  ),
  connectorToolSpec(
    server: 'github',
    name: 'get_issue',
    description: 'Read one GitHub issue with its comments and metadata.',
    inputSchema: _objectSchema({
      'owner': _stringProperty,
      'repo': _stringProperty,
      'issue_number': {'type': 'integer'},
    }),
  ),
  connectorToolSpec(
    server: 'github',
    name: 'create_pull_request',
    description:
        'Open a pull request from a head branch into a base branch of a repository.',
    inputSchema: _objectSchema({
      'owner': _stringProperty,
      'repo': _stringProperty,
      'title': _stringProperty,
      'head': _stringProperty,
      'base': _stringProperty,
      'draft': {'type': 'boolean'},
    }),
  ),
  connectorToolSpec(
    server: 'github',
    name: 'list_pull_requests',
    description: 'List pull requests of a repository with their review state.',
    inputSchema: _objectSchema({
      'owner': _stringProperty,
      'repo': _stringProperty,
      'state': {
        'type': 'string',
        'enum': ['open', 'closed', 'all'],
      },
    }),
  ),
  connectorToolSpec(
    server: 'github',
    name: 'merge_pull_request',
    description:
        'Merge a pull request using a merge, squash, or rebase strategy.',
    inputSchema: _objectSchema({
      'owner': _stringProperty,
      'repo': _stringProperty,
      'pull_number': {'type': 'integer'},
      'merge_method': {
        'type': 'string',
        'enum': ['merge', 'squash', 'rebase'],
      },
    }),
  ),
  connectorToolSpec(
    server: 'github',
    name: 'list_repositories',
    description: 'List the repositories visible to the authorized account.',
    inputSchema: _objectSchema({
      'visibility': {
        'type': 'string',
        'enum': ['all', 'public', 'private'],
      },
    }),
  ),
  connectorToolSpec(
    server: 'github',
    name: 'search_code',
    description: 'Search file contents across a repository for a code query.',
    inputSchema: _objectSchema({
      'query': _stringProperty,
      'owner': _stringProperty,
      'repo': _stringProperty,
    }),
  ),
  connectorToolSpec(
    server: 'github',
    name: 'get_file_contents',
    description: 'Read one file of a repository at a branch or commit.',
    inputSchema: _objectSchema({
      'owner': _stringProperty,
      'repo': _stringProperty,
      'path': _stringProperty,
      'ref': _stringProperty,
    }),
  ),
  connectorToolSpec(
    server: 'github',
    name: 'create_branch',
    description: 'Create a branch in a repository from an existing ref.',
    inputSchema: _objectSchema({
      'owner': _stringProperty,
      'repo': _stringProperty,
      'branch': _stringProperty,
      'from_ref': _stringProperty,
    }),
  ),
  connectorToolSpec(
    server: 'linear',
    name: 'create_issue',
    description: 'Create a Linear issue in a team with a title and priority.',
    inputSchema: _objectSchema({
      'team_id': _stringProperty,
      'title': _stringProperty,
      'description': _stringProperty,
      'priority': {'type': 'integer', 'minimum': 0, 'maximum': 4},
    }),
  ),
  connectorToolSpec(
    server: 'linear',
    name: 'list_issues',
    description: 'List Linear issues filtered by team, assignee, and state.',
    inputSchema: _objectSchema({
      'team_id': _stringProperty,
      'assignee': _stringProperty,
      'state': _stringProperty,
    }),
  ),
  connectorToolSpec(
    server: 'linear',
    name: 'update_issue',
    description: 'Update the title, state, or assignee of a Linear issue.',
    inputSchema: _objectSchema({
      'issue_id': _stringProperty,
      'title': _stringProperty,
      'state_id': _stringProperty,
      'assignee': _stringProperty,
    }),
  ),
  connectorToolSpec(
    server: 'linear',
    name: 'list_projects',
    description: 'List Linear projects with their progress and lead.',
    inputSchema: _objectSchema({'team_id': _stringProperty}),
  ),
  connectorToolSpec(
    server: 'linear',
    name: 'create_comment',
    description: 'Add a comment to a Linear issue.',
    inputSchema: _objectSchema({
      'issue_id': _stringProperty,
      'body': _stringProperty,
    }),
  ),
  connectorToolSpec(
    server: 'linear',
    name: 'list_teams',
    description: 'List the Linear teams the account can access.',
    inputSchema: _objectSchema({}),
  ),
  connectorToolSpec(
    server: 'linear',
    name: 'get_issue',
    description: 'Read one Linear issue with its comments and attachments.',
    inputSchema: _objectSchema({'issue_id': _stringProperty}),
  ),
  connectorToolSpec(
    server: 'linear',
    name: 'search_issues',
    description: 'Search Linear issues by free-text query.',
    inputSchema: _objectSchema({'query': _stringProperty}),
  ),
  connectorToolSpec(
    server: 'notion',
    name: 'search',
    description: 'Search Notion pages and databases by title.',
    inputSchema: _objectSchema({'query': _stringProperty}),
  ),
  connectorToolSpec(
    server: 'notion',
    name: 'create_page',
    description: 'Create a Notion page inside a parent page or database.',
    inputSchema: _objectSchema({
      'parent_id': _stringProperty,
      'title': _stringProperty,
      'content': _stringProperty,
    }),
  ),
  connectorToolSpec(
    server: 'notion',
    name: 'update_page',
    description: 'Update the properties of an existing Notion page.',
    inputSchema: _objectSchema({
      'page_id': _stringProperty,
      'properties': {
        'type': 'object',
        'additionalProperties': true,
      },
    }),
  ),
  connectorToolSpec(
    server: 'notion',
    name: 'retrieve_page',
    description: 'Retrieve one Notion page with its block children.',
    inputSchema: _objectSchema({'page_id': _stringProperty}),
  ),
  connectorToolSpec(
    server: 'notion',
    name: 'retrieve_database',
    description: 'Retrieve a Notion database and its property schema.',
    inputSchema: _objectSchema({'database_id': _stringProperty}),
  ),
  connectorToolSpec(
    server: 'notion',
    name: 'query_database',
    description: 'Query a Notion database with a filter and sort order.',
    inputSchema: _objectSchema({
      'database_id': _stringProperty,
      'filter': {
        'type': 'object',
        'additionalProperties': true,
      },
      'page_size': {'type': 'integer', 'minimum': 1, 'maximum': 100},
    }),
  ),
];

/// An MCP manager that contributes the representative connector set without
/// opening the Sanad Home settings document.
class FixtureMcpRuntimeManager extends McpRuntimeManager {
  FixtureMcpRuntimeManager({List<LocalToolSpec>? specs})
    : specs = specs ?? representativeConnectorSpecs();

  final List<LocalToolSpec> specs;

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      specs;
}

/// The exact JSON a provider receives for [tools]: one schema per tool.
String modelToolPayloadJson(Iterable<BaseTool> tools) =>
    jsonEncode([for (final tool in tools) tool.schema.toJson()]);
