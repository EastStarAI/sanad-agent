import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/utils/workspace_path_utils.dart';

void main() {
  group('workspaceRelativePath', () {
    test('makes an absolute path inside the workspace relative', () {
      expect(workspaceRelativePath('/repo/lib/a.dart', '/repo'), 'lib/a.dart');
      expect(workspaceRelativePath('/repo/lib/a.dart', '/repo/'), 'lib/a.dart');
      expect(workspaceRelativePath(r'C:\repo\lib\a.dart', r'C:\repo'), r'lib\a.dart');
    });

    test('keeps a path outside the workspace unchanged, never rebasing a sibling prefix', () {
      expect(workspaceRelativePath('/etc/passwd', '/repo'), '/etc/passwd');
      expect(workspaceRelativePath('/repo2/a.dart', '/repo'), '/repo2/a.dart');
    });

    test('keeps an already relative path and passes through without a workspace', () {
      expect(workspaceRelativePath('lib/a.dart', '/repo'), 'lib/a.dart');
      expect(workspaceRelativePath('/repo/lib/a.dart', null), '/repo/lib/a.dart');
      expect(workspaceRelativePath('/repo/lib/a.dart', ''), '/repo/lib/a.dart');
    });

    test('names the workspace root itself', () {
      expect(workspaceRelativePath('/repo', '/repo'), '.');
    });
  });
}
