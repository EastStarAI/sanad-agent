// Guard: the Client's secret/key/env classification stays the Agent's rule.
//
// The Agent hides credential and key files and redacts project `.env` values
// in its own content reader (`workspace_file_content_policy.dart` and
// `project_env_redactor.dart`). The Client direct read (card 493) must skip
// exactly those files so they keep coming from the Agent. The Client cannot
// import Agent code and the Agent must not change, so the Client carries one
// mirrored rule and this guard parses the Agent's own source and fails on any
// difference, so the copy cannot drift silently.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_sensitivity.dart';

void main() {
  final packageRoot = _findPackageRoot();
  final repoRoot = packageRoot.parent;
  final policyFile = File(
    '${repoRoot.path}/agent/lib/capabilities/runtime/workspace_tools/workspace_file_content_policy.dart',
  );
  final redactorFile = File(
    '${repoRoot.path}/agent/lib/capabilities/runtime/workspace_tools/project_env_redactor.dart',
  );

  test('the Agent rule sources are present', () {
    expect(policyFile.existsSync(), isTrue, reason: 'Agent file content policy source is missing.');
    expect(redactorFile.existsSync(), isTrue, reason: 'Agent project env redactor source is missing.');
  });

  test('credential names, suffixes and path fragments equal the Agent rule', () {
    final policy = policyFile.readAsStringSync();
    expect(
      workspaceCredentialFileNames,
      _quotedStringsInBlock(policy, '_credentialNames', open: '{', close: '};'),
    );
    expect(
      workspaceCredentialFileSuffixes,
      _quotedStringsInBlock(policy, '_credentialSuffixes', open: '{', close: '};'),
    );
    expect(
      workspaceCredentialPathFragments.toSet(),
      _quotedStringsInBlock(policy, '_credentialPathFragments', open: '[', close: '];'),
    );
  });

  test('project env templates and the private-key marker equal the Agent rule', () {
    final redactor = redactorFile.readAsStringSync();
    expect(
      workspaceProjectEnvTemplateNames,
      _quotedStringsInBlock(redactor, '_templateNames', open: '{', close: '};'),
    );
    final policy = policyFile.readAsStringSync();
    expect(workspacePrivateKeyMarker, _firstRawStringAfter(policy, '_privateKeyBlock = RegExp('));
  });

  test('the parser reports a drifted rule', () {
    const fake = "static const Set<String> _names = {\n    'id_rsa',\n    'new-secret-name',\n  };";
    final parsed = _quotedStringsInBlock(fake, '_names', open: '{', close: '};');
    expect(parsed, contains('new-secret-name'));
    expect(parsed, isNot(equals(workspaceCredentialFileNames)));
  });
}

Set<String> _quotedStringsInBlock(String source, String declaration, {required String open, required String close}) {
  final start = source.indexOf(declaration);
  expect(start, isNonNegative, reason: '$declaration was not found in the Agent rule source.');
  final openIndex = source.indexOf(open, start);
  final endIndex = source.indexOf(close, openIndex + open.length);
  expect(openIndex, isNonNegative);
  expect(endIndex, greaterThan(openIndex));
  final block = source.substring(openIndex + open.length, endIndex);
  return RegExp(r"'([^']*)'").allMatches(block).map((match) => match.group(1)!).toSet();
}

String _firstRawStringAfter(String source, String marker) {
  final start = source.indexOf(marker);
  expect(start, isNonNegative, reason: '$marker was not found in the Agent rule source.');
  final match = RegExp(r"r'([^']*)'").firstMatch(source.substring(start));
  expect(match, isNotNull);
  return match!.group(1)!;
}

Directory _findPackageRoot() {
  var directory = Directory.current;
  while (true) {
    if (File('${directory.path}/pubspec.yaml').existsSync() && Directory('${directory.path}/lib').existsSync()) {
      return directory;
    }
    final parent = directory.parent;
    if (parent.path == directory.path) {
      throw StateError('Could not locate the Client package root.');
    }
    directory = parent;
  }
}
