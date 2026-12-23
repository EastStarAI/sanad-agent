/// The Client half of the workspace file read contract.
///
/// The Agent generates `agent/test/fixtures/workspace_file_read_contract.json`
/// from real handler replies; this suite decodes the same bytes with the real
/// Client decoder, so a wire change the Client cannot read fails on both sides.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';

void main() {
  final fixture = _load();
  Map<String, dynamic> reply(String name) =>
      Map<String, dynamic>.from((fixture['cases'] as Map)[name] as Map);

  WorkspaceFileContent decode(String name) =>
      WorkspaceFileContent.fromReply('a.txt', reply(name));

  test('the real decoder reads a real Agent page', () {
    final page = decode('text_page');
    expect(page.state, WorkspaceFileReadState.content);
    expect(page.path, 'a.txt');
    expect(page.content, 'hello');
    expect(page.size, 12);
    expect(page.modifiedAt, DateTime.utc(2026, 1, 2, 3, 4, 5));
    expect(page.redacted, isFalse);
    expect(page.truncated, isTrue);
    expect(page.nextOffset, 1);
    expect(page.revision, '<revision>');
  });

  test('the real decoder reads a real Agent binary page', () {
    final page = decode('binary');
    expect(page.state, WorkspaceFileReadState.binary);
    expect(page.content, isEmpty);
    expect(page.truncated, isFalse);
    expect(page.nextOffset, isNull);
  });

  test('each Agent refusal maps to one state without content', () {
    expect(decode('outside_workspace').state, WorkspaceFileReadState.outsideWorkspace);
    expect(decode('missing').state, WorkspaceFileReadState.missing);
    expect(decode('too_large').state, WorkspaceFileReadState.tooLarge);
    final stale = decode('stale_revision');
    expect(stale.state, WorkspaceFileReadState.refused);
    expect(stale.code, 'stale_revision');
    expect(stale.content, isEmpty);
    expect(stale.size, 0);
    expect(stale.revision, isEmpty);
  });

  test('a missing or malformed reply is failed, never a local read', () {
    expect(
      WorkspaceFileContent.fromReply('a.txt', null).state,
      WorkspaceFileReadState.failed,
    );
    expect(
      WorkspaceFileContent.fromReply('a.txt', {
        'event': 'something_else',
        'payload': <String, dynamic>{},
      }).state,
      WorkspaceFileReadState.failed,
    );
    expect(
      WorkspaceFileContent.fromReply('a.txt', {
        'event': 'error',
        'payload': <String, dynamic>{},
      }).state,
      WorkspaceFileReadState.failed,
    );
  });

  test('an unadvertised peer resolves unsupported without content', () {
    const unsupported = WorkspaceFileContent.unsupported('a.txt');
    expect(unsupported.state, WorkspaceFileReadState.unsupported);
    expect(unsupported.path, 'a.txt');
    expect(unsupported.content, isEmpty);
  });
}

Map<String, dynamic> _load() {
  const relative = 'agent/test/fixtures/workspace_file_read_contract.json';
  var directory = Directory.current;
  for (var depth = 0; depth < 4; depth++) {
    final candidate = File('${directory.path}/$relative');
    if (candidate.existsSync()) {
      return Map<String, dynamic>.from(
        jsonDecode(candidate.readAsStringSync()) as Map,
      );
    }
    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }
  throw StateError('$relative was not found from ${Directory.current.path}.');
}
