import 'dart:async';
import 'dart:convert' hide json;

import '../../../client/local_gateway_cli_client.dart';
import 'session_subcommand_base.dart';

/// `sanad session list [--json] [--paged] [--limit N] [--cursor C]`.
///
/// The default JSON shape stays the bare items array and the default request
/// stays unpaged. `--paged` opts into the daemon's page envelope, explicit
/// `--limit`/`--cursor` forward to the existing `get_sessions` query, and
/// `--session <id>` resolves one arbitrary session id through a single status
/// lookup instead of scanning the list.
class SessionListCommand extends SessionSubcommandBase {
  /// The session fields a `get_sessions` item carries.
  ///
  /// A point lookup answers through `get_session_status`, whose payload is a
  /// superset of the list item (status adds execution, intervention, recovery,
  /// and summary fields). Copying only the list-item keys keeps `--session`
  /// output list-shaped. `provider_usage` and `context_usage_source` are
  /// deliberately absent: the lookup never requests usage, and the source
  /// marker belongs to the status surface.
  static const Set<String> _listItemKeys = <String>{
    'id',
    'session_id',
    'title',
    'created_at',
    'updated_at',
    'last_user_message_at',
    'model',
    'model_display',
    'provider_instance_id',
    'model_provider',
    'route_revision',
    'route_updated_at',
    'history_revision',
    'lineage_id',
    'fork_sequence',
    'parent_session_id',
    'forked_from_message_id',
    'forked_from_turn_id',
    'thinking_mode',
    'thinking_control',
    'thinking_correction',
    'context_tokens',
    'context_usage',
    'workspace_id',
    'workspace_name',
    'workspace_path',
    'workspace_trust_state',
    'permission_mode',
    'metadata',
    'execution_snapshot',
  };

  SessionListCommand({
    super.clientFactory,
    super.clientOverride,
    super.customAction,
  }) {
    argParser
      ..addOption(
        'limit',
        help: 'Page size for the session listing (1..100).',
      )
      ..addOption(
        'cursor',
        help: 'Opaque page cursor returned by a previous --paged listing.',
      )
      ..addFlag(
        'paged',
        negatable: false,
        help:
            'Emit the daemon page envelope {sessions, next_cursor, has_more} instead of a bare items array.',
      );
  }

  @override
  String get name => 'list';

  @override
  String get description => 'List existing conversation sessions';

  @override
  String get invocation => 'sanad session list [options]';

  bool get _paged => getFlag('paged');

  @override
  Future<int> execute() async {
    final targetSession = getOption('session')?.trim();
    final hasTargetSession =
        targetSession != null && targetSession.isNotEmpty;

    final rawLimit = getOption('limit');
    int? limit;
    if (rawLimit != null) {
      limit = int.tryParse(rawLimit);
      if (limit == null || limit < 1 || limit > 100) {
        return reportUsage(
          id: hasTargetSession ? targetSession : null,
          message: '--limit must be an integer between 1 and 100.',
        );
      }
    }

    final rawCursor = getOption('cursor')?.trim();
    final cursor = rawCursor != null && rawCursor.isNotEmpty
        ? rawCursor
        : null;

    if (hasTargetSession && (limit != null || cursor != null)) {
      return reportUsage(
        id: targetSession,
        message: '--session cannot be combined with --limit or --cursor.',
      );
    }

    try {
      return await withClient((client) async {
        if (hasTargetSession) {
          return _showOne(client, targetSession);
        }
        final page = await client.getSessionsPage(
          limit: limit,
          cursor: cursor,
        );
        if (json) {
          stdoutSink.writeln(
            jsonEncode(
              _paged
                  ? {
                      'sessions': page.sessions,
                      'next_cursor': page.nextCursor,
                      'has_more': page.hasMore,
                    }
                  : page.sessions,
            ),
          );
          return 0;
        }
        _writeHumanList(page.sessions);
        return 0;
      });
    } catch (e) {
      rethrowEndpointFailure(e);
      stderrSink.writeln('Error: Failed to list sessions: $e');
      if (json) {
        stdoutSink.writeln(jsonEncode({'exit_code': 1, 'error': e.toString()}));
      }
      return 1;
    }
  }

  /// Resolves one session id through the bounded status route.
  ///
  /// The lookup requests the persisted context source but no usage, so it never
  /// performs provider I/O, and it makes exactly one gateway call. A status
  /// answer without session identity is the daemon's genuine not-found answer
  /// and becomes an empty list; transport or protocol failures still throw.
  Future<int> _showOne(LocalGatewayCliClient client, String id) async {
    final rawResult = await client.getSessionStatus(
      sessionId: id,
      includePersistedContext: true,
    );
    final payload = unwrapSessionPayload(rawResult);
    final hasSessionIdentity =
        payload['title'] != null || payload['created_at'] != null;
    final items = hasSessionIdentity
        ? <Map<String, dynamic>>[_listItem(payload)]
        : const <Map<String, dynamic>>[];
    if (json) {
      stdoutSink.writeln(
        jsonEncode(
          _paged
              ? {
                  'sessions': items,
                  'next_cursor': null,
                  'has_more': false,
                }
              : items,
        ),
      );
      return 0;
    }
    _writeHumanList(items);
    return 0;
  }

  /// Copies only list-item keys from a point-lookup payload.
  ///
  /// A history-shaped answer (an old daemon that fell back from
  /// `get_session_status`) can carry a history-row-derived `context_usage`
  /// without the persisted-source marker; that value and the matching
  /// `metadata.context_usage` override are dropped so a row-derived reading is
  /// never reported as persisted. A status answer without the marker predates
  /// the explicit enrichment flag, and its `context_usage` is the persisted
  /// metadata map, so it is kept.
  static Map<String, dynamic> _listItem(Map<String, dynamic> payload) {
    final hasPersistedSource =
        payload['context_usage_source'] == 'persisted_metadata';
    final isHistoryShape = payload.containsKey('page_kind');
    final includeContextUsage =
        hasPersistedSource ||
        (!isHistoryShape && payload['context_usage'] is Map);
    final item = <String, dynamic>{};
    for (final entry in payload.entries) {
      if (!_listItemKeys.contains(entry.key)) continue;
      if (entry.key == 'context_usage' && !includeContextUsage) continue;
      if (entry.key == 'metadata' && entry.value is Map) {
        final metadata = Map<String, dynamic>.from(entry.value as Map);
        if (!includeContextUsage) metadata.remove('context_usage');
        item[entry.key] = metadata;
        continue;
      }
      item[entry.key] = entry.value;
    }
    return item;
  }

  void _writeHumanList(List<Map<String, dynamic>> sessions) {
    if (sessions.isEmpty) {
      stdoutSink.writeln('Active sessions:');
      stdoutSink.writeln('  (No cached sessions found)');
      return;
    }
    stdoutSink.writeln('Active sessions:');
    for (final s in sessions) {
      final sId = s['session_id'] ?? s['id'] ?? 'unknown';
      final title = s['title'] != null && s['title'].toString().isNotEmpty
          ? ' (${s['title']})'
          : '';
      final m = s['model'] != null ? ' - ${s['model']}' : '';
      final isPending =
          s['has_pending_permission_request'] == true ||
          (s['metadata'] is Map &&
              s['metadata']['has_pending_permission_request'] == true);
      final pending = isPending ? ' [Pending intervention]' : '';
      stdoutSink.writeln('  $sId$title$m$pending');
    }
  }
}
