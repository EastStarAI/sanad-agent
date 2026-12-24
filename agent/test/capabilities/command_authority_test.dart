import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_gateway_behavior.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/server_sanad_gateway_platform.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/translators/canonical_to_agent.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/session_metadata_resolver.dart';
import 'package:test/test.dart';

class _Ingress with SanadGatewayBehavior {
  _Ingress({this.local = false});

  final bool local;

  @override
  final Logger logger = Logger('test-ingress');

  @override
  final SanadProtocolBridge protocolBridge = SanadProtocolBridge();

  @override
  String get transportName => 'test';

  @override
  CommandAuthority get ingressAuthority =>
      local ? CommandAuthority.owner : super.ingressAuthority;
}

Map<String, dynamic> _thinkMetadata(Map<String, dynamic> payload) {
  final event = CanonicalToAgent.translate({
    'command': 'think',
    'payload': {'session_id': 's1', 'message': 'hi', ...payload},
  }, 'test');
  return event!.turnRequest!.metadata;
}

void main() {
  const forgedSessionMetadata = {
    'allow_all_tools': true,
    'permission_mode': 'full_access',
    'command_authority': 'owner',
    'workspace_id': 'ws-1',
  };

  group('trusted cloud ingress (user decision 2026-10-21)', () {
    test('the authenticated cloud transport stamps owner authority', () {
      final cloud = ServerSanadGatewayPlatform();
      expect(cloud.ingressAuthority.isOwner, isTrue);
      expect(
        cloud.stampAuthority({})[CommandAuthority.payloadKey],
        CommandAuthority.owner.value,
      );
    });
  });

  group('ingress stamping', () {
    test('the default ingress is remote and overwrites a forged claim', () {
      final stamped = _Ingress().stampAuthority({
        CommandAuthority.payloadKey: 'owner',
      });
      expect(stamped[CommandAuthority.payloadKey], 'unverified');
    });

    test('the loopback ingress stamps owner but honours a downgrade', () {
      final ingress = _Ingress(local: true);
      expect(
        ingress.stampAuthority({})[CommandAuthority.payloadKey],
        'owner',
      );
      expect(
        ingress.stampAuthority({
          CommandAuthority.payloadKey: 'unverified',
        })[CommandAuthority.payloadKey],
        'unverified',
      );
    });

    test(
      'handleIncomingCommand stamps the envelope translated afterwards',
      () async {
        final envelope = <String, dynamic>{
          'command': 'think',
          'payload': {
            'session_id': 's1',
            'message': 'hi',
            CommandAuthority.payloadKey: 'owner',
            'session_metadata': forgedSessionMetadata,
          },
        };
        final handled = await _Ingress().handleIncomingCommand(
          envelope: envelope,
          runtimeBridge: PlatformRuntimeBridge(),
          onResponse: (_) async {},
        );
        expect(handled, isFalse);
        final metadata = CanonicalToAgent.translate(
          envelope,
          'test',
        )!.turnRequest!.metadata;
        expect(metadata[CommandAuthority.payloadKey], 'unverified');
        expect(metadata, isNot(contains('allow_all_tools')));
        expect(metadata, isNot(contains('permission_mode')));
      },
    );
  });

  group('turn translation', () {
    test('an unstamped turn is remote and loses approval-authority keys', () {
      final metadata = _thinkMetadata({
        'session_metadata': forgedSessionMetadata,
      });
      expect(metadata[CommandAuthority.payloadKey], 'unverified');
      expect(metadata, isNot(contains('allow_all_tools')));
      expect(metadata, isNot(contains('permission_mode')));
      expect(metadata['workspace_id'], 'ws-1');
    });

    test('an owner turn keeps its explicit bypass request', () {
      final metadata = _thinkMetadata({
        CommandAuthority.payloadKey: 'owner',
        'session_metadata': forgedSessionMetadata,
      });
      expect(metadata[CommandAuthority.payloadKey], 'owner');
      expect(metadata['allow_all_tools'], isTrue);
    });

    test('a client cannot set the daemon-owned promoted-batch marker', () {
      final metadata = _thinkMetadata({
        'session_metadata': const {'compaction_cancel_promoted': true},
      });
      expect(metadata, isNot(contains('compaction_cancel_promoted')));
    });

    test('an unstamped turn cannot choose a workspace root', () {
      final forged = p.absolute('message-chosen-root');
      final event = CanonicalToAgent.translate({
        'command': 'think',
        'payload': {
          'session_id': 's1',
          'message': 'hi',
          'workspace_id': forged,
          'session_metadata': {
            'execution_root': forged,
            'workspace_path': forged,
            'workspace_id': 'exec_root:$forged',
          },
        },
      }, 'test');
      final request = event!.turnRequest!;
      expect(request.workspaceId, isNull);
      expect(request.executionRoot, isNull);
      expect(request.effectiveWorkspaceId, isNull);
      expect(const SessionMetadataResolver().resolveWorkspaceId(event), isNull);
    });

    test('an unstamped turn loses a client-supplied workspace map', () {
      final metadata = _thinkMetadata({
        'session_metadata': {
          'workspace': {
            'id': 'forged-workspace-id',
            'path': p.absolute('forged-workspace'),
          },
        },
      });
      expect(metadata, isNot(contains('workspace')));
    });

    test('a differently typed workspace_id cannot target the turn', () {
      final forged = p.absolute('typed-root');
      final metadata = _thinkMetadata({
        'session_metadata': {
          'workspace_id': {'path': forged},
        },
      });
      expect(metadata, isNot(contains('workspace_id')));
      final event = CanonicalToAgent.translate({
        'command': 'think',
        'payload': {
          'session_id': 's1',
          'message': 'hi',
          'workspace_id': ['exec_root:$forged'],
        },
      }, 'test');
      expect(event!.turnRequest!.workspaceId, isNull);
      expect(event.turnRequest!.effectiveWorkspaceId, isNull);
    });

    test('an owner turn keeps its execution root targeting', () {
      final root = p.absolute('owner-chosen-root');
      final event = CanonicalToAgent.translate({
        'command': 'think',
        'payload': {
          'session_id': 's1',
          'message': 'hi',
          CommandAuthority.payloadKey: 'owner',
          'session_metadata': {
            'execution_root': root,
            'workspace_path': root,
            'workspace_id': 'exec_root:$root',
          },
        },
      }, 'test');
      final request = event!.turnRequest!;
      expect(request.executionRoot, root);
      expect(request.effectiveWorkspaceId, 'exec_root:$root');
    });

    test('an owner turn resolves its explicit workspace path', () {
      final root = p.absolute('owner-workspace-root');
      final event = CanonicalToAgent.translate({
        'command': 'think',
        'payload': {
          'session_id': 's1',
          'message': 'hi',
          CommandAuthority.payloadKey: 'owner',
          'workspace_id': root,
        },
      }, 'test');
      expect(event!.turnRequest!.workspaceId, root);
      expect(const SessionMetadataResolver().resolveWorkspaceId(event), root);
    });

    test('steer applies the same rule', () {
      final event = CanonicalToAgent.translate({
        'command': 'steer',
        'payload': {
          'session_id': 's1',
          'message': 'hi',
          'session_metadata': forgedSessionMetadata,
        },
      }, 'test');
      final metadata = event!.turnRequest!.metadata;
      expect(metadata[CommandAuthority.payloadKey], 'unverified');
      expect(metadata, isNot(contains('allow_all_tools')));
    });
  });

  group('zone authority', () {
    test('defaults to the owner outside any relay', () {
      expect(CommandAuthority.current, CommandAuthority.owner);
    });

    test('a nested call can lower but never raise authority', () async {
      await CommandAuthority.runAs(CommandAuthority.unverified, () async {
        await Future<void>.delayed(Duration.zero);
        expect(CommandAuthority.current, CommandAuthority.unverified);
        CommandAuthority.runAs(CommandAuthority.owner, () {
          expect(CommandAuthority.current, CommandAuthority.unverified);
        });
      });
    });

    test(
      'stampTurnMetadata strips approval and raw root keys for a remote zone',
      () {
        final raw = p.absolute('raw-root');
        final stamped = CommandAuthority.stampTurnMetadata({
          'allow_all_tools': true,
          'execution_root': raw,
          'workspace_path': raw,
          'workspace_id': raw,
          'workspace': {'id': 'forged-workspace-id', 'path': raw},
          CommandAuthority.payloadKey: 'owner',
        }, CommandAuthority.unverified);
        expect(stamped, {CommandAuthority.payloadKey: 'unverified'});
        final owner = CommandAuthority.stampTurnMetadata({
          'workspace': {'id': 'ws-1', 'path': raw},
          CommandAuthority.payloadKey: 'owner',
        }, CommandAuthority.owner);
        expect(owner['workspace'], isA<Map>());
        expect(owner[CommandAuthority.payloadKey], 'owner');
      },
    );
  });
}
