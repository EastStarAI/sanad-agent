/// Declared-modality evidence grammar shared by endpoint model metadata and the
/// `models.dev` catalog.
///
/// A declaration is evidence only in its own modality form: a modality list
/// establishes a kind when it contains that modality or one of its MIME
/// subtypes (case-insensitively) — `image`/`image/<subtype>`, `pdf` or
/// `application/pdf`, `audio`/`audio/<subtype>`, `video`/`video/<subtype>` —
/// and establishes a positive text-only declaration when every entry names a
/// non-matching modality. A malformed list, or one carrying a wildcard that
/// names no modality (`*`, `*/*`), establishes neither state. Nothing here is
/// inferred from a model name, and no coercion can establish support.
library;

import '../provider_runtime/provider_abilities.dart';

/// Wildcards that claim "any modality" without naming one. They stay
/// unestablished rather than becoming a positive text-only declaration.
const Set<String> _wildcardModalities = {'*', '*/*'};

/// Normalized declared modalities, or `null` when [raw] is not a non-empty list
/// of non-empty strings.
///
/// A malformed complete-list declaration establishes neither state, so a single
/// unusable entry invalidates the whole list.
Set<String>? declaredModalityTokens(Object? raw) {
  if (raw is! List || raw.isEmpty) return null;
  final tokens = <String>{};
  for (final entry in raw) {
    if (entry is! String) return null;
    final token = entry.trim().toLowerCase();
    if (token.isEmpty) return null;
    tokens.add(token);
  }
  return tokens;
}

/// Whether [token] declares image input: the bare modality or any MIME subtype.
bool declaresImageModality(String token) {
  final normalized = token.trim().toLowerCase();
  return normalized == 'image' || normalized.startsWith('image/');
}

/// Whether [token] declares image input in a provider capability list, where
/// `vision` is the native name for the same capability.
bool declaresVisionOrImageModality(String token) =>
    token.trim().toLowerCase() == 'vision' || declaresImageModality(token);

/// Whether [token] declares input of [kind]: the bare modality or a MIME type
/// that names exactly that kind.
bool declaresModality(String token, ProviderInputKind kind) {
  final normalized = token.trim().toLowerCase();
  switch (kind) {
    case ProviderInputKind.image:
      return declaresImageModality(normalized);
    case ProviderInputKind.pdf:
      return normalized == 'pdf' || normalized == 'application/pdf';
    case ProviderInputKind.audio:
      return normalized == 'audio' || normalized.startsWith('audio/');
    case ProviderInputKind.video:
      return normalized == 'video' || normalized.startsWith('video/');
  }
}

/// True for a match; false for a complete list without one; null for missing,
/// malformed or wildcard evidence with no match.
bool? declaredInputKindSupport(Object? raw, ProviderInputKind kind) {
  final tokens = declaredModalityTokens(raw);
  if (tokens == null) return null;
  if (tokens.any((token) => declaresModality(token, kind))) return true;
  return tokens.any(_wildcardModalities.contains) ? null : false;
}

/// Tri-state image-input evidence from a raw declared modality list.
///
/// `true` when an entry declares image input, `false` when the list positively
/// declares modalities without one, and `null` when the declaration is
/// malformed or wildcard-only.
bool? declaredImageModalitySupport(Object? raw) =>
    declaredInputKindSupport(raw, ProviderInputKind.image);
