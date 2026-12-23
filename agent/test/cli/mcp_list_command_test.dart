import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/mcp/workspace_settings_home.dart';
import 'package:sanad_agent/cli/runner/sanad_command_runner.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

/// `sanad mcp list` reports the servers the selected Home configures.
///
/// The command used to print one fixed line — "no external MCP servers" — with
/// a path no Home uses. These cases hold it to the Home's own document.
void main() {
  useIsolatedSanadTestHome();

  late StringBuffer out;
  late StringBuffer err;
  late Directory otherHome;

  setUp(() {
    out = StringBuffer();
    err = StringBuffer();
    otherHome = Directory(
      Directory.systemTemp
          .createTempSync('sanad-mcp-list-home-')
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() {
    if (otherHome.existsSync()) otherHome.deleteSync(recursive: true);
  });

  Future<int> runAll(List<String> args) =>
      SanadCommandRunner(stdoutSink: out, stderrSink: err).run(args);

  Future<int> run(List<String> args) => runAll(['mcp', 'list', ...args]);

  String documentPathOf(String home) =>
      p.join(home, WorkspaceSettingsHome.connectorDocumentName);

  Future<void> seed(String home, List<McpServerConfig> servers) async {
    final store = SanadSettingsStore(homeDirectoryPath: home);
    await store.saveUserMcpConfigDocument(
      store.encodeMcpServersDocument(servers),
    );
  }

  test('an empty Home is reported as empty, with its own path', () async {
    final home = getSanadHome();

    expect(await run(const []), 0);

    final output = out.toString();
    expect(output, contains(documentPathOf(home)));
    expect(output, contains('No MCP servers are configured in this document.'));
    // The previous copy named a folder this Agent never writes.
    expect(output, isNot(contains('~/.sanad/mcp')));
    expect(err.toString(), isEmpty);
  });

  test('lists the servers of the selected Home document', () async {
    final home = getSanadHome();
    await seed(home, [
      McpServerConfig(
        name: 'demo-http',
        serverUrl: 'https://example.test/mcp',
        transport: McpTransportType.streamableHttp,
      ),
      McpServerConfig(
        name: 'demo-stdio',
        command: 'npx demo-server',
        transport: McpTransportType.stdio,
        enabled: false,
      ),
    ]);

    expect(await run(const []), 0);

    final output = out.toString();
    expect(output, contains(documentPathOf(home)));
    expect(output, isNot(contains('No MCP servers are configured')));
    // The listing is a NAME/TRANSPORT/TARGET table: enablement is
    // configuration, not a column, and the target is the endpoint or command.
    expect(output, contains('NAME'));
    expect(output, contains('TRANSPORT'));
    expect(output, contains('TARGET'));
    expect(output, contains('demo-http'));
    expect(output, contains('streamableHttp'));
    expect(output, contains('https://example.test/mcp'));
    expect(output, contains('demo-stdio'));
    expect(output, contains('stdio'));
    expect(output, contains('npx demo-server'));
  });

  test('follows --home instead of the default Home', () async {
    await seed(otherHome.path, [
      McpServerConfig(
        name: 'other-home-server',
        serverUrl: 'https://other.test/mcp',
        transport: McpTransportType.sse,
      ),
    ]);

    expect(
      await runAll(['--home', otherHome.path, 'mcp', 'list']),
      0,
      reason: err.toString(),
    );

    final output = out.toString();
    expect(output, contains(documentPathOf(otherHome.path)));
    expect(output, contains('other-home-server'));
    expect(output, contains('https://other.test/mcp'));
    // The default Home stays untouched and is never reported for this Home.
    expect(output, isNot(contains(getSanadHome())));
  });

  test('an unreadable document is a failure, not an empty list', () async {
    final home = getSanadHome();
    final document = File(documentPathOf(home))
      ..parent.createSync(recursive: true);
    document.writeAsStringSync('{ not json');

    expect(await run(const []), 1);

    expect(out.toString(), isNot(contains('No MCP servers are configured')));
    expect(err.toString(), contains('is not valid JSON'));
    expect(err.toString(), contains(documentPathOf(home)));
  });
}
