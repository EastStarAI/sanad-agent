import 'dart:io';

import 'package:test/test.dart';

/// The installers must clear both files that represent a packaged-runtime
/// failure on a successful install: the one-line cause marker and its bounded
/// detail sidecar. A stale marker would keep dictation reporting
/// `native_runtime_install_failed` even after a verified runtime is installed.
void main() {
  test('installers clear the runtime failure marker and detail on success', () {
    final posix = File('../scripts/install.sh').readAsStringSync();
    expect(posix, contains('RUNTIME_FAILURE_DETAIL="\$RUNTIME_FAILURE_MARKER.detail"'));
    expect(
      posix,
      contains('rm -f "\$RUNTIME_FAILURE_MARKER" "\$RUNTIME_FAILURE_DETAIL"'),
    );

    final windows = File('../scripts/install.ps1').readAsStringSync();
    expect(
      windows,
      contains('\$RuntimeFailureDetail = "\$RuntimeFailureMarker.detail"'),
    );
    final commitIndex = windows.indexOf('# Commit: every later step succeeded');
    expect(commitIndex, greaterThan(-1));
    final commitBlock = windows.substring(commitIndex);
    expect(commitBlock, contains(r'if ($RuntimeInstalled) {'));
    expect(
      commitBlock,
      contains(
        r'Remove-Item -LiteralPath $RuntimeFailureMarker -Force '
        r'-ErrorAction SilentlyContinue',
      ),
    );
    expect(
      commitBlock,
      contains(
        r'Remove-Item -LiteralPath $RuntimeFailureDetail -Force '
        r'-ErrorAction SilentlyContinue',
      ),
    );
  });
}
