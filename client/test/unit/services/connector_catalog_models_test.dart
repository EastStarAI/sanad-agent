import 'package:flutter_test/flutter_test.dart';

import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/presentation/connector_tool_labels.dart';

/// Task 546e — connector directory projection and tool presentation hints.
void main() {
  group('outcome grouping', () {
    test('maps the daemon category vocabulary onto the six outcomes', () {
      expect(
        ConnectorOutcomeGroup.fromCategory('mail_calendar'),
        ConnectorOutcomeGroup.mailCalendar,
      );
      expect(
        ConnectorOutcomeGroup.fromCategory('documentation'),
        ConnectorOutcomeGroup.filesAndDocs,
      );
      expect(
        ConnectorOutcomeGroup.fromCategory('chat'),
        ConnectorOutcomeGroup.chat,
      );
      expect(
        ConnectorOutcomeGroup.fromCategory('project_management'),
        ConnectorOutcomeGroup.workTracking,
      );
      expect(
        ConnectorOutcomeGroup.fromCategory('developer_tools'),
        ConnectorOutcomeGroup.code,
      );
      expect(
        ConnectorOutcomeGroup.fromCategory('observability'),
        ConnectorOutcomeGroup.code,
      );
      expect(
        ConnectorOutcomeGroup.fromCategory('data'),
        ConnectorOutcomeGroup.data,
      );
    });

    test('a category this build does not know stays reachable under data', () {
      expect(
        ConnectorOutcomeGroup.fromCategory('future_category'),
        ConnectorOutcomeGroup.data,
      );
      expect(
        ConnectorOutcomeGroup.fromCategory(null),
        ConnectorOutcomeGroup.data,
      );
    });
  });

  group('catalog rows', () {
    ConnectorCatalogSnapshot snapshot() => ConnectorCatalogSnapshot.fromJson({
      'catalog_size': 3,
      'skipped_entries': 1,
      'entries': [
        {
          'id': 'linear',
          'name': 'Linear',
          'description': 'Search and update issues.',
          'category': 'project_management',
          'connection_state': 'connected',
          'authorization': {'kind': 'oauth_dynamic_registration'},
          'tool_selection': {'include': ['read_*'], 'exclude': ['read_secret']},
          'installed_scope': 'global',
        },
        {
          'id': 'slack',
          'name': 'Slack',
          'description': 'Read channels.',
          'category': 'chat',
          'connection_state': 'not_connected',
          'authorization': {'kind': 'oauth_user_client', 'setup_note': 'Create an app.'},
        },
        {
          'id': 'github',
          'name': 'GitHub',
          'description': 'Read repositories and pull requests.',
          'category': 'developer_tools',
          'connection_state': 'disabled',
          'authorization': {'kind': 'none'},
        },
      ],
    });

    test('groups rows by outcome and reports skipped documents', () {
      final catalog = snapshot();
      final grouped = catalog.grouped();
      expect(catalog.catalogSize, 3);
      expect(catalog.skippedEntries, 1);
      expect(grouped[ConnectorOutcomeGroup.workTracking]?.single.id, 'linear');
      expect(grouped[ConnectorOutcomeGroup.chat]?.single.id, 'slack');
      expect(grouped[ConnectorOutcomeGroup.code]?.single.id, 'github');
      expect(grouped.containsKey(ConnectorOutcomeGroup.mailCalendar), isFalse);
    });

    test('search matches name, id, and description', () {
      final catalog = snapshot();
      final linear = catalog.entryById('linear')!;
      expect(linear.matchesQuery('lin'), isTrue);
      expect(linear.matchesQuery('update'), isTrue);
      expect(linear.matchesQuery('slack'), isFalse);
      expect(linear.matchesQuery('  '), isTrue);
    });

    test('a user-supplied client and its setup note reach the client', () {
      final slack = snapshot().entryById('slack')!;
      expect(slack.needsClientId, isTrue);
      expect(slack.setupNote, 'Create an app.');
      expect(slack.connectionState.isInstalled, isFalse);
      expect(
        slack.needsClientSecret,
        isFalse,
        reason: 'this entry declares no secret requirement',
      );
    });

    test('a declared secret requirement reaches the client as a requirement', () {
      final drive = ConnectorCatalogEntrySummary.fromJson({
        'id': 'googledrive',
        'name': 'Google Drive',
        'description': 'Create and read files.',
        'category': 'documentation',
        'connection_state': 'not_connected',
        'authorization': {
          'kind': 'oauth_user_client',
          'setup_note': 'Create an app and paste both values.',
          'requires_client_secret': true,
        },
      });

      expect(drive.needsClientId, isTrue);
      expect(drive.needsClientSecret, isTrue);
      // The projection is a requirement only: nothing on this object can hold
      // a value a user typed.
      expect(drive.requiresClientSecret, isTrue);

      // A secret the Agent already holds is never asked for again, and a
      // revocation — which deletes it and keeps the client ID — asks once more.
      final stored = ConnectorCatalogEntrySummary.fromJson({
        'id': 'googledrive',
        'name': 'Google Drive',
        'category': 'documentation',
        'connection_state': 'authorization_required',
        'authorization': {
          'kind': 'oauth_user_client',
          'requires_client_secret': true,
        },
        'client_secret_configured': true,
      });
      expect(stored.requiresClientSecret, isTrue);
      expect(stored.connectionState.isInstalled, isTrue);
      expect(
        stored.needsClientSecret,
        isFalse,
        reason: 'the Agent holds the secret, so only the client ID is stored',
      );

      final dynamicEntry = ConnectorCatalogEntrySummary.fromJson({
        'id': 'linear',
        'category': 'project_management',
        'authorization': {
          'kind': 'oauth_dynamic_registration',
          'requires_client_secret': true,
        },
      });
      expect(
        dynamicEntry.needsClientSecret,
        isFalse,
        reason: 'a dynamically registered client owns its own credentials',
      );
    });

    test('tool selection applies exclude over include, glob-aware', () {
      final selection = snapshot().entryById('linear')!.toolSelection;
      expect(selection.includes('read_issues'), isTrue);
      expect(selection.includes('read_secret'), isFalse);
      expect(selection.includes('create_issue'), isFalse);
      expect(selection.isAll, isFalse);
      // A row without a selection exposes everything.
      final github = snapshot().entryById('github')!.toolSelection;
      expect(github.isAll, isTrue);
      expect(github.includes('anything'), isTrue);
    });

    test('an unknown connection state falls back to not connected', () {
      expect(
        ConnectorConnectionState.fromWire('future_state'),
        ConnectorConnectionState.notConnected,
      );
    });
  });

  group('connect outcome', () {
    test('carries the resolved tool selection beside the configuration', () {
      final result = ConnectorConnectResult.fromJson({
        'entry_id': 'linear',
        'connection_state': 'authorization_required',
        'authorization': 'oauth_dynamic_registration',
        'tool_selection': {'include': ['read_*']},
        'config': {'name': 'linear', 'url': 'https://mcp.linear.app/mcp'},
        'oauth': {'flow_id': 'flow-1', 'status': 'authorization_required'},
      });

      expect(result.entryId, 'linear');
      expect(result.toolSelection.toJson(), {
        'include': ['read_*'],
      });
      expect(result.oauth?['flow_id'], 'flow-1');
    });

    test('reads a selection a daemon only reports inside the configuration', () {
      final result = ConnectorConnectResult.fromJson({
        'entry_id': 'slack',
        'connection_state': 'connected',
        'authorization': 'none',
        'config': {
          'name': 'slack',
          'toolSelection': {'exclude': ['*']},
        },
      });

      expect(result.toolSelection.toJson(), {
        'exclude': ['*'],
      });
      expect(result.toolSelection.isNone, isTrue);
    });

    test('a connector without a selection reports every tool', () {
      final result = ConnectorConnectResult.fromJson({
        'entry_id': 'deepwiki',
        'connection_state': 'connected',
        'authorization': 'none',
        'config': {'name': 'deepwiki'},
      });

      expect(result.toolSelection.isAll, isTrue);
      expect(result.toolSelection.includes('anything'), isTrue);
    });
  });

  group('tool presentation hints', () {
    test('labels a tool name in plain language', () {
      expect(connectorToolLabel('read_wiki_structure'), 'Read wiki structure');
      expect(connectorToolLabel('create_issue'), 'Create issue');
      expect(connectorToolLabel('getPRDiff'), 'Get PR diff');
      expect(connectorToolLabel('search'), 'Search');
      expect(connectorToolLabel('oauth_token'), 'OAuth token');
    });

    test('classifies leading read and write verbs', () {
      expect(connectorToolAccess('read_wiki_structure'), ConnectorToolAccess.read);
      expect(connectorToolAccess('list_issues'), ConnectorToolAccess.read);
      expect(connectorToolAccess('search_nodes'), ConnectorToolAccess.read);
      expect(connectorToolAccess('create_issue'), ConnectorToolAccess.write);
      expect(connectorToolAccess('delete_page'), ConnectorToolAccess.write);
      expect(connectorToolAccess('send_message'), ConnectorToolAccess.write);
    });

    test('an unclassified tool is treated as a write', () {
      expect(connectorToolAccess('frobnicate'), ConnectorToolAccess.write);
      expect(connectorToolAccess('frobnicate_widgets'), ConnectorToolAccess.write);
      expect(connectorToolAccess(''), ConnectorToolAccess.write);
    });
  });
}
