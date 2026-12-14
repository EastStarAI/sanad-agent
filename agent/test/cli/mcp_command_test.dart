import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/cli/runner/sanad_command_runner.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

/// `sanad mcp` reads the Home document the selected Home actually holds, and a
/// mistyped verb is a usage error rather than a quiet success.
void main() {
  useIsolatedSanadTestHome();

  late StringBuffer out;
  late StringBuffer err;

  setUp(() {
    out = StringBuffer();
    err = StringBuffer();
  });

  String documentPathIn(String home) => p.join(home, 'mcp_config.json');

  Future<int> run(List<String> args) =>
      SanadCommandRunner(stdoutSink: out, stderrSink: err).run(args);

  void seedDocument(String home) {
    File(documentPathIn(home)).writeAsStringSync('''
{
  "mcpServers": {
    "filesystem": {
      "transport": "stdio",
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"]
    },
    "docs-remote": {
      "transport": "streamableHttp",
      "url": "https://mcp.example.test/sse"
    }
  }
}
''');
  }

  group('sanad mcp list', () {
    test('names the Home document it read when no document exists', () async {
      expect(await run(['mcp', 'list']), 0);
      final printed = out.toString();
      expect(
        printed,
        contains('Document: ${documentPathIn(getSanadHome())} (not present)'),
      );
      expect(
        printed,
        contains('No MCP servers are configured in this document.'),
      );
      // The old notice named a directory that has never existed.
      expect(printed, isNot(contains('~/.sanad/mcp')));
    });

    test('lists the servers the Home document holds', () async {
      seedDocument(getSanadHome());

      expect(await run(['mcp', 'list']), 0);
      final printed = out.toString();
      expect(printed, contains('Document: ${documentPathIn(getSanadHome())}'));
      expect(printed, contains('filesystem'));
      expect(printed, contains('stdio'));
      expect(printed, contains('npx'));
      expect(printed, contains('docs-remote'));
      expect(printed, contains('streamableHttp'));
      expect(printed, contains('https://mcp.example.test/sse'));
      expect(printed, isNot(contains('No MCP servers are configured')));
    });

    test('reports the Home named by --home, not the default one', () async {
      final other = Directory.systemTemp.createTempSync('sanad-mcp-other-');
      addTearDown(() {
        if (other.existsSync()) other.deleteSync(recursive: true);
      });
      seedDocument(other.path);

      expect(await run(['mcp', 'list', '--home', other.path]), 0);
      final printed = out.toString();
      expect(printed, contains('Document: ${documentPathIn(other.path)}'));
      expect(printed, contains('docs-remote'));
      expect(printed, isNot(contains(documentPathIn(getSanadHome()))));
    });

    test('refuses to report a malformed document as empty', () async {
      File(documentPathIn(getSanadHome())).writeAsStringSync('{not json');

      expect(await run(['mcp', 'list']), 1);
      expect(err.toString(), contains('is not valid JSON'));
      expect(err.toString(), contains(documentPathIn(getSanadHome())));
      expect(out.toString(), isEmpty);
    });
  });

  group('sanad mcp unknown verb', () {
    test('exits 64 with the replacement command named', () async {
      expect(await run(['mcp', 'revoke', 'x']), 64);
      expect(
        err.toString(),
        contains('Unknown subcommand "revoke" for "sanad mcp".'),
      );
      expect(err.toString(), contains('Run "sanad mcp list"'));
      expect(out.toString(), isEmpty);
    });

    test(
      'keeps the bare family and --help as successful usage queries',
      () async {
        // `Command.printUsage` writes through `print`, not the runner's stdout
        // sink, so only the exit status is asserted here.
        expect(await run(['mcp']), 0);
        expect(err.toString(), isEmpty);

        err.clear();
        expect(await run(['mcp', '--help']), 0);
        expect(err.toString(), isEmpty);
      },
    );
  });
}
