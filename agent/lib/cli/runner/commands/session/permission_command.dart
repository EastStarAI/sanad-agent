import 'dart:async';
import 'dart:convert' hide json;

import 'session_subcommand_base.dart';

class SessionPermissionCommand extends SessionSubcommandBase {
  SessionPermissionCommand({
    super.clientFactory,
    super.clientOverride,
    super.customAction,
  }) {
    argParser
      ..addOption(
        'request-id',
        abbr: 'r',
        help: 'Request ID of the pending tool permission',
      )
      ..addFlag(
        'allow',
        help: 'Grant permission for the tool execution',
        negatable: false,
      )
      ..addFlag(
        'deny',
        help: 'Deny permission for the tool execution',
        negatable: false,
      )
      ..addOption('decision', abbr: 'd', help: 'Decision: "allow" or "deny"')
      ..addOption(
        'scope',
        help: 'Permission scope: once, session, workspace',
        defaultsTo: 'once',
      )
      ..addOption(
        'comment',
        abbr: 'c',
        help: 'Optional comment explaining the decision',
      )
      ..addOption(
        'elicitation-action',
        help: 'Elicitation action: "accept", "decline", or "cancel"',
      )
      ..addOption(
        'elicitation-content',
        help: 'JSON object of values for an accepted elicitation',
      )
      ..addOption(
        'file',
        abbr: 'f',
        help: 'Path to a JSON file containing the permission decision',
      );
  }

  @override
  String get name => 'permission';

  @override
  List<String> get aliases => const ['permit', 'decide'];

  @override
  String get description =>
      'Submit an explicit permission decision (allow/deny) for a gated tool request or an MCP elicitation action';

  @override
  String get invocation =>
      'sanad session permission <session-id> --request-id <req-id> (--allow / --deny | --elicitation-action accept|decline|cancel)';

  @override
  Future<int> execute() async {
    final id = resolveSessionId();
    if (id == null) {
      stderrSink.writeln('Error: Session ID is required.');
      stderrSink.writeln('Usage: $invocation');
      return 1;
    }

    final reqId = resolveRequestId();
    if (reqId == null) {
      stderrSink.writeln('Error: Request ID is required.');
      stderrSink.writeln('Usage: $invocation');
      return 1;
    }

    bool? allowed;
    String? decision;
    String? elicitationAction;
    Map<String, dynamic>? elicitationContent;
    String scope = getOption('scope') ?? 'once';
    String? comment = getOption('comment');

    final filePath = getOption('file');
    if (filePath != null && filePath.isNotEmpty) {
      final decoded = readPermissionFile(filePath);
      if (decoded == null) return 1;
      if (decoded.containsKey('allowed')) {
        allowed = decoded['allowed'] == true;
      }
      if (decoded.containsKey('decision')) {
        decision = decoded['decision']?.toString();
        if (decision == 'allow') allowed = true;
        if (decision == 'deny') allowed = false;
      }
      if (decoded.containsKey('scope')) {
        scope = decoded['scope']?.toString() ?? scope;
      }
      if (decoded.containsKey('comment')) {
        comment = decoded['comment']?.toString();
      }
      if (decoded.containsKey('elicitation_action')) {
        elicitationAction = decoded['elicitation_action']?.toString();
      }
      if (decoded.containsKey('elicitation_content')) {
        final rawContent = decoded['elicitation_content'];
        if (rawContent is! Map) {
          stderrSink.writeln(
            'Error: elicitation_content must be a JSON object.',
          );
          return 1;
        }
        elicitationContent = Map<String, dynamic>.from(rawContent);
      }
    }

    final allowFlag = getFlag('allow');
    final denyFlag = getFlag('deny');
    if (allowFlag && denyFlag) {
      stderrSink.writeln('Error: --allow conflicts with --deny.');
      return 1;
    }
    final rawDecisionOption = getOption('decision')?.trim().toLowerCase();
    final decisionOption =
        rawDecisionOption == null || rawDecisionOption.isEmpty
            ? null
            : rawDecisionOption;
    if (decisionOption != null &&
        decisionOption != 'allow' &&
        decisionOption != 'deny') {
      stderrSink.writeln('Error: --decision must be allow or deny.');
      return 1;
    }
    bool? flagAllowed;
    if (allowFlag) flagAllowed = true;
    if (denyFlag) flagAllowed = false;
    if (decisionOption != null) {
      final decisionAllows = decisionOption == 'allow';
      if (flagAllowed != null && flagAllowed != decisionAllows) {
        stderrSink.writeln('Error: --decision conflicts with --allow/--deny.');
        return 1;
      }
      flagAllowed = decisionAllows;
    }
    if (flagAllowed != null) {
      if (allowed != null && allowed != flagAllowed) {
        stderrSink.writeln(
          'Error: Decision conflicts between --file and CLI flags.',
        );
        return 1;
      }
      allowed = flagAllowed;
      decision = flagAllowed ? 'allow' : 'deny';
    }

    final optionAction = getOption('elicitation-action')?.trim().toLowerCase();
    if (optionAction != null && optionAction.isNotEmpty) {
      final fileAction = elicitationAction?.trim().toLowerCase();
      if (fileAction != null &&
          fileAction.isNotEmpty &&
          fileAction != optionAction) {
        stderrSink.writeln(
          'Error: --elicitation-action conflicts with elicitation_action in '
          '--file.',
        );
        return 1;
      }
      elicitationAction = optionAction;
    }
    final rawContentOption = getOption('elicitation-content');
    if (rawContentOption != null && rawContentOption.trim().isNotEmpty) {
      final Map<String, dynamic> decodedContent;
      try {
        final decoded = jsonDecode(rawContentOption);
        if (decoded is! Map) {
          stderrSink.writeln(
            'Error: --elicitation-content must be a JSON object.',
          );
          return 1;
        }
        decodedContent = Map<String, dynamic>.from(decoded);
      } catch (_) {
        stderrSink.writeln(
          'Error: Failed to parse --elicitation-content JSON.',
        );
        return 1;
      }
      if (elicitationContent != null &&
          !_jsonValueEquals(elicitationContent, decodedContent)) {
        stderrSink.writeln(
          'Error: --elicitation-content conflicts with elicitation_content in '
          '--file.',
        );
        return 1;
      }
      elicitationContent = decodedContent;
    }

    if (elicitationAction != null) {
      final normalizedAction = elicitationAction.trim().toLowerCase();
      if (!const {'accept', 'decline', 'cancel'}.contains(normalizedAction)) {
        stderrSink.writeln(
          'Error: --elicitation-action must be accept, decline, or cancel.',
        );
        stderrSink.writeln('Usage: $invocation');
        return 1;
      }
      elicitationAction = normalizedAction;
      if (elicitationAction != 'accept' && elicitationContent != null) {
        stderrSink.writeln(
          'Error: --elicitation-content is only valid with accept.',
        );
        return 1;
      }
    } else if (elicitationContent != null) {
      stderrSink.writeln(
        'Error: --elicitation-content requires --elicitation-action accept.',
      );
      return 1;
    }

    if (elicitationAction != null) {
      final actionAllows = elicitationAction == 'accept';
      if (allowed != null && allowed != actionAllows) {
        stderrSink.writeln(
          'Error: Decision conflicts with --elicitation-action.',
        );
        return 1;
      }
      allowed = actionAllows;
      decision = actionAllows ? 'allow' : 'deny';
    }

    if (allowed == null) {
      stderrSink.writeln(
        'Error: Decision must specify either --allow, --deny, or --decision allow|deny.',
      );
      stderrSink.writeln('Usage: $invocation');
      return 1;
    }

    decision ??= allowed ? 'allow' : 'deny';

    try {
      return await withClient((client) async {
        final result = await client.respondToolPermission(
          sessionId: id,
          requestId: reqId,
          allowed: allowed!,
          scope: scope,
          decision: decision,
          comment: comment,
          elicitationAction: elicitationAction,
          elicitationContent: elicitationContent,
        );

        final payload = result['payload'] is Map
            ? Map<String, dynamic>.from(result['payload'] as Map)
            : result;
        final outcome = payload['outcome']?.toString() ?? 'resolved';

        if (json) {
          stdoutSink.writeln(
            jsonEncode({
              'session_id': id,
              'request_id': reqId,
              'status': 'resolved',
              'outcome': outcome,
              if (elicitationAction != null)
                'elicitation_action': elicitationAction
              else ...{'decision': decision, 'scope': scope},
            }),
          );
        } else if (elicitationAction != null) {
          stdoutSink.writeln(
            'Elicitation $elicitationAction submitted for session $id '
            '(request $reqId).',
          );
        } else {
          stdoutSink.writeln(
            'Permission $decision submitted for session $id (request $reqId).',
          );
        }
        return 0;
      });
    } catch (e) {
      rethrowEndpointFailure(e);
      stderrSink.writeln('Error: $e');
      if (json) {
        stdoutSink.writeln(
          jsonEncode({
            'session_id': id,
            'request_id': reqId,
            'status': 'error',
            'error': e.toString(),
          }),
        );
      }
      return 1;
    }
  }
}

bool _jsonValueEquals(Object? left, Object? right) {
  if (left is Map && right is Map) {
    if (left.length != right.length) return false;
    for (final entry in left.entries) {
      if (!right.containsKey(entry.key) ||
          !_jsonValueEquals(entry.value, right[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (left is List && right is List) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (!_jsonValueEquals(left[index], right[index])) return false;
    }
    return true;
  }
  return left == right;
}
