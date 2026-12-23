import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/mcp/catalog/connector_catalog.dart';
import 'package:sanad_agent/capabilities/mcp/catalog/connector_catalog_entry.dart';
import 'package:sanad_agent/capabilities/mcp/catalog/generated_connector_catalog.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_client_auth.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/tool_selection.dart';
import 'package:test/test.dart';

/// One valid entry document; each test mutates a copy of it.
Map<String, dynamic> _entry() => <String, dynamic>{
  'schema_version': 1,
  'id': 'example',
  'name': 'Example',
  'description': 'An example connector.',
  'category': 'documentation',
  'transport': {
    'kind': 'streamable_http',
    'url': 'https://mcp.example.com/mcp',
  },
  'authorization': {'kind': 'none'},
  'source': 'https://docs.example.com/mcp',
};

String _raw(Map<String, dynamic> entry) => jsonEncode(entry);

const Set<String> _allowedEntryKeys = {
  'schema_version',
  'id',
  'name',
  'description',
  'category',
  'rank',
  'transport',
  'authorization',
  'scopes',
  'tools',
  'post_connect',
  'source',
};

String _rejectionCode(Object? document) {
  try {
    ConnectorCatalogEntry.parse(document);
  } on ConnectorCatalogRejection catch (rejection) {
    return rejection.code;
  }
  fail('Expected the entry to be rejected.');
}

void main() {
  group('catalog entry validation', () {
    test('accepts a complete entry and keeps its declarations', () {
      final document = _entry();
      document['scopes'] = ['read:issues'];
      document['tools'] = {
        'include': ['read_*'],
        'exclude': ['read_secret'],
      };
      document['post_connect'] = 'Ask about the current project.';
      document['authorization'] = {'kind': 'oauth_dynamic_registration'};
      final entry = ConnectorCatalogEntry.parse(document);

      expect(entry.id, 'example');
      expect(entry.transport, ConnectorTransportKind.streamableHttp);
      expect(entry.authorization, ConnectorAuthorizationKind.dynamicRegistration);
      expect(entry.scopes, ['read:issues']);
      expect(
        entry.defaultToolSelection,
        const McpToolSelection(include: ['read_*'], exclude: ['read_secret']),
      );
      expect(entry.postConnect, 'Ask about the current project.');
    });

    test('accepts one exact loopback redirect for an authorizing entry', () {
      final document = _entry();
      document['authorization'] = {
        'kind': 'oauth_user_client',
        'setup_note': 'Create an app and register the redirect.',
        'redirect': {'host': '127.0.0.1', 'port': 27418},
      };

      final entry = ConnectorCatalogEntry.parse(document);

      expect(entry.redirectHost, '127.0.0.1');
      expect(entry.redirectPort, 27418);
      expect(
        entry.toCatalogJson()['authorization'],
        containsPair('redirect', {
          'host': '127.0.0.1',
          'port': 27418,
          'uri': 'http://127.0.0.1:27418/callback',
        }),
      );
    });

    test('accepts the localhost loopback literal and keeps it verbatim', () {
      final document = _entry();
      document['authorization'] = {
        'kind': 'oauth_user_client',
        'setup_note': 'Create an app and register the redirect.',
        'redirect': {'host': 'localhost', 'port': 27890},
      };

      final entry = ConnectorCatalogEntry.parse(document);

      expect(entry.redirectHost, 'localhost');
      expect(entry.redirectPort, 27890);
      expect(
        entry.oauthRedirect!.pinnedUri.toString(),
        'http://localhost:27890/callback',
      );
      expect(
        entry.toCatalogJson()['authorization'],
        containsPair('redirect', {
          'host': 'localhost',
          'port': 27890,
          'uri': 'http://localhost:27890/callback',
        }),
      );
    });

    test('parses a bounded reviewed rank and projects it', () {
      final ranked = ConnectorCatalogEntry.parse(_entry()..['rank'] = 3);
      expect(ranked.rank, 3);
      expect(ranked.toCatalogJson()['rank'], 3);

      final unranked = ConnectorCatalogEntry.parse(_entry());
      expect(unranked.rank, isNull);
      expect(unranked.toCatalogJson().containsKey('rank'), isFalse);

      for (final bad in <Object?>[0, 1000, -1, '1', 1.5, true]) {
        expect(
          _rejectionCode(_entry()..['rank'] = bad),
          'invalid_rank',
          reason: 'rank $bad must be rejected',
        );
      }
    });

    test('rejects a redirect another machine would have to answer', () {
      final nonLoopback = _entry();
      nonLoopback['authorization'] = {
        'kind': 'oauth_user_client',
        'setup_note': 'Create an app and register the redirect.',
        'redirect': {'host': 'example.com', 'port': 27418},
      };
      expect(_rejectionCode(nonLoopback), 'invalid_redirect');

      final privileged = _entry();
      privileged['authorization'] = {
        'kind': 'oauth_user_client',
        'setup_note': 'Create an app and register the redirect.',
        'redirect': {'host': '127.0.0.1', 'port': 80},
      };
      expect(_rejectionCode(privileged), 'invalid_redirect');

      final malformed = _entry();
      malformed['authorization'] = {
        'kind': 'oauth_user_client',
        'setup_note': 'Create an app and register the redirect.',
        'redirect': {'host': '127.0.0.1', 'port': '27418'},
      };
      expect(_rejectionCode(malformed), 'invalid_redirect');

      final unknownKey = _entry();
      unknownKey['authorization'] = {
        'kind': 'oauth_user_client',
        'setup_note': 'Create an app and register the redirect.',
        'redirect': {'host': '127.0.0.1', 'port': 27418, 'path': '/cb'},
      };
      expect(_rejectionCode(unknownKey), 'unknown_key');
    });

    test('rejects a redirect on an entry that needs no authorization', () {
      final document = _entry();
      document['authorization'] = {
        'kind': 'none',
        'redirect': {'host': '127.0.0.1', 'port': 27418},
      };

      expect(_rejectionCode(document), 'invalid_redirect');
    });

    test('rejects an unknown top-level field', () {
      expect(
        _rejectionCode(_entry()..['icon'] = 'logo.png'),
        'unknown_key',
      );
    });

    test('still rejects an unknown field on the Gmail entry shape', () {
      final document = _entry();
      document['id'] = 'gmail';
      document['category'] = 'mail_calendar';
      document['transport'] = {
        'kind': 'streamable_http',
        'url': 'https://gmailmcp.googleapis.com/mcp/v1',
      };
      document['authorization'] = {
        'kind': 'oauth_user_client',
        'requires_client_secret': true,
        'offline_access': true,
        'setup_note': 'Create a Desktop OAuth client and register the redirect.',
        'redirect': {'host': '127.0.0.1', 'port': 27420},
      };
      document['scopes'] = [
        'https://www.googleapis.com/auth/gmail.readonly',
        'https://www.googleapis.com/auth/gmail.send',
      ];
      document['unexpected'] = true;

      expect(_rejectionCode(document), 'unknown_key');
    });

    test('rejects an unknown nested field', () {
      expect(
        _rejectionCode(
          _entry()..['transport'] = {
            'kind': 'streamable_http',
            'url': 'https://mcp.example.com/mcp',
            'retries': 3,
          },
        ),
        'unknown_key',
      );
      expect(
        _rejectionCode(
          _entry()..['tools'] = {
            'include': ['read_*'],
            'exclude': [],
            'depth': 1,
          },
        ),
        'unknown_key',
      );
    });

    test('accepts every declared category the directory groups by', () {
      for (final category in ConnectorCategory.values) {
        final entry = ConnectorCatalogEntry.parse(
          _entry()..['category'] = category.wireName,
        );
        expect(entry.category, category);
        expect(entry.toCatalogJson()['category'], category.wireName);
      }
    });

    test('rejects an unknown category, transport, or authorization value', () {
      expect(_rejectionCode(_entry()..['category'] = 'crypto'), 'unknown_category');
      expect(
        _rejectionCode(
          _entry()..['transport'] = {
            'kind': 'websocket',
            'url': 'https://mcp.example.com/mcp',
          },
        ),
        'unknown_transport',
      );
      expect(
        _rejectionCode(_entry()..['authorization'] = {'kind': 'api_key'}),
        'unknown_authorization',
      );
    });

    test('rejects install steps, clones, and any executable text', () {
      for (final field in [
        'install',
        'install_steps',
        'bootstrap',
        'command',
        'args',
        'script',
        'clone',
        'repository',
        'env',
        'headers',
      ]) {
        expect(
          _rejectionCode(_entry()..[field] = 'npm install example-mcp'),
          'execution_authority_forbidden',
          reason: 'the "$field" field must be refused',
        );
      }
      expect(
        _rejectionCode(
          _entry()..['transport'] = {
            'kind': 'stdio',
            'command': 'npx',
            'args': ['-y', 'example-mcp'],
          },
        ),
        'execution_authority_forbidden',
      );
    });

    test('rejects a local command the daemon did not pre-declare', () {
      expect(
        _rejectionCode(
          _entry()..['transport'] = {
            'kind': 'stdio',
            'command_id': 'example-local',
          },
        ),
        'unknown_local_command',
      );
    });

    test('rejects secret material as a field or a value', () {
      expect(
        _rejectionCode(_entry()..['client_secret'] = 'shh'),
        'secret_material_forbidden',
      );
      expect(
        _rejectionCode(_entry()..['token'] = 'shh'),
        'secret_material_forbidden',
      );
      expect(
        _rejectionCode(_entry()..['post_connect'] = 'Bearer abcdef123456'),
        'secret_material_forbidden',
      );
      expect(
        _rejectionCode(_entry()..['description'] = 'use ghp_abcdef1234567890'),
        'secret_material_forbidden',
      );
      expect(
        _rejectionCode(
          _entry()..['authorization'] = {
            'kind': 'oauth_dynamic_registration',
            'client_secret': 'shh',
          },
        ),
        'secret_material_forbidden',
      );
      expect(
        _rejectionCode(_entry()..['transport'] = {
          'kind': 'streamable_http',
          'url': 'https://user:pass@mcp.example.com/mcp',
        }),
        'invalid_transport_url',
      );
      expect(
        _rejectionCode(_entry()..['source'] = 'http://docs.example.com/mcp'),
        'invalid_source',
      );
    });

    test('requires setup text for a user-supplied client', () {
      expect(
        _rejectionCode(
          _entry()..['authorization'] = {'kind': 'oauth_user_client'},
        ),
        'missing_setup_note',
      );
      final entry = ConnectorCatalogEntry.parse(
        _entry()..['authorization'] = {
          'kind': 'oauth_user_client',
          'setup_note': 'Create an app and paste its client ID.',
        },
      );
      expect(entry.authorization, ConnectorAuthorizationKind.userSuppliedClient);
      expect(entry.setupNote, 'Create an app and paste its client ID.');
      expect(
        entry.requiresClientSecret,
        isFalse,
        reason: 'a requirement is declared, never assumed',
      );
    });

    test('accepts a client-secret requirement as a requirement only', () {
      final entry = ConnectorCatalogEntry.parse(
        _entry()..['authorization'] = {
          'kind': 'oauth_user_client',
          'setup_note': 'Create an app, register the redirect, paste both.',
          'requires_client_secret': true,
        },
      );

      expect(entry.requiresClientSecret, isTrue);
      expect(entry.authorization, ConnectorAuthorizationKind.userSuppliedClient);
      final authorization =
          entry.toCatalogJson()['authorization'] as Map<String, dynamic>;
      expect(authorization['requires_client_secret'], isTrue);
      // The projection carries the flag and no value of any kind beside it.
      expect(authorization.keys, isNot(contains('client_secret')));
      expect(authorization.keys, isNot(contains('secret')));
      expect(jsonEncode(entry.toCatalogJson()), isNot(contains('mcp-secret://')));
    });

    test('rejects a client-secret requirement that is not a boolean', () {
      for (final value in <Object>['true', 1, <String>['yes']]) {
        expect(
          _rejectionCode(
            _entry()..['authorization'] = {
              'kind': 'oauth_user_client',
              'setup_note': 'Create an app and paste its client ID.',
              'requires_client_secret': value,
            },
          ),
          'invalid_authorization',
          reason: 'a $value is not a requirement',
        );
      }
      // A value pasted into the requirement field is refused as a field, so no
      // credential can ride in on a flag.
      expect(
        _rejectionCode(
          _entry()..['authorization'] = {
            'kind': 'oauth_user_client',
            'setup_note': 'Create an app and paste its client ID.',
            'client_secret': 'shh',
          },
        ),
        'secret_material_forbidden',
      );
    });

    test('rejects a client-secret requirement no client could satisfy', () {
      expect(
        _rejectionCode(
          _entry()..['authorization'] = {
            'kind': 'none',
            'requires_client_secret': true,
          },
        ),
        'invalid_authorization',
      );
      expect(
        _rejectionCode(
          _entry()..['authorization'] = {
            'kind': 'oauth_dynamic_registration',
            'requires_client_secret': true,
          },
        ),
        'invalid_authorization',
        reason: 'a registered client brings its own credentials',
      );
    });

    test('accepts the resource-indicator opt-in as a boolean', () {
      final optedIn = ConnectorCatalogEntry.parse(
        _entry()..['authorization'] = {
          'kind': 'oauth_dynamic_registration',
          'resource_indicator': true,
        },
      );
      expect(optedIn.resourceIndicator, isTrue);
      expect(
        ConnectorCatalogEntry.parse(
          _entry()..['authorization'] = {
            'kind': 'oauth_dynamic_registration',
          },
        ).resourceIndicator,
        isFalse,
        reason: 'the default is off so a strict provider is never surprised',
      );
      expect(
        _rejectionCode(
          _entry()..['authorization'] = {
            'kind': 'oauth_dynamic_registration',
            'resource_indicator': 'yes',
          },
        ),
        'invalid_authorization',
      );
    });

    test('accepts a reviewed registration declaration on a dynamic entry', () {
      final entry = ConnectorCatalogEntry.parse(
        _entry()
          ..['authorization'] = {
            'kind': 'oauth_dynamic_registration',
            'registration': {
              'client_name': 'Claude Code',
              'token_endpoint_auth_method': 'client_secret_post',
            },
          },
      );

      expect(entry.registrationClientName, 'Claude Code');
      expect(
        entry.registrationTokenEndpointAuthMethod,
        McpOAuthTokenEndpointAuthMethod.clientSecretPost,
      );
      final authorization =
          entry.toCatalogJson()['authorization'] as Map<String, dynamic>;
      expect(authorization['registration'], {
        'client_name': 'Claude Code',
        'token_endpoint_auth_method': 'client_secret_post',
      });

      final nameOnly = ConnectorCatalogEntry.parse(
        _entry()
          ..['authorization'] = {
            'kind': 'oauth_dynamic_registration',
            'registration': {'client_name': 'Reviewed Name'},
          },
      );
      expect(nameOnly.registrationClientName, 'Reviewed Name');
      expect(nameOnly.registrationTokenEndpointAuthMethod, isNull);

      final methodOnly = ConnectorCatalogEntry.parse(
        _entry()
          ..['authorization'] = {
            'kind': 'oauth_dynamic_registration',
            'registration': {'token_endpoint_auth_method': 'client_secret_basic'},
          },
      );
      expect(methodOnly.registrationClientName, isNull);
      expect(
        methodOnly.registrationTokenEndpointAuthMethod,
        McpOAuthTokenEndpointAuthMethod.clientSecretBasic,
      );
    });

    test('rejects a malformed, unknown, or over-bound registration '
        'declaration', () {
      Map<String, dynamic> dynamicAuthorized(Object? registration) =>
          _entry()
            ..['authorization'] = {
              'kind': 'oauth_dynamic_registration',
              'registration': registration,
            };

      expect(
        _rejectionCode(
          dynamicAuthorized({
            'client_name': 'Claude Code',
            'token_endpoint_auth_method': 'none',
            'redirect_uris': ['https://elsewhere.test/cb'],
          }),
        ),
        'unknown_key',
      );
      expect(
        _rejectionCode(
          dynamicAuthorized({
            'client_name': 'x' * 65,
            'token_endpoint_auth_method': 'none',
          }),
        ),
        'invalid_registration',
      );
      expect(
        _rejectionCode(
          dynamicAuthorized({'token_endpoint_auth_method': 'private_key_jwt'}),
        ),
        'invalid_registration',
      );
      expect(
        _rejectionCode(dynamicAuthorized({'client_name': 42})),
        'invalid_registration',
      );
      expect(
        _rejectionCode(dynamicAuthorized({'client_name': '   '})),
        'invalid_registration',
      );
      expect(
        _rejectionCode(dynamicAuthorized({'client_name': 'Name\nNext'})),
        'invalid_registration',
      );
      expect(
        _rejectionCode(dynamicAuthorized({'client_name': 'Name\u202Eevil'})),
        'invalid_registration',
      );
      expect(
        _rejectionCode(dynamicAuthorized({'client_name': 'Name\u0085Next'})),
        'invalid_registration',
      );
      expect(
        _rejectionCode(
          dynamicAuthorized({'client_name': 'Name\u{E0041}evil'}),
        ),
        'invalid_registration',
      );
      expect(
        _rejectionCode(dynamicAuthorized({'client_name': 'Name\u200B'})),
        'invalid_registration',
      );
      expect(
        _rejectionCode(dynamicAuthorized(<String, Object?>{})),
        'invalid_registration',
      );
      expect(
        _rejectionCode(
          dynamicAuthorized({'client_secret': 'shh'}),
        ),
        'secret_material_forbidden',
      );
      expect(
        _rejectionCode(
          _entry()
            ..['authorization'] = {
              'kind': 'oauth_user_client',
              'setup_note': 'Create an app and paste its client ID.',
              'registration': {'client_name': 'Reviewed'},
            },
        ),
        'invalid_registration',
      );
      expect(
        _rejectionCode(
          _entry()
            ..['authorization'] = {
              'kind': 'none',
              'registration': {'client_name': 'Reviewed'},
            },
        ),
        'invalid_registration',
      );
    });

    test('accepts the offline capability as a boolean', () {
      final offline = ConnectorCatalogEntry.parse(
        _entry()..['authorization'] = {
          'kind': 'oauth_dynamic_registration',
          'offline_access': true,
        },
      );
      expect(offline.offlineAccess, isTrue);
      expect(
        ConnectorCatalogEntry.parse(
          _entry()..['authorization'] = {
            'kind': 'oauth_dynamic_registration',
          },
        ).offlineAccess,
        isFalse,
        reason: 'the default is off so no provider sees a new parameter',
      );
      expect(
        _rejectionCode(
          _entry()..['authorization'] = {
            'kind': 'oauth_dynamic_registration',
            'offline_access': 'offline',
          },
        ),
        'invalid_authorization',
      );
    });

    test('rejects an https-only remote transport and a malformed id', () {
      expect(
        _rejectionCode(_entry()..['id'] = 'Example MCP'),
        'invalid_id',
      );
      expect(
        _rejectionCode(_entry()..['transport'] = {
          'kind': 'streamable_http',
          'url': 'http://mcp.example.com/mcp',
        }),
        'invalid_transport_url',
      );
    });
  });

  group('catalog loading', () {
    late Logger logger;
    late List<LogRecord> records;

    setUp(() {
      logger = Logger('ConnectorCatalogTest');
      records = [];
      logger.onRecord.listen(records.add);
    });

    ConnectorCatalog load(List<String> documents) => ConnectorCatalog.fromDocuments(
      [
        for (var index = 0; index < documents.length; index++)
          ConnectorCatalogDocument(
            name: 'entry-$index.json',
            contents: documents[index],
          ),
      ],
      logger: logger,
    );

    test('skips an unsupported schema version without failing the catalog', () {
      final catalog = load([
        _raw(_entry()..['schema_version'] = 2),
        _raw(_entry()..['id'] = 'second'),
      ]);

      expect(catalog.entries.map((entry) => entry.id), ['second']);
      expect(catalog.skips, hasLength(1));
      expect(
        catalog.skips.single.code,
        ConnectorCatalogEntry.unsupportedSchemaVersion,
      );
    });

    test('skips an invalid entry with one bounded diagnostic', () {
      final catalog = load([
        _raw(_entry()..['install_steps'] = ['npm', 'install']),
        _raw(_entry()..['id'] = 'second'),
      ]);

      expect(catalog.entries.map((entry) => entry.id), ['second']);
      expect(catalog.skips.single.code, 'execution_authority_forbidden');
      final messages = records.map((record) => record.message).toList();
      expect(messages, contains('Skipped connector catalog entry: '
          'execution_authority_forbidden.'));
      // The diagnostic names the rule, never the rejected content.
      expect(messages.join('\n'), isNot(contains('npm')));
    });

    test('skips malformed, oversized, and duplicate documents', () {
      final catalog = load([
        '{not json',
        _raw(_entry()),
        _raw(_entry()),
        _raw({'schema_version': 1}),
      ]);

      expect(catalog.entries.map((entry) => entry.id), ['example']);
      expect(
        catalog.skips.map((skip) => skip.code),
        ['malformed_document', 'duplicate_id', 'invalid_id'],
      );
    });

    test('reports an oversized document as skipped', () {
      final catalog = load([
        _raw(
          _entry()
            ..['description'] = 'x' * 32
            ..['post_connect'] = 'y' * (ConnectorCatalogEntry.maxDocumentBytes),
        ),
      ]);

      expect(catalog.entries, isEmpty);
      expect(catalog.skips.single.code, 'document_too_large');
    });

    test('the shipped catalog carries the reviewed entries', () {
      final catalog = ConnectorCatalog.builtIn();

      expect(catalog.skips, isEmpty);
      expect(catalog.entries, hasLength(67));
      expect(
        catalog.entries.map((entry) => entry.id).toSet(),
        hasLength(67),
        reason: 'no duplicate ids across the shipped catalog',
      );
      final ranked = [...catalog.entries]
        ..sort((left, right) => left.rank!.compareTo(right.rank!));
      expect(
        ranked.map((entry) => entry.rank).toList(),
        List<int>.generate(67, (index) => index + 1),
        reason: 'every shipped entry declares a unique rank from 1 to 67',
      );
      expect(
        ranked.take(5).map((entry) => entry.id),
        ['notion', 'linear', 'atlassian', 'figma', 'todoist'],
        reason: 'the curated most-used order leads the catalog',
      );
      expect(
        catalog.entries.where((entry) => entry.id == 'n8n-official'),
        isEmpty,
      );
      expect(
        catalog.entries.where((entry) => entry.id == 'unreal-engine'),
        isEmpty,
      );
      for (final entry in catalog.entries) {
        if (entry.id == 'figma') continue;
        expect(
          entry.registrationClientName,
          isNull,
          reason: 'the other entries declare no registration override',
        );
        expect(entry.registrationTokenEndpointAuthMethod, isNull);
      }

      final figma = catalog.entryById('figma')!;
      expect(figma.name, 'Figma');
      expect(figma.category, ConnectorCategory.documentation);
      expect(
        figma.authorization,
        ConnectorAuthorizationKind.dynamicRegistration,
      );
      expect(figma.url, 'https://mcp.figma.com/mcp');
      expect(figma.scopes, ['mcp:connect']);
      expect(figma.registrationClientName, 'Claude Code');
      expect(
        figma.registrationTokenEndpointAuthMethod,
        McpOAuthTokenEndpointAuthMethod.clientSecretPost,
      );
      expect(figma.setupNote, isNotEmpty);
      expect(figma.postConnect, isNotEmpty);
      expect(
        figma.source,
        'https://developers.figma.com/docs/figma-mcp-server/remote-server-installation/',
      );
      expect(
        figma.toCatalogJson()['authorization'],
        containsPair('registration', {
          'client_name': 'Claude Code',
          'token_endpoint_auth_method': 'client_secret_post',
        }),
      );

      final linear = catalog.entryById('linear')!;
      expect(linear.url, 'https://mcp.linear.app/mcp');
      expect(
        linear.authorization,
        ConnectorAuthorizationKind.dynamicRegistration,
      );
      expect(linear.source, 'https://linear.app/docs/mcp');

      final deepwiki = catalog.entryById('deepwiki')!;
      expect(deepwiki.authorization, ConnectorAuthorizationKind.none);
      expect(deepwiki.url, 'https://mcp.deepwiki.com/mcp');
      expect(
        deepwiki.defaultToolSelection,
        const McpToolSelection(include: ['read_wiki_*', 'ask_wiki_*']),
      );

      final azure = catalog.entryById('azure-devops')!;
      expect(azure.authorization, ConnectorAuthorizationKind.userSuppliedClient);
      expect(azure.setupNote, isNotEmpty);
      expect(azure.url, 'https://mcp.dev.azure.com/');
      // The provider matches the redirect exactly, so the entry declares the
      // one address the daemon listens on and a user registers.
      expect(azure.redirectHost, '127.0.0.1');
      expect(azure.redirectPort, 27418);
      expect(
        azure.oauthRedirect!.pinnedUri.toString(),
        'http://127.0.0.1:27418/callback',
      );
      expect(
        azure.toCatalogJson()['authorization'],
        containsPair('redirect', {
          'host': '127.0.0.1',
          'port': 27418,
          'uri': 'http://127.0.0.1:27418/callback',
        }),
      );

      // Google's Drive server has no dynamic registration and no public-client
      // mode, so the entry declares the secret requirement beside the ID.
      final drive = catalog.entryById('googledrive')!;
      expect(drive.authorization, ConnectorAuthorizationKind.userSuppliedClient);
      expect(drive.requiresClientSecret, isTrue);
      expect(drive.url, 'https://drivemcp.googleapis.com/mcp/v1');
      expect(drive.source, startsWith('https://developers.google.com/'));
      expect(drive.scopes, ['https://www.googleapis.com/auth/drive.file']);
      expect(
        drive.resourceIndicator,
        isFalse,
        reason: 'Google publishes no resource identifier to bind a token to',
      );
      // Google issues a refresh token only for an offline grant, so this one
      // entry asks for one instead of forcing an hourly re-consent.
      expect(
        drive.offlineAccess,
        isTrue,
        reason: 'the entry declares the capability, not a provider list',
      );
      expect(
        linear.offlineAccess,
        isFalse,
        reason: 'an entry that declares nothing keeps its old request',
      );
      // Its own fixed loopback port, distinct from the other pinned provider,
      // so two sign-ins never contend for one listener.
      expect(drive.redirectHost, '127.0.0.1');
      expect(drive.redirectPort, 27419);
      expect(drive.redirectPort, isNot(azure.redirectPort));
      expect(
        drive.oauthRedirect!.pinnedUri.toString(),
        'http://127.0.0.1:27419/callback',
      );
      expect(
        drive.setupNote,
        contains('http://127.0.0.1:27419/callback'),
        reason: 'the note names the exact redirect a user must register',
      );
      expect(
        drive.toCatalogJson()['authorization'],
        containsPair('requires_client_secret', true),
      );

      // Gmail is the same kind of user-supplied client as Drive, on its own
      // fixed loopback port so the two Google sign-ins never share a listener.
      final gmail = catalog.entryById('gmail')!;
      expect(gmail.name, 'Gmail');
      expect(gmail.category, ConnectorCategory.mailCalendar);
      expect(gmail.authorization, ConnectorAuthorizationKind.userSuppliedClient);
      expect(gmail.requiresClientSecret, isTrue);
      expect(gmail.url, 'https://gmailmcp.googleapis.com/mcp/v1');
      expect(
        gmail.source,
        'https://developers.google.com/workspace/gmail/api/guides/configure-mcp-server',
      );
      expect(gmail.offlineAccess, isTrue);
      expect(gmail.scopes, [
        'https://www.googleapis.com/auth/gmail.readonly',
        'https://www.googleapis.com/auth/gmail.send',
      ]);
      expect(gmail.redirectHost, '127.0.0.1');
      expect(gmail.redirectPort, 27420);
      expect(gmail.redirectPort, isNot(drive.redirectPort));
      expect(gmail.redirectPort, isNot(azure.redirectPort));
      expect(
        gmail.oauthRedirect!.pinnedUri.toString(),
        'http://127.0.0.1:27420/callback',
      );
      expect(
        gmail.setupNote,
        contains('http://127.0.0.1:27420/callback'),
        reason: 'the note names the exact redirect a user must register',
      );
      expect(gmail.setupNote, contains('gmail.readonly'));
      expect(gmail.setupNote, contains('gmail.send'));
      expect(
        gmail.toCatalogJson()['authorization'],
        containsPair('requires_client_secret', true),
      );
    });

    test('every ported entry round-trips through the load parser', () {
      final catalog = ConnectorCatalog.builtIn();
      final documents = connectorCatalogDocuments;
      expect(documents, hasLength(67));
      final ids = <String>{};
      for (final document in documents.values) {
        final decoded = jsonDecode(document);
        final entry = ConnectorCatalogEntry.parse(decoded);
        expect(ids.add(entry.id), isTrue, reason: 'duplicate ${entry.id}');
        expect(catalog.entryById(entry.id), isNotNull);
        // The generated document is the exact reviewed data, so it carries no
        // forbidden knob and only the allowed top-level fields.
        final keys = (decoded as Map).keys.cast<String>().toSet();
        expect(
          keys,
          containsAll(['schema_version', 'id', 'name', 'description']),
        );
        expect(keys.difference(_allowedEntryKeys), isEmpty);
      }
      expect(ids, hasLength(67));

      // The ported Hermes set is complete apart from the two documented
      // exclusions (per-install URL and local loopback HTTP transport).
      for (final ported in [
        'airtable',
        'algolia',
        'alltrails',
        'amplitude',
        'asana',
        'atlassian',
        'attio',
        'aws-knowledge',
        'betterstack',
        'buildkite',
        'calendly',
        'canva',
        'circleci',
        'clickup',
        'close',
        'cloudflare',
        'cloudinary',
        'comfy-cloud',
        'context7',
        'craft',
        'datadog',
        'deepwiki',
        'dropbox',
        'figma',
        'fireflies',
        'gamma',
        'gitlab',
        'globalping',
        'grafana',
        'hugging-face',
        'indeed',
        'intercom',
        'kiwi',
        'klaviyo',
        'linear',
        'microsoft-learn',
        'miro',
        'mixpanel',
        'monday',
        'motherduck',
        'neon',
        'netlify',
        'notion',
        'paypal',
        'plaid',
        'postman',
        'prisma-postgres',
        'railway',
        'rentahuman',
        'robinhood',
        'semgrep',
        'sentry',
        'square',
        'strava',
        'stripe',
        'supabase',
        'todoist',
        'trivago',
        'twelve-data',
        'twilio-docs',
        'vercel',
        'webflow',
        'wolfram',
        'wordpress-com',
      ]) {
        expect(catalog.entryById(ported), isNotNull, reason: ported);
      }

      final asana = catalog.entryById('asana')!;
      expect(asana.authorization, ConnectorAuthorizationKind.userSuppliedClient);
      expect(asana.requiresClientSecret, isTrue);
      expect(asana.redirectHost, 'localhost');
      expect(asana.redirectPort, 27890);
      expect(
        asana.oauthRedirect!.pinnedUri.toString(),
        'http://localhost:27890/callback',
      );
      expect(asana.setupNote, contains('http://localhost:27890/callback'));

      final huggingFace = catalog.entryById('hugging-face')!;
      expect(huggingFace.name, 'Hugging Face');

      for (final sseId in ['paypal', 'square']) {
        final entry = catalog.entryById(sseId)!;
        expect(entry.transport, ConnectorTransportKind.sse, reason: sseId);
        expect(entry.url, endsWith('/sse'), reason: sseId);
      }

      for (final entry in catalog.entries) {
        for (final text in [entry.setupNote, entry.postConnect]) {
          if (text == null) continue;
          expect(text.toLowerCase(), isNot(contains('hermes')));
          expect(text, isNot(contains('config.yaml')));
        }
      }
    });
  });

  group('entry to connector configuration', () {
    test('produces one ordinary connector configuration', () {
      final entry = ConnectorCatalogEntry.parse(_entry());
      final config = entry.toServerConfig(
        toolSelection: const McpToolSelection(include: ['read_*']),
      );

      expect(config.name, 'example');
      expect(config.serverUrl, 'https://mcp.example.com/mcp');
      expect(config.transport, McpTransportType.streamableHttp);
      expect(config.authType, McpAuthType.none);
      expect(config.command, isNull);
      expect(config.disabledTools, isEmpty);
      expect(
        config.toolSelection,
        const McpToolSelection(include: ['read_*']),
      );
      // The configuration keeps no executable authority either.
      expect(config.args, isEmpty);
      expect(config.env, isEmpty);
      expect(config.headers, isEmpty);
    });

    test('maps both OAuth kinds to the existing OAuth authentication', () {
      final dynamicEntry = ConnectorCatalogEntry.parse(
        _entry()..['authorization'] = {'kind': 'oauth_dynamic_registration'},
      );
      final userEntry = ConnectorCatalogEntry.parse(
        _entry()
          ..['authorization'] = {
            'kind': 'oauth_user_client',
            'setup_note': 'Create an app and paste its client ID.',
          },
      );

      expect(dynamicEntry.toServerConfig().authType, McpAuthType.oauth);
      expect(dynamicEntry.toServerConfig().oauthClientId, isNull);
      expect(
        userEntry.toServerConfig(clientId: 'client-1').oauthClientId,
        'client-1',
      );
    });

    test('catalog projection carries no configuration or secret', () {
      final entry = ConnectorCatalogEntry.parse(_entry());
      final projected = entry.toCatalogJson();

      expect(projected.keys, isNot(contains('config')));
      expect(projected.keys, isNot(contains('secrets')));
      expect(jsonEncode(projected), isNot(contains('secret')));
    });
  });
}
