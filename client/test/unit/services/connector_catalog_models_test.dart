import 'package:flutter_test/flutter_test.dart';

import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/presentation/connector_tool_labels.dart';

/// Task 546e — connector directory projection and tool presentation hints.
void main() {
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

    test('reports catalog rows in daemon order and skipped documents', () {
      final catalog = snapshot();
      expect(catalog.catalogSize, 3);
      expect(catalog.skippedEntries, 1);
      expect(catalog.entries.map((entry) => entry.id), [
        'linear',
        'slack',
        'github',
      ]);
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

    test('carries the reviewed rank and a localhost redirect verbatim', () {
      final asana = ConnectorCatalogEntrySummary.fromJson({
        'id': 'asana',
        'name': 'Asana',
        'description': 'Tasks and projects.',
        'category': 'project_management',
        'rank': 47,
        'connection_state': 'not_connected',
        'authorization': {
          'kind': 'oauth_user_client',
          'requires_client_secret': true,
          'setup_note': 'Create an app and register the redirect.',
          'redirect': {
            'host': 'localhost',
            'port': 27890,
            'uri': 'http://localhost:27890/callback',
          },
        },
      });

      expect(asana.rank, 47);
      expect(asana.redirect!.host, 'localhost');
      expect(asana.redirect!.uri, 'http://localhost:27890/callback');
      expect(snapshot().entryById('linear')!.rank, isNull);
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
