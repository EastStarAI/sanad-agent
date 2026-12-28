import 'dart:io';

import 'windows_shell_wrapper.dart';

/// Host launch details shared by model-requested shell execution and hooks:
/// fresh process group where supported, per-platform shell, and temporary
/// Windows wrapper files.
class ShellCommandLaunch {
  const ShellCommandLaunch({
    required this.executable,
    required this.arguments,
    required this.cleanupDirectory,
    required this.startGate,
    required this.usesProcessGroup,
  });

  final String executable;
  final List<String> arguments;
  final Directory? cleanupDirectory;
  final File? startGate;
  final bool usesProcessGroup;
}

Future<ShellCommandLaunch> buildShellCommandLaunch(String command) async {
  if (Platform.isWindows) {
    final directory = await Directory.systemTemp.createTemp('sanad-shell-');
    // cmd.exe decodes the command text with the console code page, so the
    // UTF-8 command is kept in its own payload file that the ASCII wrapper
    // hands over after it switched cmd to UTF-8.
    final files = await writeWindowsShellFiles(
      directoryPath: directory.path,
      command: command,
    );
    return ShellCommandLaunch(
      executable: Platform.environment['COMSPEC'] ?? 'cmd.exe',
      arguments: ['/d', '/q', '/c', files.wrapper.path],
      cleanupDirectory: directory,
      startGate: files.startGate,
      usesProcessGroup: false,
    );
  }
  if (Platform.isLinux) {
    return ShellCommandLaunch(
      executable: 'setsid',
      arguments: ['sh', '-c', command],
      cleanupDirectory: null,
      startGate: null,
      usesProcessGroup: true,
    );
  }
  if (Platform.isMacOS) {
    return ShellCommandLaunch(
      executable: 'perl',
      arguments: [
        '-e',
        r'setpgrp(0,0); exec @ARGV',
        '--',
        'sh',
        '-c',
        command,
      ],
      cleanupDirectory: null,
      startGate: null,
      usesProcessGroup: true,
    );
  }
  return ShellCommandLaunch(
    executable: 'sh',
    arguments: ['-c', command],
    cleanupDirectory: null,
    startGate: null,
    usesProcessGroup: false,
  );
}
