/// Choosing and projecting the transcription source (746h).
///
/// This owner reads the stored source through [DictationSourceStore], writes
/// a cloud choice or clears it back to the internal model, projects the six
/// wire fields, and checks a source the caller named against the stored one.
/// The service keeps only short delegating calls; unloading the warm engine
/// after a cloud choice stays with the service, injected as [onCloudChosen].
library;

import 'cloud_provider_directory.dart';
import 'cloud_transcription_bindings.dart';
import 'dictation_cloud.dart';
import 'dictation_source.dart';
import 'stt_types.dart';

/// The one owner of choosing and projecting the transcription source.
class DictationSourceSelection {
  DictationSourceSelection({
    required DictationSourceStore store,
    CloudProviderDirectory? providers,
    required String Function() language,
    required SttCatalogEntry? Function() selectedEntry,
    required Future<void> Function() onCloudChosen,
  }) : _store = store,
       _providers = providers,
       _language = language,
       _selectedEntry = selectedEntry,
       _onCloudChosen = onCloudChosen;

  final DictationSourceStore _store;

  /// Provider connections a chosen cloud source may name.
  final CloudProviderDirectory? _providers;

  /// The settings language at read time; settings can be reloaded.
  final String Function() _language;

  /// The selected catalog entry at read time, for the internal projection.
  final SttCatalogEntry? Function() _selectedEntry;

  /// Drops the warm local engine once a cloud choice is stored.
  final Future<void> Function() _onCloudChosen;

  /// What reading the stored source found: internal, a cloud choice, or a
  /// typed error for an invalid/unreadable file.
  DictationSourceState get state => _store.readState();

  /// The stored cloud choice, or null when no valid cloud choice is stored.
  DictationSourceChoice? get choice => state.choice;

  /// One read of the stored source. A press pins this snapshot and compares
  /// the source it named against it; no later read decides its engine.
  DictationSourceState snapshot() => _store.readState();

  /// Where dictation sends audio, readable before the press: provider, place,
  /// mode and language. Never carries a credential.
  Map<String, dynamic> payload() => payloadFor(state);

  /// The projection of one already-read [current] snapshot, so a refusal
  /// answers with the same source the press was compared against.
  Map<String, dynamic> payloadFor(DictationSourceState current) {
    final stored = current.choice;
    return transcriptionSourceProjection(
      choice: stored,
      error: current.error,
      provider: stored == null ? null : _providers?.find(stored.providerId),
      language: _language(),
      selectedEntry: _selectedEntry(),
    );
  }

  /// Chooses one cloud provider for this Home.
  ///
  /// Validation happens before the write: only a bound wire is offered, and a
  /// refusal leaves the stored choice and every local model untouched.
  Future<void> selectCloud({
    required String providerId,
    CloudDictationMode mode = CloudDictationMode.batch,
    String? language,
  }) async {
    final provider = _providers?.find(providerId);
    if (provider == null) {
      throw SttException(
        'source_not_found',
        'no provider connection with id "$providerId"',
      );
    }
    if (boundCloudTranscriptionFor(
          templateId: provider.templateId,
          mode: mode,
        ) ==
        null) {
      throw CloudDictationFailure.unsupportedSource(mode);
    }
    final lang = (language ?? _language()).trim();
    if (lang.isEmpty || lang.length > 8) {
      throw const SttException(
        'source_invalid',
        'the transcription language is invalid',
      );
    }
    await _store.write(
      DictationSourceChoice(providerId: providerId, mode: mode, language: lang),
    );
    await _onCloudChosen();
  }

  /// Returns this Home to the internal dictation model.
  Future<void> selectInternal() => _store.clear();

  /// Whether the source a caller named (`source` + `provider_id` on `start`)
  /// is still the stored one. An internal source without the field still
  /// matches, so older Clients keep working and can never start a cloud take
  /// unaware; a cloud source must name `cloud` and its provider.
  bool matchesNamed({String? source, String? providerId}) =>
      matchesIn(state, source: source, providerId: providerId);

  /// Whether the named source matches one already-read [current] snapshot:
  /// an internal snapshot still matches an unnamed start, a cloud snapshot
  /// only its own `cloud` + provider pair.
  bool matchesIn(
    DictationSourceState current, {
    String? source,
    String? providerId,
  }) {
    final stored = current.choice;
    return stored == null
        ? providerId == null && (source == null || source == 'internal')
        : source == 'cloud' && providerId == stored.providerId;
  }
}
