import 'provider_endpoint_resolver.dart';

/// OpenCode Zen's fixed instance address and routed catalog address rules.
///
/// Zen is instance-only: its key lives in the provider secret store and its
/// instance address is the template base. A catalog entry may name a Zen wire
/// base on the same host under `/inference/`, never Go's `/inference/go/` path.
class ProviderZenBase {
  ProviderZenBase._();

  static const templateName = 'opencode-zen';
  static const baseUrl = 'https://opencode.ai/inference/openai/v1';

  static bool isZenTemplateName(String? name) =>
      name?.trim().toLowerCase() == templateName;

  /// Whether [candidate] is exactly the fixed Zen instance base.
  static bool isFixedInstanceBase(String? candidate) {
    if (candidate == null) return false;
    final normalized = ProviderEndpointResolver.normalizeBaseUrl(candidate);
    if (normalized != baseUrl) return false;
    return isAllowedCatalogApi(normalized);
  }

  /// Whether [candidate] is a routable Zen catalog base on the Zen host.
  ///
  /// Another host, an explicit foreign port, credentials in the address, a
  /// non-https scheme, or the Go path are all refused.
  static bool isAllowedCatalogApi(String? candidate) {
    if (candidate == null) return false;
    final normalized = ProviderEndpointResolver.normalizeBaseUrl(candidate);
    if (normalized.isEmpty) return false;
    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.toLowerCase() != 'opencode.ai' ||
        uri.authority.toLowerCase() != 'opencode.ai' ||
        uri.userInfo.isNotEmpty ||
        uri.query.isNotEmpty ||
        uri.fragment.isNotEmpty) {
      return false;
    }
    final segments = uri.pathSegments;
    if (segments.length < 2 || segments.first.toLowerCase() != 'inference') {
      return false;
    }
    final family = segments[1].toLowerCase();
    return family.isNotEmpty && family != 'go' && family != 'zen';
  }
}
