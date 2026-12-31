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

/// Tri-state declared input-kind evidence from one modality list.
///
/// `true` declares the kind, `false` is a positive declaration without it, and
/// `null` is no established state (a wildcard kept it unestablished).
class DeclaredInputModalities {
  final bool? image;
  final bool? pdf;
  final bool? audio;
  final bool? video;

  const DeclaredInputModalities({
    this.image,
    this.pdf,
    this.audio,
    this.video,
  });

  bool? of(ProviderInputKind kind) => switch (kind) {
    ProviderInputKind.image => image,
    ProviderInputKind.pdf => pdf,
    ProviderInputKind.audio => audio,
    ProviderInputKind.video => video,
  };
}

/// Parses one declared modality list into per-kind evidence, or `null` when
/// [raw] is malformed.
DeclaredInputModalities? declaredInputModalities(Object? raw) {
  final tokens = declaredModalityTokens(raw);
  if (tokens == null) return null;
  final wildcard = tokens.any(_wildcardModalities.contains);
  bool? state(ProviderInputKind kind) {
    if (tokens.any((token) => declaresModality(token, kind))) return true;
    return wildcard ? null : false;
  }

  return DeclaredInputModalities(
    image: state(ProviderInputKind.image),
    pdf: state(ProviderInputKind.pdf),
    audio: state(ProviderInputKind.audio),
    video: state(ProviderInputKind.video),
  );
}

/// Tri-state image-input evidence from a raw declared modality list.
///
/// `true` when an entry declares image input, `false` when the list positively
/// declares modalities without one, and `null` when the declaration is
/// malformed or wildcard-only.
bool? declaredImageModalitySupport(Object? raw) =>
    declaredInputModalities(raw)?.image;
