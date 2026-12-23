import 'package:sanad_client/features/conversations/domain/models/session.dart';

String? resolveProviderDisplayName({
  required Session? session,
  required String? providerId,
  required Map<String, String> providerDisplayNames,
}) {
  final normalizedProviderId = providerId?.trim();
  if (normalizedProviderId == null || normalizedProviderId.isEmpty) {
    return null;
  }

  if (_sessionMetadataMatchesProvider(session, normalizedProviderId)) {
    final metadataDisplayName = session?.metadata?['provider_display_name']?.toString().trim();
    if (metadataDisplayName != null && metadataDisplayName.isNotEmpty) {
      return metadataDisplayName;
    }

    final metadataDisplayFallback = session?.metadata?['provider_display']?.toString().trim();
    if (metadataDisplayFallback != null && metadataDisplayFallback.isNotEmpty) {
      return metadataDisplayFallback;
    }
  }

  final mapped = providerDisplayNames[normalizedProviderId];
  if (mapped != null && mapped.trim().isNotEmpty) {
    return mapped.trim();
  }

  if (_looksLikeUuid(normalizedProviderId)) {
    return null;
  }

  return normalizedProviderId
      .replaceAll('_', '-')
      .split('-')
      .where((part) => part.isNotEmpty)
      .map(
        (part) => part.length == 1 ? part.toUpperCase() : '${part[0].toUpperCase()}${part.substring(1)}',
      )
      .join(' ');
}

String? sessionModelProviderId(Session? session) {
  for (final value in [
    session?.modelProvider,
    session?.metadata?['provider'],
    session?.metadata?['model_provider'],
  ]) {
    final id = value?.toString().trim();
    if (id != null && id.isNotEmpty) return id;
  }
  return null;
}

/// The composer-style label of one model route.
///
/// The provider display name is resolved exactly as the composer resolves it,
/// and the provider prefix or any route segment is stripped from [modelId], so
/// the composer and every other surface name a route the same way. Returns
/// null when [modelId] is empty.
String? modelRouteLabel({
  required Session? session,
  required String? providerId,
  required String? modelId,
  required Map<String, String> providerDisplayNames,
}) {
  final activeModelId = modelId?.trim();
  if (activeModelId == null || activeModelId.isEmpty) return null;
  final activeProviderId = providerId?.trim();
  var cleanModelName = activeModelId;
  if (activeProviderId != null && activeProviderId.isNotEmpty) {
    final prefix = '${activeProviderId.toLowerCase()}/';
    if (cleanModelName.toLowerCase().startsWith(prefix)) {
      cleanModelName = cleanModelName.substring(prefix.length);
    }
  }
  if (cleanModelName.contains('/')) {
    cleanModelName = cleanModelName.split('/').last;
  }
  final providerDisplayName = resolveProviderDisplayName(
    session: session,
    providerId: activeProviderId,
    providerDisplayNames: providerDisplayNames,
  );
  if (providerDisplayName != null && providerDisplayName.isNotEmpty) {
    return '$providerDisplayName | $cleanModelName';
  }
  return cleanModelName;
}

bool _sessionMetadataMatchesProvider(Session? session, String providerId) {
  final sessionProviderId = session?.modelProvider?.trim();
  if (sessionProviderId != null && sessionProviderId.isNotEmpty) {
    return sessionProviderId == providerId;
  }

  final metadataProviderId =
      session?.metadata?['provider_instance_id']?.toString().trim() ??
      session?.metadata?['provider']?.toString().trim() ??
      session?.metadata?['model_provider']?.toString().trim();
  return metadataProviderId == providerId;
}

bool _looksLikeUuid(String value) {
  final parts = value.split('-');
  const expectedLengths = [8, 4, 4, 4, 12];
  if (parts.length != expectedLengths.length) return false;

  for (var i = 0; i < expectedLengths.length; i++) {
    final part = parts[i];
    if (part.length != expectedLengths[i]) return false;
    for (final codeUnit in part.codeUnits) {
      final isDigit = codeUnit >= 48 && codeUnit <= 57;
      final isUpperHex = codeUnit >= 65 && codeUnit <= 70;
      final isLowerHex = codeUnit >= 97 && codeUnit <= 102;
      if (!isDigit && !isUpperHex && !isLowerHex) return false;
    }
  }

  return true;
}
