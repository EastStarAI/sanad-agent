import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';

/// Capability a gateway Agent must advertise before `sanad run --settings`
/// may dispatch to it (Task 720). An older Agent would ignore the reserved
/// metadata key and run silently without the requested hooks.
const String conversationHooksCapability = 'conversation_hooks_v1';

/// Reads and strictly validates the `--settings` file locally. The document
/// itself is sent to the Agent, never the path. Throws [FormatException]
/// with a value-free reason for malformed JSON, an empty file, or any
/// document `validateConversationHooksDocument` refuses.
Map<String, dynamic> loadConversationHooksSettingsFile(String path) {
  final file = File(path.trim());
  if (!file.existsSync()) {
    throw FormatException('settings file "$path" does not exist');
  }
  final content = file.readAsStringSync();
  if (content.trim().isEmpty) {
    throw FormatException('settings file "$path" is empty');
  }
  Object? decoded;
  try {
    decoded = jsonDecode(content);
  } on FormatException {
    throw FormatException('settings file "$path" is not valid JSON');
  }
  return validateConversationHooksDocument(decoded);
}

/// Whether a `get_capabilities` response advertises
/// [conversationHooksCapability], in any of the envelope shapes the gateway
/// and its clients use (flat, nested `capabilities`, or under `payload`).
bool conversationHooksCapabilitySupported(Map<String, dynamic> response) {
  bool advertises(Map<String, dynamic> map) =>
      map[conversationHooksCapability] == true;
  if (advertises(response)) return true;
  final capabilities = response['capabilities'];
  if (capabilities is Map &&
      advertises(Map<String, dynamic>.from(capabilities))) {
    return true;
  }
  final payload = response['payload'];
  if (payload is Map) {
    final payloadMap = Map<String, dynamic>.from(payload);
    if (advertises(payloadMap)) return true;
    final nested = payloadMap['capabilities'];
    if (nested is Map && advertises(Map<String, dynamic>.from(nested))) {
      return true;
    }
  }
  return false;
}
