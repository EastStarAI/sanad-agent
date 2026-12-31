import '../secret_record.dart';

/// Identity headers derived from the OAuth access token JWT payload at request
/// time. Nothing here is persisted: account and residency stay out of secret
/// records, summaries, logs, and events.
Map<String, String> codexIdentityHeadersFromToken(String accessToken) {
  final claims = decodeJwtClaims(accessToken);
  final auth = claims['https://api.openai.com/auth'];
  if (auth is! Map) return const <String, String>{};
  final accountId = auth['chatgpt_account_id']?.toString().trim() ?? '';
  final residency =
      (auth['chatgpt_data_residency'] ?? auth['chatgpt_compute_residency'])
          ?.toString()
          .trim() ??
      '';
  return {
    if (accountId.isNotEmpty) 'ChatGPT-Account-ID': accountId,
    if (residency.isNotEmpty) 'x-openai-internal-codex-residency': residency,
  };
}

/// Complete header set for one Codex image POST, rebuilt for every request.
Map<String, String> buildCodexImageHeaders({
  required String accessToken,
  required String turnId,
  required String userAgent,
}) => {
  'Authorization': 'Bearer $accessToken',
  'Content-Type': 'application/json',
  'Accept': 'application/json',
  'originator': 'sanad-agent',
  'User-Agent': userAgent,
  'x-codex-image-turn-id': turnId,
  ...codexIdentityHeadersFromToken(accessToken),
};
