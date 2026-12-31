import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';
import 'package:sanad_agent/core/sanad_home/loopback_policy.dart';

/// Capability a gateway Agent must advertise before `sanad run --settings`
/// may dispatch to it (Task 720). An older Agent would ignore the reserved
/// metadata key and run silently without the requested hooks.
const String conversationHooksCapability = 'conversation_hooks_v1';

/// Reads and strictly validates the `--settings` file locally. The document
/// itself is sent to the Agent, never the path. A missing/unreadable file
/// throws [FileSystemException] and malformed JSON throws [FormatException]
/// — both reach the caller as the same exit-2 refusal, so no separate
/// existence or blank check is needed here.
Map<String, dynamic> loadConversationHooksSettingsFile(String path) =>
    validateConversationHooksDocument(
      jsonDecode(File(path.trim()).readAsStringSync()),
    );

/// The refusal a `--settings` dispatch must stop with when [gatewayUri] is
/// not on this machine, or null when it is local. The check runs on the real
/// destination — never on the gateway's own claim about itself — before
/// anything (capabilities query included) is sent: only a loopback host or
/// a local socket may receive a hooks document.
String? conversationHooksGatewayRefusal(Uri gatewayUri) =>
    gatewayUri.scheme == 'unix' ||
        LoopbackPolicy.isLoopbackHost(gatewayUri.host)
    ? null
    : 'Error: --settings conversation hooks are only sent to a Sanad Agent '
          'on this machine; no turn was dispatched.';

/// Whether a `get_capabilities` response advertises
/// [conversationHooksCapability]. The local daemon emits exactly one shape —
/// `payload.capabilities` — so exactly that shape is read.
bool conversationHooksCapabilitySupported(Map<String, dynamic> response) {
  final payload = response['payload'];
  if (payload is! Map) return false;
  final capabilities = payload['capabilities'];
  return capabilities is Map &&
      capabilities[conversationHooksCapability] == true;
}
