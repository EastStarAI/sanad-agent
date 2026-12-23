// Task 546 — the turn catalog and the connector mutation coordinator must use
// one MCP runtime manager. Two managers kept separate caches and OAuth refresh
// state, so revocation/deletion invalidation never reached the offering that
// serves model turns.

import 'dart:io';

import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

void main() {
  late Directory sanadHome;

  setUp(() async {
    await getIt.reset();
    SessionManager.resetForTesting();
    sanadHome = await Directory.systemTemp.createTemp('sanad-mcp-sharing-');
    setSanadHomeOverride(sanadHome.path);
    setSanadStateHomeOverride(sanadHome.path);
    setupDI();
  });

  tearDown(() async {
    await getIt.reset();
    SessionManager.resetForTesting();
    setSanadHomeOverride(null);
    setSanadStateHomeOverride(null);
    try {
      if (sanadHome.existsSync()) {
        await sanadHome.delete(recursive: true);
      }
    } catch (_) {}
  });

  test('runtime service and turn catalog share the MCP runtime manager', () {
    final workspaceRuntimeService = getIt<LocalWorkspaceRuntimeService>();
    final catalog = getIt<LocalRuntimeCatalog>();

    expect(
      catalog.mcpRuntimeManager,
      same(workspaceRuntimeService.mcpRuntimeManager),
    );
  });
}
