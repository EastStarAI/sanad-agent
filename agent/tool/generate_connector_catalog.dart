import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/mcp/catalog/connector_catalog_entry.dart';

import 'canonical_source.dart';

/// Embeds the authored connector catalog entries into the Agent binary.
///
/// The entries are reviewed data files under `agent/connector_catalog/`; a
/// compiled daemon has no repository beside it, so this generator renders them
/// into `lib/capabilities/mcp/catalog/generated_connector_catalog.dart`. Every
/// entry is validated at generation time with the same parser the daemon uses
/// at load time, so a broken entry fails here instead of shipping.
const _catalogDirectory = 'connector_catalog';
const _outputPath = 'lib/capabilities/mcp/catalog/generated_connector_catalog.dart';

void main(List<String> arguments) {
  final check = arguments.contains('--check');
  final agentRoot = Directory.current.absolute;
  final directory = Directory(p.join(agentRoot.path, _catalogDirectory));
  if (!directory.existsSync()) {
    stderr.writeln('Missing $_catalogDirectory/.');
    exitCode = 1;
    return;
  }
  final documents = _readDocuments(directory);
  final generated = _render(documents);
  final output = File(p.join(agentRoot.path, _outputPath));

  if (check) {
    if (!output.existsSync() ||
        !generatedSourceMatches(
          onDisk: output.readAsStringSync(),
          rendered: generated,
        )) {
      stderr.writeln(
        'Connector catalog output is stale. Run: '
        'fvm dart run tool/generate_connector_catalog.dart',
      );
      exitCode = 1;
      return;
    }
    stdout.writeln('Connector catalog valid: ${documents.length} entries.');
    return;
  }

  output
    ..createSync(recursive: true)
    ..writeAsStringSync(generated);
  stdout.writeln(
    'Generated ${p.relative(output.path, from: agentRoot.path)}: '
    '${documents.length} entries.',
  );
}

/// The authored entries, sorted by file name so the output is stable.
List<({String name, String contents})> _readDocuments(Directory directory) {
  final files =
      directory
          .listSync()
          .whereType<File>()
          .where((file) => p.extension(file.path) == '.json')
          .toList()
        ..sort((left, right) => left.path.compareTo(right.path));
  if (files.isEmpty) {
    throw FormatException('$_catalogDirectory/ contains no catalog entries.');
  }

  final ids = <String>{};
  final documents = <({String name, String contents})>[];
  for (final file in files) {
    final name = p.basename(file.path);
    final contents = canonicalLineEndings(file.readAsStringSync());
    if (utf8.encode(contents).length > ConnectorCatalogEntry.maxDocumentBytes) {
      throw FormatException('$name exceeds the catalog entry size limit.');
    }
    final entry = ConnectorCatalogEntry.parse(jsonDecode(contents));
    if (!ids.add(entry.id)) {
      throw FormatException('Duplicate connector catalog id: ${entry.id}.');
    }
    documents.add((name: name, contents: contents));
  }
  return documents;
}

String _render(List<({String name, String contents})> documents) {
  final buffer = StringBuffer()
    ..writeln('// This file is generated. Do not edit manually.')
    ..writeln('//')
    ..writeln('// The authored entries live in `agent/$_catalogDirectory/`, where')
    ..writeln('// presence in that directory is the catalog approval signal.')
    ..writeln('// `tool/generate_connector_catalog.dart --check` keeps this file in')
    ..writeln('// step with them.')
    ..writeln(
      'const Map<String, String> connectorCatalogDocuments = '
      '<String, String>{',
    );
  for (final document in documents) {
    buffer.writeln(
      '  ${jsonEncode(document.name)}: ${jsonEncode(document.contents)},',
    );
  }
  buffer.writeln('};');
  return buffer.toString();
}
