import 'dart:io';
import 'package:sanad_agent/core/auth/secret_vault.dart';
import 'package:sanad_agent/cli/client/local_gateway_cli_client.dart';
import 'package:sanad_agent/capabilities/skills/bundled_skill_manager.dart';
import 'package:sanad_agent/cli/runner/sanad_command_runner.dart';
import 'package:sanad_agent/core/hot_restart_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/setup/env_template.dart';
import 'package:sanad_agent/core/sanad_home/sanad_home_bootstrap.dart';
import 'package:sanad_agent/core/sanad_home/test_runtime_isolation.dart';
import 'daemon.dart' as daemon;
import 'setup.dart' as setup;
import 'login.dart' as login_cmd;
import 'service.dart' as service_cmd;

final String version = loadAgentVersion();

void main(List<String> arguments) async {
  markSessionProbeProcessEntry();
  if (_handleEarlyHelpOrInvalidArguments(arguments)) return;
  // Version and usage queries are pure: they answer before the Sanad Home is
  // prepared, so a Client probe never initializes or writes to a Home.
  if (SanadCommandRunner.isPureQuery(arguments)) {
    await _executeCommand(arguments);
    return;
  }

  // G0: select the Home before anything can resolve one. Bootstrap, the vault
  // (whose open migrates and deletes legacy secret files), the bundled-skill
  // sync, `.env` seeding and the supervisor parent all resolve the active Home
  // and must never fall back to `SANAD_HOME`/`~/.sanad` when `--home` names
  // another. An unparseable command line only yields a usage error, so it
  // touches no Home at all.
  final selection = SanadCommandRunner.selectedHome(arguments);
  if (!selection.parsed) {
    await _executeCommand(arguments);
    return;
  }
  if (selection.home != null) selectSanadHome(selection.home!);
  // The E2E runtime must run on temporary roots only; refuse before any Home
  // access rather than bootstrapping the real default Home.
  try {
    requireSanadE2eTestIsolation();
  } on StateError catch (error) {
    stderr.writeln('Error: ${error.message}');
    exit(78);
  }

  // A supervised daemon parent must remain a lightweight process owner. Its
  // child prepares the secure Home roots before any daemon dependency is
  // composed, avoiding duplicate full-tree work on every source start.
  final isChild = arguments.contains('--child-process');
  if (shouldDeferSanadHomeBootstrapToChild(arguments: arguments)) {
    await HotRestartManager.run(arguments);
    return;
  }

  // SEC-02: prepare the owner-only roots before configuration access. Files
  // are secured individually by their read/write owners; startup never walks
  // the complete Home tree.
  await SanadHomeBootstrap.prepareAll();
  // Plan 83: CLI commands read and write secrets through the Agent vault, and a
  // command that can touch a secret must open it before dispatch. The vault is
  // the OS credential vault, so opening it on behalf of a command that has no
  // secrets (a gateway command such as `session list`) would only expose that
  // process to an OS authorization dialog it has no reason to show. Those
  // commands therefore never open it, and a process that skips the vault can
  // never write a secret to a plaintext fallback. `run` is one of them: it
  // selects its runtime first, a gateway run reads no secret, and the
  // in-process runtime opens the vault itself when it needs a provider key
  // (which also clears the skip flag). `vault` is another: the one interactive
  // grant opens the vault itself, after it has validated its arguments, so
  // asking for help never starts a dialog.
  //
  // A daemon dispatch opens nothing at all. The daemon owns its own open, it
  // performs it without waiting, and it never starts an OS authorization
  // dialog; opening the vault here would query the vault in a process whose
  // only job is to hand the daemon its Home.
  final dispatchesToDaemon = SanadCommandRunner.dispatchesToDaemon(arguments);
  final vaultRequired = SanadCommandRunner.entryOpensSecretVault(arguments);
  // A process may only start a Keychain dialog when a person is present to
  // answer it. A CLI is classified from explicit evidence (machine-output flags,
  // a supervised child, a closed pipe, or a spawner's declaration) instead of
  // guessing; a daemon entry point never prompts at all.
  SecretVaultPolicy.apply(
    dispatchesToDaemon
        ? SecretVaultPolicy.daemonEntryDecision
        : detectSecretVaultInteraction(arguments),
    vaultSkipped: !vaultRequired,
  );
  if (vaultRequired) {
    await SecretVaults.open();
  }
  final machineOutput =
      arguments.contains('--json') ||
      arguments.contains('--quiet') ||
      arguments.contains('-q');
  try {
    final result = BundledSkillManager().reconcileSync();
    final newerGeneration = result.newerGeneration;
    if (newerGeneration != null) {
      final message =
          'Bundled skills left unchanged: bundle generation $newerGeneration '
          'was written by a newer Sanad.';
      (machineOutput ? stderr : stdout).writeln(message);
    } else if (!result.fastPath &&
        (result.installed + result.updated + result.removed) > 0) {
      final message =
          'Bundled skills synchronized: '
          '${result.installed} installed, ${result.updated} updated, '
          '${result.removed} removed.';
      (machineOutput ? stderr : stdout).writeln(message);
    }
  } catch (_) {
    stderr.writeln(
      'Warning: Bundled skills could not be synchronized; startup will continue.',
    );
  }
  if (!SanadHomeBootstrap.identity().fileExists('.env')) {
    try {
      await SanadHomeBootstrap.identity().writeConfigText(
        '.env',
        defaultEnvContent,
      );
    } catch (e) {
      stderr.writeln(
        'Warning: Failed to automatically initialize .env file: $e',
      );
    }
  }

  final cleanArgs = isChild
      ? (List<String>.from(arguments)..remove('--child-process'))
      : arguments;

  await _executeCommand(cleanArgs);
}

bool _handleEarlyHelpOrInvalidArguments(List<String> arguments) {
  if (SanadCommandRunner.handleEarlyDaemonHelpOrInvalidArguments(arguments)) {
    return true;
  }
  if (arguments.isNotEmpty && arguments.first.toLowerCase() == 'service') {
    final remaining = arguments.sublist(1);
    if (remaining.isEmpty ||
        const {
          'help',
          '-h',
          '--help',
        }.contains(remaining.first.toLowerCase())) {
      service_cmd.main(remaining);
      return true;
    }
  }
  return false;
}

Future<void> _executeCommand(List<String> arguments) async {
  final runner = SanadCommandRunner(
    onDaemon: (args) async {
      await daemon.main(args);
      return 0;
    },
    onService: service_cmd.main,
    onSetup: (args) async {
      await setup.main(args);
      return 0;
    },
    onLogin: (args) async {
      await login_cmd.main(args);
      return 0;
    },
    onLogout: () async {
      await login_cmd.runLogout();
      return 0;
    },
    onRestart: () => service_cmd.main(['restart']),
  );

  final isDaemon = arguments.contains('daemon');
  final result = await runner.run(arguments);
  if (result != 0 && exitCode == 0) {
    exitCode = result;
  }
  if (result != 0 || !isDaemon) {
    exit(result);
  }
}
