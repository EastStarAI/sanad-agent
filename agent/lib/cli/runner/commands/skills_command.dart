import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../capabilities/skills/skill_install_service.dart';
import '../../../capabilities/skills/skill_registry.dart';
import '../../../capabilities/skills/skill_scanner.dart';
import '../../../capabilities/skills/skill_source.dart';
import '../../../core/constants.dart';
import '../../../interfaces/runtime/local_workspace_runtime_service.dart';
import '../../workspace/workspace_locator.dart';
import '../sanad_command.dart';

const int _usageExit = 64;

/// List, install, remove, and update Agent Skills available to the daemon.
class SkillsCommand extends SanadCommand {
  SkillsCommand({super.customAction}) {
    addSubcommand(
      SkillsListCommand(
        customAction: customAction != null ? (cmd) => customAction!(cmd) : null,
      ),
    );
    addSubcommand(
      SkillsAddCommand(
        customAction: customAction != null ? (cmd) => customAction!(cmd) : null,
      ),
    );
    addSubcommand(
      SkillsRemoveCommand(
        customAction: customAction != null ? (cmd) => customAction!(cmd) : null,
      ),
    );
    addSubcommand(
      SkillsUpdateCommand(
        customAction: customAction != null ? (cmd) => customAction!(cmd) : null,
      ),
    );
  }

  @override
  String get name => 'skills';

  @override
  String get description => 'List, install, remove, and update Agent Skills';

  @override
  String get invocation => 'sanad skills <list|add|remove|update> [options]';

  @override
  Future<int> execute() async {
    // `sanad skills` with no subcommand lists, which is what people expect.
    return listSkills(this, json: flagOf(this, 'json'));
  }
}

class SkillsListCommand extends SanadCommand {
  SkillsListCommand({super.customAction}) {
    addCommonOptions(argParser);
  }

  @override
  String get name => 'list';

  @override
  String get description =>
      'List installed skills, their origin, and precedence';

  @override
  Future<int> execute() async => listSkills(this, json: flagOf(this, 'json'));
}

class SkillsAddCommand extends SanadCommand {
  SkillsAddCommand({super.customAction}) {
    addCommonOptions(argParser);
    argParser
      ..addOption(
        'skill',
        help: 'Install only this skill when the source contains several',
        valueHelp: 'name',
      )
      ..addOption(
        'ref',
        help: 'Branch, tag, or commit for a GitHub source (default: HEAD)',
        valueHelp: 'ref',
      )
      ..addOption(
        'sub-path',
        aliases: const ['sub'],
        help: 'Sub-directory inside the source that holds the skills',
        valueHelp: 'path',
      )
      ..addMultiOption(
        'license-file',
        help:
            'Repository-root legal file to keep beside the installed skill '
            '(repeatable; requires a pinned commit --ref)',
        valueHelp: 'path',
      )
      ..addFlag(
        'force',
        negatable: false,
        help: 'Replace a skill that is already installed under the same name',
      )
      ..addFlag(
        'allow-flagged',
        negatable: false,
        help: 'Install a skill even if security screening flagged findings',
      );
  }

  @override
  String get name => 'add';

  @override
  String get description =>
      'Install skills from owner/repo, a GitHub URL, or a local directory';

  List<String> get _licenseFiles {
    final values = argResults?['license-file'];
    return values is List<String> ? values : const <String>[];
  }

  @override
  Future<int> execute() async {
    final args = argResults?.rest ?? const <String>[];
    if (args.isEmpty) {
      stderrSink.writeln(
        'Usage: sanad skills add <owner/repo | github-url | local-path> '
        '[--skill <name>] [--ref <ref>] [--sub-path <path>] '
        '[--license-file <path>] [--workspace <path>]',
      );
      return _usageExit;
    }

    final resolved = await _workspaceTarget(this);
    if (resolved.error != null) {
      stderrSink.writeln(resolved.error);
      return _usageExit;
    }
    final service = _serviceFor(this, workspace: resolved.path);
    try {
      final source = SkillSource.parse(
        args.first,
        ref: getOption('ref'),
        subPath: getOption('sub-path'),
      );
      final outcome = await service.install(
        source,
        skill: getOption('skill'),
        force: flagOf(this, 'force'),
        allowFlagged: flagOf(this, 'allow-flagged'),
        licenseFiles: _licenseFiles,
      );
      if (flagOf(this, 'json')) {
        stdoutSink.writeln(
          jsonEncode({
            'status': outcome.changed ? 'installed' : 'unchanged',
            'skill': outcome.name,
            'scope': outcome.scope.name,
            'path': outcome.path,
            'digest': outcome.digest,
          }),
        );
      } else {
        stdoutSink.writeln(
          '${outcome.changed ? 'Installed' : 'Unchanged'} ${outcome.name} '
          '(${outcome.scope.name}) → ${outcome.path}',
        );
        stdoutSink.writeln(
          'Available to the agent on the next turn; no daemon restart needed.',
        );
      }
      return 0;
    } on SkillSourceException catch (error) {
      stderrSink.writeln(error.message);
      return _usageExit;
    } on SkillScanException catch (error) {
      stderrSink.writeln(error.message);
      return 1;
    } on SkillInstallException catch (error) {
      stderrSink.writeln(error.message);
      return 1;
    } finally {
      service.close();
    }
  }
}

class SkillsRemoveCommand extends SanadCommand {
  SkillsRemoveCommand({super.customAction}) {
    addCommonOptions(argParser);
    argParser.addFlag(
      'force',
      negatable: false,
      help: 'Delete a skill that this command did not install',
    );
  }

  @override
  String get name => 'remove';

  @override
  String get description =>
      'Delete an installed skill and its provenance entry';

  @override
  Future<int> execute() async {
    final args = argResults?.rest ?? const <String>[];
    if (args.isEmpty) {
      stderrSink.writeln(
        'Usage: sanad skills remove <name> [--force] [--workspace <path>]',
      );
      return _usageExit;
    }

    final resolved = await _workspaceTarget(this);
    if (resolved.error != null) {
      stderrSink.writeln(resolved.error);
      return _usageExit;
    }
    final service = _serviceFor(this, workspace: resolved.path);
    try {
      service.remove(args.first, force: flagOf(this, 'force'));
      if (flagOf(this, 'json')) {
        stdoutSink.writeln(
          jsonEncode({'status': 'removed', 'skill': args.first}),
        );
      } else {
        stdoutSink.writeln('Removed ${args.first}.');
      }
      return 0;
    } on SkillInstallException catch (error) {
      stderrSink.writeln(error.message);
      return 1;
    } finally {
      service.close();
    }
  }
}

class SkillsUpdateCommand extends SanadCommand {
  SkillsUpdateCommand({super.customAction}) {
    addCommonOptions(argParser);
    argParser.addFlag(
      'force',
      negatable: false,
      help: 'Overwrite locally modified skills with remote versions',
    );
  }

  @override
  String get name => 'update';

  @override
  String get description =>
      'Re-fetch installed skills from the sources recorded at install time';

  @override
  Future<int> execute() async {
    final args = argResults?.rest ?? const <String>[];
    final resolved = await _workspaceTarget(this);
    if (resolved.error != null) {
      stderrSink.writeln(resolved.error);
      return _usageExit;
    }
    final service = _serviceFor(this, workspace: resolved.path);
    try {
      final outcomes = await service.update(
        name: args.isEmpty ? null : args.first,
        force: flagOf(this, 'force'),
      );
      if (flagOf(this, 'json')) {
        stdoutSink.writeln(
          jsonEncode({
            'skills': [
              for (final outcome in outcomes)
                {
                  'skill': outcome.name,
                  'status':
                      outcome.status == SkillInstallStatus.skippedLocalEdits
                      ? 'skippedLocalEdits'
                      : (outcome.changed ? 'updated' : 'unchanged'),
                  'path': outcome.path,
                  'digest': outcome.digest,
                },
            ],
          }),
        );
      } else {
        for (final outcome in outcomes) {
          if (outcome.status == SkillInstallStatus.skippedLocalEdits) {
            stdoutSink.writeln(
              'Skipped ${outcome.name} (local edits; re-run with --force)',
            );
          } else {
            stdoutSink.writeln(
              '${outcome.changed ? 'Updated' : 'Up to date'} ${outcome.name}',
            );
          }
        }
      }
      return 0;
    } on SkillSourceException catch (error) {
      stderrSink.writeln(error.message);
      return _usageExit;
    } on SkillInstallException catch (error) {
      stderrSink.writeln(error.message);
      return 1;
    } finally {
      service.close();
    }
  }
}

Future<int> listSkills(SanadCommand command, {required bool json}) async {
  final target = await _workspaceTarget(
    command,
    defaultToCurrentDirectory: true,
  );
  if (target.error != null) {
    command.stderrSink.writeln(target.error);
    return _usageExit;
  }
  final workspace = target.path!;
  final registry = SkillRegistry(environment: _environmentFor(command));
  final report = await registry.list(workspacePath: workspace);
  final installed = <String, InstalledSkillRecord>{};
  for (final root in _provenanceRoots(workspace)) {
    final service = SkillInstallService(
      skillsRoot: root,
      scope: SkillScope.user,
    );
    try {
      installed.addAll(service.readProvenance());
    } on SkillInstallException {
      // A corrupt provenance file must not hide the skills themselves.
    } finally {
      service.close();
    }
  }

  if (json) {
    command.stdoutSink.writeln(
      jsonEncode({
        'skills': [
          for (final entry in report.skills)
            {
              ...entry.toJson(),
              if (installed[entry.name] != null)
                'installed_from': installed[entry.name]!.source,
            },
        ],
      }),
    );
    return 0;
  }

  if (report.skills.isEmpty) {
    command.stdoutSink.writeln(
      'No skills found. Install one with: '
      'sanad skills add <owner/repo> --skill <name>',
    );
    return 0;
  }

  final rows = [
    ['NAME', 'SCOPE', 'STATUS', 'SOURCE'],
    for (final entry in report.skills)
      [
        entry.name,
        entry.origin.scope.name,
        entry.active ? 'active' : 'shadowed',
        installed[entry.name]?.source ?? entry.origin.rootKind.name,
      ],
  ];
  final widths = List<int>.generate(
    rows.first.length,
    (index) =>
        rows.map((row) => row[index].length).reduce((a, b) => a > b ? a : b),
  );
  command.stdoutSink.writeln('Skills (${report.skills.length}):');
  for (final row in rows) {
    command.stdoutSink.writeln(
      '  ${[for (var i = 0; i < row.length; i++) i == row.length - 1 ? row[i] : row[i].padRight(widths[i])].join('  ')}',
    );
  }
  return 0;
}

SkillInstallService _serviceFor(
  SanadCommand command, {
  required String? workspace,
}) {
  _environmentFor(command);
  if (workspace == null) {
    return SkillInstallService(
      skillsRoot: Directory(p.join(getSanadHome(), 'skills')),
      scope: SkillScope.user,
    );
  }
  return SkillInstallService(
    skillsRoot: Directory(p.join(workspace, '.sanad', 'skills')),
    scope: SkillScope.workspace,
  );
}

/// Resolves the shared `--workspace` option for a skills subcommand.
///
/// An existing directory wins. Otherwise the value is resolved as a registered
/// workspace ID or name through the same locator the other CLI commands use, so
/// `--workspace sanad-agent` and `--workspace /path/to/sanad-agent` are
/// equivalent. These commands run standalone and never open the daemon.
Future<({String? path, String? error})> _workspaceTarget(
  SanadCommand command, {
  bool defaultToCurrentDirectory = false,
}) async {
  final configured = command.getOption('workspace')?.trim();
  if (configured == null || configured.isEmpty) {
    return (
      path: defaultToCurrentDirectory ? Directory.current.path : null,
      error: null,
    );
  }

  final direct = Directory(configured);
  if (direct.existsSync()) return (path: direct.absolute.path, error: null);

  final match = await const WorkspaceLocator().resolveActiveWorkspace(
    explicitIdOrPath: configured,
  );
  final resolved = match?['path']?.toString();
  if (resolved != null && resolved.isNotEmpty) {
    return (path: Directory(resolved).absolute.path, error: null);
  }

  final known = await _registeredWorkspaceNames();
  return (
    path: null,
    error:
        'No workspace matched "$configured".\n'
        'Pass an existing directory or a registered workspace name'
        '${known.isEmpty ? '' : ' ($known)'} to --workspace, or omit it to use '
        'the Sanad Home.',
  );
}

/// Names of registered workspaces, used only to make a failure actionable.
Future<String> _registeredWorkspaceNames() async {
  try {
    final workspaces = await LocalWorkspaceRuntimeService().listWorkspaces();
    final names =
        workspaces
            .map((workspace) => workspace['name']?.toString())
            .whereType<String>()
            .where((name) => name.isNotEmpty)
            .toList()
          ..sort();
    return names.take(8).join(', ');
  } catch (_) {
    return '';
  }
}

List<Directory> _provenanceRoots(String workspace) => [
  Directory(p.join(getSanadHome(), 'skills')),
  Directory(p.join(workspace, '.sanad', 'skills')),
];

/// Applies `--home` before any path is resolved, then mirrors the platform
/// environment so the registry scans the same roots the daemon would.
Map<String, String> _environmentFor(SanadCommand command) {
  final home = normalizeSanadHomeOption(command.getOption('home'));
  if (home != null) selectSanadHome(home);
  final environment = Map<String, String>.from(Platform.environment);
  environment['SANAD_HOME'] = getSanadHome();
  return environment;
}

bool flagOf(SanadCommand command, String name) {
  final results = command.argResults;
  if (results != null &&
      results.options.contains(name) &&
      results.wasParsed(name)) {
    return (results[name] as bool?) ?? false;
  }
  final globals = command.globalResults;
  if (globals != null &&
      globals.options.contains(name) &&
      globals.wasParsed(name)) {
    return (globals[name] as bool?) ?? false;
  }
  return false;
}
