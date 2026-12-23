import 'dart:convert';

import 'package:logging/logging.dart';

import 'connector_catalog_entry.dart';
import 'generated_connector_catalog.dart';

/// One authored catalog data file, as embedded into the daemon binary.
class ConnectorCatalogDocument {
  const ConnectorCatalogDocument({required this.name, required this.contents});

  /// The repository file name, for diagnostics only.
  final String name;

  /// The raw JSON text of the entry.
  final String contents;
}

/// One skipped catalog document, with the bounded reason it was skipped.
class ConnectorCatalogSkip {
  const ConnectorCatalogSkip({
    required this.name,
    required this.code,
    required this.message,
  });

  final String name;
  final String code;
  final String message;

  Map<String, dynamic> toJson() => {
    'name': name,
    'code': code,
    'message': message,
  };
}

/// The daemon-owned connector catalog.
///
/// Entries are reviewed data files in the repository; presence in the catalog
/// directory is the approval signal, so no remote registration service exists
/// and a catalog change is a data change. Every document is revalidated when it
/// is loaded, because the approval signal is a review, not a signature.
///
/// One invalid document never fails the catalog. It is skipped with one
/// bounded diagnostic line, and a document whose `schema_version` is newer than
/// this build understands is skipped the same way, so a future catalog stays
/// forward-compatible with an older daemon.
class ConnectorCatalog {
  ConnectorCatalog._({
    required this.entries,
    required this.skips,
  });

  static final Logger _logger = Logger('ConnectorCatalog');

  /// The validated entries, in catalog document order.
  final List<ConnectorCatalogEntry> entries;

  /// The documents this load skipped.
  final List<ConnectorCatalogSkip> skips;

  /// Whether the catalog is empty because every document was rejected.
  bool get isEmpty => entries.isEmpty;

  /// The entry named [id], or `null`.
  ConnectorCatalogEntry? entryById(String id) {
    final normalized = id.trim();
    if (normalized.isEmpty) return null;
    for (final entry in entries) {
      if (entry.id == normalized) return entry;
    }
    return null;
  }

  /// Parses and validates [documents] in order.
  ///
  /// [logger] exists so a focused test can observe the bounded diagnostics; the
  /// daemon uses the catalog's own logger.
  static ConnectorCatalog fromDocuments(
    Iterable<ConnectorCatalogDocument> documents, {
    Logger? logger,
  }) {
    final log = logger ?? _logger;
    final entries = <ConnectorCatalogEntry>[];
    final skips = <ConnectorCatalogSkip>[];
    final ids = <String>{};

    for (final document in documents) {
      if (entries.length >= ConnectorCatalogEntry.maxEntries) {
        skips.add(
          ConnectorCatalogSkip(
            name: document.name,
            code: 'catalog_full',
            message: 'The catalog already holds the maximum entry count.',
          ),
        );
        break;
      }
      final skip = _skipFor(document, ids);
      if (skip != null) {
        skips.add(skip);
        log.warning('Skipped connector catalog entry: ${skip.code}.');
        continue;
      }
      final ConnectorCatalogEntry entry;
      try {
        entry = ConnectorCatalogEntry.parse(jsonDecode(document.contents));
      } on ConnectorCatalogRejection catch (rejection) {
        skips.add(
          ConnectorCatalogSkip(
            name: document.name,
            code: rejection.code,
            message: rejection.message,
          ),
        );
        log.warning('Skipped connector catalog entry: ${rejection.code}.');
        continue;
      }
      ids.add(entry.id);
      entries.add(entry);
    }

    if (skips.isNotEmpty) {
      log.warning(
        'Connector catalog loaded ${entries.length} entries and skipped '
        '${skips.length}.',
      );
    }
    log.fine('Connector catalog loaded ${entries.length} entries.');
    return ConnectorCatalog._(entries: entries, skips: skips);
  }

  /// The catalog compiled into this build.
  static ConnectorCatalog builtIn() => _builtIn;

  static final ConnectorCatalog _builtIn = fromDocuments(
    connectorCatalogDocuments.entries
        .map(
          (entry) => ConnectorCatalogDocument(
            name: entry.key,
            contents: entry.value,
          ),
        )
        .toList(growable: false),
  );

  /// Validates a document's envelope before parsing its entry.
  static ConnectorCatalogSkip? _skipFor(
    ConnectorCatalogDocument document,
    Set<String> ids,
  ) {
    final bytes = utf8.encode(document.contents).length;
    if (bytes > ConnectorCatalogEntry.maxDocumentBytes) {
      return ConnectorCatalogSkip(
        name: document.name,
        code: 'document_too_large',
        message: 'The catalog entry document exceeds the size limit.',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(document.contents);
    } on FormatException {
      return ConnectorCatalogSkip(
        name: document.name,
        code: 'malformed_document',
        message: 'The catalog entry is not valid JSON.',
      );
    }
    if (decoded is! Map) {
      return ConnectorCatalogSkip(
        name: document.name,
        code: 'malformed_document',
        message: 'The catalog entry must be a JSON object.',
      );
    }
    final id = decoded['id'];
    if (id is String && ids.contains(id.trim())) {
      return ConnectorCatalogSkip(
        name: document.name,
        code: 'duplicate_id',
        message: 'Another catalog entry already uses this id.',
      );
    }
    return null;
  }
}
