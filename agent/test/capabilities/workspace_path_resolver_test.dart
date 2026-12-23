import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/runtime/workspace_path_resolver.dart';
import 'package:test/test.dart';

void main() {
  group('WorkspacePathResolver external authorization', () {
    late Directory tempDir;
    late Directory workspaceDir;
    late Directory externalDir;
    const resolver = WorkspacePathResolver();

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('workspace-path-test-');
      workspaceDir = Directory(p.join(tempDir.path, 'workspace'))
        ..createSync(recursive: true);
      externalDir = Directory(p.join(tempDir.path, 'external'))
        ..createSync(recursive: true);
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('classifies traversal and absolute paths after canonicalization', () {
      final externalFile = File(p.join(externalDir.path, 'outside.txt'))
        ..writeAsStringSync('outside');
      final traversed = resolver.classifyExistingPath(
        workspaceRoot: workspaceDir.path,
        inputPath: p.join('..', 'external', 'outside.txt'),
      );
      final absolute = resolver.classifyExistingPath(
        workspaceRoot: workspaceDir.path,
        inputPath: externalFile.path,
      );

      expect(traversed.isExternal, isTrue);
      expect(traversed.resolvedPath, externalFile.resolveSymbolicLinksSync());
      expect(absolute.resolvedPath, traversed.resolvedPath);
      expect(
        () => resolver.resolveExistingPath(
          workspaceRoot: workspaceDir.path,
          inputPath: externalFile.path,
        ),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('allows only the authorized external root and its descendants', () {
      final child = File(p.join(externalDir.path, 'child.txt'))
        ..writeAsStringSync('child');
      final sibling = File(p.join(tempDir.path, 'sibling.txt'))
        ..writeAsStringSync('sibling');

      expect(
        resolver.resolveExistingPath(
          workspaceRoot: workspaceDir.path,
          inputPath: child.path,
          authorizedExternalRoot: externalDir.path,
        ),
        child.resolveSymbolicLinksSync(),
      );
      expect(
        () => resolver.resolveExistingPath(
          workspaceRoot: workspaceDir.path,
          inputPath: sibling.path,
          authorizedExternalRoot: externalDir.path,
        ),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('classifies a workspace symlink by its external target', () {
      final target = File(p.join(externalDir.path, 'target.txt'))
        ..writeAsStringSync('target');
      final link = Link(p.join(workspaceDir.path, 'linked.txt'))
        ..createSync(target.path);

      final resolution = resolver.classifyExistingPath(
        workspaceRoot: workspaceDir.path,
        inputPath: link.path,
      );

      expect(resolution.isExternal, isTrue);
      expect(resolution.resolvedPath, target.resolveSymbolicLinksSync());
    });

    test(
      'canonicalizes an external missing write target through its ancestor',
      () {
        final target = p.join(externalDir.path, 'nested', 'new.txt');
        final resolution = resolver.classifyPathAllowMissing(
          workspaceRoot: workspaceDir.path,
          inputPath: target,
        );

        expect(resolution.isExternal, isTrue);
        expect(
          resolution.resolvedPath,
          p.join(externalDir.resolveSymbolicLinksSync(), 'nested', 'new.txt'),
        );
        expect(
          resolver.resolvePathAllowMissing(
            workspaceRoot: workspaceDir.path,
            inputPath: target,
            authorizedExternalRoot: resolution.resolvedPath,
          ),
          resolution.resolvedPath,
        );
      },
    );
  });

  group('WorkspacePathResolver workspace identity', () {
    late Directory tempDir;
    late Directory realWorkspace;
    late Link alias;
    late File file;
    const resolver = WorkspacePathResolver();

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('workspace-identity-test-');
      realWorkspace = Directory(p.join(tempDir.path, 'real-workspace'))
        ..createSync();
      Directory(p.join(realWorkspace.path, 'lib')).createSync();
      file = File(p.join(realWorkspace.path, 'lib', 'a.dart'))
        ..writeAsStringSync('a');
      alias = Link(p.join(tempDir.path, 'alias-workspace'))
        ..createSync(realWorkspace.path);
    });

    tearDown(() async {
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    test('the registered alias and the canonical path name one file', () {
      final canonical = file.resolveSymbolicLinksSync();
      final fromAlias = resolver.workspaceRelativeToolPath(
        workspaceRoot: alias.path,
        inputPath: p.join(alias.path, 'lib', 'a.dart'),
      );
      final fromCanonical = resolver.workspaceRelativeToolPath(
        workspaceRoot: alias.path,
        inputPath: canonical,
      );

      expect(fromAlias, p.join('lib', 'a.dart'));
      expect(fromCanonical, fromAlias);
    });

    test('a path outside the workspace has no workspace identity', () {
      final outside = File(p.join(tempDir.path, 'outside.txt'))
        ..writeAsStringSync('x');

      expect(
        resolver.workspaceRelativeToolPath(
          workspaceRoot: alias.path,
          inputPath: outside.path,
        ),
        isNull,
      );
    });

    test('a case variant resolves on a case-insensitive volume', () {
      final variant = p.join(alias.path, 'LIB', 'A.DART');
      if (!File(variant).existsSync()) return;

      expect(
        resolver.workspaceRelativeToolPath(
          workspaceRoot: alias.path,
          inputPath: variant,
        ),
        p.join('lib', 'a.dart'),
      );
    });

    test('separators follow the path context, never a global fold', () {
      final windows = p.Context(style: p.Style.windows);

      expect(
        WorkspacePathResolver.relativeIdentity(
          root: r'C:\repo',
          target: 'C:/repo/lib/a.dart',
          context: windows,
        ),
        r'lib\a.dart',
      );
      // POSIX keeps a backslash in the file name and stays case-sensitive.
      expect(
        WorkspacePathResolver.relativeIdentity(
          root: '/repo',
          target: '/repo/lib\\a.dart',
        ),
        'lib\\a.dart',
      );
      expect(
        WorkspacePathResolver.relativeIdentity(
          root: '/repo',
          target: '/REPO/a.dart',
        ),
        isNull,
      );
    });
  });
}
