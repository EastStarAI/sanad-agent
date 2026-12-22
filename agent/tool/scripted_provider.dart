/// Local OpenAI-compatible scripted provider for compaction acceptance.
///
/// Every request is logged to `--log` as one line
/// `<seq> <kind> messages=<n> latest=<first 160 chars of the latest user text>`.
/// The latest user text selects the behaviour:
///
/// - a summary pass ([summaryMarker]) is held until `<log>.summary-release`
///   exists when the fixture started with `--hold-summary`; `<log>.summary-ready`
///   is written while it is held;
/// - [overflowMarker] forces an HTTP 400 context overflow;
/// - [rateLimitMarker] forces an HTTP 429 with `Retry-After`;
/// - anything else is answered with [ordinaryAnswer].
///
/// Start: `cd agent && fvm dart run tool/scripted_provider.dart
/// --port 58999 --log /tmp/compaction-fixture.jsonl`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const String summaryMarker = 'The JSON schema version is 1';
const String overflowMarker = '__SANAD_E2E_OVERFLOW__';
const String rateLimitMarker = '__SANAD_E2E_RATE_LIMIT__';
const String ordinaryAnswer = 'scripted-answer';

class ScriptedProviderFixture {
  ScriptedProviderFixture._(this._server, this.logPath, this.holdSummary);

  final HttpServer _server;
  final String logPath;
  final bool holdSummary;
  int _seq = 0;

  static Future<ScriptedProviderFixture> start({
    String? logPath,
    int port = 0,
    bool holdSummary = false,
  }) async {
    final path = logPath ??
        '${(await Directory.systemTemp.createTemp('sanad-scripted-provider-')).path}/requests.jsonl';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    // A fresh fixture starts a fresh record: stale request lines or markers
    // from an earlier run must never leak into this one's assertions.
    for (final file in [
      File(path),
      File('$path.summary-ready'),
      File('$path.summary-release'),
    ]) {
      if (file.existsSync()) file.deleteSync();
    }
    final fixture = ScriptedProviderFixture._(server, path, holdSummary);
    server.listen(fixture._handle);
    return fixture;
  }

  int get port => _server.port;

  /// The base URL a Test Home provider instance stores.
  String get baseUrl => 'http://127.0.0.1:$port/v1';

  String get summaryReadyPath => '$logPath.summary-ready';
  String get summaryReleasePath => '$logPath.summary-release';

  List<String> get requests => File(logPath).existsSync()
      ? File(logPath).readAsLinesSync().where((line) => line.isNotEmpty).toList()
      : const [];

  Future<void> waitForSummaryHold({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!File(summaryReadyPath).existsSync()) {
      if (DateTime.now().isAfter(deadline)) {
        throw TimeoutException('the summary pass was not held', timeout);
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// Waits until a logged request line contains [needle].
  Future<String> waitForRequest(
    String needle, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      for (final line in requests) {
        if (line.contains(needle)) return line;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw TimeoutException('no request line containing $needle', timeout);
  }

  /// Lets the held summary pass finish late.
  void releaseSummary() =>
      File(summaryReleasePath).writeAsStringSync('release');

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    try {
      if (request.method == 'GET') {
        await _json(request, {
          'object': 'list',
          'data': [
            {'id': 'scripted-model', 'object': 'model'},
          ],
        });
        return;
      }
      final body =
          jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
      final messages = (body['messages'] as List? ?? const []).cast<Map>();
      final latest =
          messages
              .lastWhere(
                (message) => message['role'] == 'user',
                orElse: () => const {},
              )['content']
              ?.toString() ??
          '';
      final summary = latest.contains(summaryMarker);
      final kind = summary
          ? 'summary'
          : latest.contains(overflowMarker)
          ? 'overflow'
          : latest.contains(rateLimitMarker)
          ? 'rate_limit'
          : 'ordinary';
      _record(kind, latest, messages.length);
      if (kind != 'ordinary' && kind != 'summary') {
        await _fail(request, kind);
        return;
      }
      if (summary && holdSummary) {
        File(summaryReadyPath).writeAsStringSync('ready');
        while (!File(summaryReleasePath).existsSync()) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        _record('released', '', 0);
      }
      await _answer(
        request,
        summary
            ? jsonEncode({
                'schemaVersion': 1,
                'currentGoal': 'Complete the scripted acceptance run',
                'latestUserRequest': latest,
                'activeState': 'Continue from the current checkpoint',
                'criticalContext': 'Scripted provider fixture',
                'remainingWork': 'Finish the held summary',
              })
            : ordinaryAnswer,
      );
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {}
    }
  }

  void _record(String kind, String latest, int messages) {
    final tail = latest.length > 160 ? latest.substring(0, 160) : latest;
    File(logPath).writeAsStringSync(
      '${++_seq} $kind messages=$messages latest=$tail\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  Future<void> _fail(HttpRequest request, String kind) {
    final limited = kind == 'rate_limit';
    request.response.statusCode = limited ? 429 : 400;
    if (limited) request.response.headers.set('Retry-After', '30');
    return _json(request, {
      'error': {
        'type': kind,
        'code': limited ? 'rate_limit' : 'context_length_exceeded',
        'message': limited ? 'scripted rate limit' : 'context length exceeded',
      },
    });
  }

  Future<void> _json(HttpRequest request, Map<String, dynamic> body) async {
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
    await request.response.close();
  }

  Future<void> _answer(HttpRequest request, String content) async {
    request.response.headers.contentType = ContentType('text', 'event-stream');
    Map<String, dynamic> chunk(Map<String, dynamic> delta, String? finish) => {
      'id': 'chatcmpl-scripted',
      'object': 'chat.completion.chunk',
      'model': 'scripted-model',
      'choices': [
        {'index': 0, 'delta': delta, 'finish_reason': finish},
      ],
    };
    for (final data in [
      chunk({'role': 'assistant'}, null),
      chunk({'content': content}, null),
      chunk(<String, dynamic>{}, 'stop'),
    ]) {
      request.response.write('data: ${jsonEncode(data)}\n\n');
    }
    request.response.write('data: [DONE]\n\n');
    await request.response.close();
  }
}

Future<void> main(List<String> args) async {
  String? argument(String name) {
    final index = args.indexOf(name);
    return index < 0 || index + 1 >= args.length ? null : args[index + 1];
  }

  final fixture = await ScriptedProviderFixture.start(
    port: int.tryParse(argument('--port') ?? '') ?? 58999,
    logPath: argument('--log'),
    holdSummary: args.contains('--hold-summary'),
  );
  stdout.writeln(
    'scripted provider: ${fixture.baseUrl} '
    '(log ${fixture.logPath}, release ${fixture.summaryReleasePath})',
  );
}
