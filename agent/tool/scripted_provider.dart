/// Local OpenAI-compatible scripted provider for compaction acceptance.
///
/// Each request logs one line `<seq> <kind> messages=<n> [<needle>=<count>]`;
/// `--count a,b` counts those markers over the whole request body, so a
/// summary can be proven to exclude one without logging any text. The latest
/// user text picks the behaviour: a summary pass is held until the release
/// file exists when started with `--hold-summary`, and refused with an HTTP
/// 429 while the rate-limit file exists (`--rate-limit-summary` creates it,
/// deleting it lets summaries through); [overflowMarker] forces an HTTP 400
/// overflow; [rateLimitMarker] forces an HTTP 429; anything else gets
/// [ordinaryAnswer]. A user message containing [toolCallMarker] answers with
/// one OpenAI tool call ([twoToolCallsMarker] answers with two), choosing the
/// request's `mcp__*` connector tool first and otherwise its first tool, unless
/// `--tool` overrides the name; the call's arguments are `--tool-args` JSON
/// (default `{}`). Once the current marked turn already has a scripted tool call
/// or a `tool` result — even when a system note follows it — the fixture returns
/// [ordinaryAnswer], so the loop terminates. The answer follows the request's
/// `stream` flag: a JSON completion for `stream: false` (the compaction summary
/// pass) and SSE chunks otherwise.
/// A start truncates the log and clears both control files. SIGTERM, SIGINT and
/// [ScriptedProviderFixture.stop] end held requests at once; a two-hour life
/// ends a forgotten one and calls `onStop` (the CLI prints `stopped: <reason>`
/// to stdout), so a fixture never disappears silently. Start: `cd agent &&
/// fvm dart run tool/scripted_provider.dart --port 58999 --log
/// /tmp/compaction-fixture.jsonl --hold-summary --count STEER_,FIFO_`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const String summaryMarker = 'The JSON schema version is 1';
const String overflowMarker = '__SANAD_E2E_OVERFLOW__';
const String rateLimitMarker = '__SANAD_E2E_RATE_LIMIT__';
const String ordinaryAnswer = 'scripted-answer';
const String toolCallMarker = '__SANAD_E2E_TOOL_CALL__';
const String twoToolCallsMarker = '__SANAD_E2E_TOOL_CALLS_2__';
const String summaryRateLimitSuffix = '.summary-rate-limit';

String _formatLife(Duration duration) {
  if (duration.inHours >= 1) return '${duration.inHours}h';
  if (duration.inMinutes >= 1) return '${duration.inMinutes}m';
  if (duration.inSeconds >= 1) return '${duration.inSeconds}s';
  return '${duration.inMilliseconds}ms';
}

/// The scripted summary body: every key the strict parser allows.
///
/// [CompactionSummaryParser.parse] rejects a missing key as a schema mismatch,
/// so a partial body is an invalid_response, never a usable checkpoint.
const Map<String, dynamic> summaryBody = {
  'schemaVersion': 1,
  'currentGoal': 'Complete the scripted acceptance run',
  'latestUserRequest': 'scripted summary',
  'successCriteria': 'Each acceptance row records its expected request',
  'constraints': 'Local loopback provider only',
  'completedWork': 'Scripted provider fixture serves the acceptance run',
  'activeState': 'Continue from the current checkpoint',
  'criticalContext': 'Scripted provider fixture',
  'decisions': 'Hold summary passes until the release file exists',
  'blockers': 'none',
  'filesAndPaths': 'agent/tool/scripted_provider.dart',
  'pendingAsks': 'none',
  'remainingWork': 'Finish the held summary',
};

class ScriptedProviderFixture {
  ScriptedProviderFixture._(this._server, this._log);

  final HttpServer _server;
  final String _log;
  late bool _hold;
  late List<String> _counts;
  late String? _toolName;
  late Map<String, dynamic> _toolArguments;
  late void Function(String reason)? _onStop;
  final Set<Completer<void>> _held = {};
  late final Timer _maxLife;
  int _seq = 0;
  bool _stopped = false;
  String? _stopReason;

  static Future<ScriptedProviderFixture> start({
    String? logPath,
    int port = 0,
    bool holdSummary = false,
    bool rateLimitSummary = false,
    List<String> countNeedles = const [],
    String? toolName,
    Map<String, dynamic> toolArguments = const {},
    Duration maxLife = const Duration(hours: 2),
    void Function(String reason)? onStop,
  }) async {
    final path =
        logPath ??
        '${(await Directory.systemTemp.createTemp('sanad-scripted-provider-')).path}/requests.jsonl';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    for (final file in [
      File(path),
      File('$path.summary-release'),
      File('$path$summaryRateLimitSuffix'),
    ]) {
      if (file.existsSync()) file.deleteSync();
    }
    final fixture = ScriptedProviderFixture._(server, path)
      .._hold = holdSummary
      .._counts = countNeedles
      .._toolName = toolName
      .._toolArguments = toolArguments
      .._onStop = onStop;
    if (rateLimitSummary) fixture.summaryRateLimitFile.createSync();
    fixture._maxLife = Timer(maxLife, () {
      unawaited(fixture.stop(reason: 'max-life after ${_formatLife(maxLife)}'));
    });
    server.listen(fixture._handle);
    return fixture;
  }

  String get baseUrl => 'http://127.0.0.1:${_server.port}/v1';

  /// Why the fixture stopped, or null while it still serves.
  String? get stopReason => _stopReason;

  bool get stopped => _stopped;

  String get summaryReleasePath => '$_log.summary-release';

  /// While this file exists, every summary pass is refused with an HTTP 429.
  File get summaryRateLimitFile => File('$_log$summaryRateLimitSuffix');

  List<String> get requests => File(_log).existsSync()
      ? File(_log).readAsLinesSync().where((line) => line.isNotEmpty).toList()
      : const [];

  /// Waits until the [occurrence]-th logged request line contains [needle].
  Future<String> waitForRequest(String needle, {int occurrence = 1}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (DateTime.now().isBefore(deadline)) {
      final matches = requests.where((line) => line.contains(needle)).toList();
      if (matches.length >= occurrence) return matches[occurrence - 1];
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw TimeoutException('no request line $occurrence containing $needle');
  }

  /// Lets a held summary pass finish late.
  void releaseSummary() {
    File(summaryReleasePath).writeAsStringSync('release');
    _releaseHeld();
  }

  Future<void> stop({String reason = 'stop'}) async {
    if (_stopped) return;
    _stopped = true;
    _stopReason = reason;
    _maxLife.cancel();
    _releaseHeld();
    await _server.close(force: true);
    _onStop?.call(reason);
  }

  void _releaseHeld() {
    for (final hold in _held) {
      if (!hold.isCompleted) hold.complete();
    }
    _held.clear();
  }

  static String _failureKind(String latest) {
    if (latest.contains(overflowMarker)) return 'overflow';
    if (latest.contains(rateLimitMarker)) return 'rate_limit';
    return 'ordinary';
  }

  /// Whether [message] in the current marked turn already shows tool use.
  ///
  /// A returned `call_scripted_*` result, or an assistant tool call with that
  /// id, proves the fixture already answered this turn with a call, even when
  /// a system note now sits at the tail of the request.
  static bool _isToolActivity(Map message) {
    if (message['role'] == 'tool') return true;
    final calls = message['tool_calls'];
    if (calls is! List) return false;
    return calls.any((call) {
      if (call is! Map) return false;
      final id = call['id']?.toString() ?? '';
      return id.startsWith('call_scripted_');
    });
  }

  Future<void> _handle(HttpRequest request) async {
    var body = '';
    var messages = 0;
    try {
      if (request.method == 'GET') {
        _record('models', body);
        await _json(request, {
          'object': 'list',
          'data': [
            {'id': 'scripted-model'},
          ],
        });
        return;
      }
      body = await utf8.decoder.bind(request).join();
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final payload = (decoded['messages'] as List? ?? const []).cast<Map>();
      messages = payload.length;
      var lastUserIndex = -1;
      for (var index = 0; index < payload.length; index++) {
        if (payload[index]['role'] == 'user') lastUserIndex = index;
      }
      final latest = lastUserIndex < 0
          ? ''
          : payload[lastUserIndex]['content']?.toString() ?? '';
      final summary = latest.contains(summaryMarker);
      final summaryLimited = summary && summaryRateLimitFile.existsSync();
      final lastRole =
          payload.isEmpty ? '' : payload.last['role']?.toString() ?? '';
      final hasPriorToolActivity =
          lastUserIndex >= 0 &&
          payload.skip(lastUserIndex + 1).any(_isToolActivity);
      final toolCount = summary || lastRole == 'tool' || hasPriorToolActivity
          ? 0
          : latest.contains(twoToolCallsMarker)
          ? 2
          : latest.contains(toolCallMarker)
          ? 1
          : 0;
      final kind = summary
          ? (summaryLimited ? 'rate_limit' : 'summary')
          : toolCount == 2
          ? 'tool_calls'
          : toolCount == 1
          ? 'tool_call'
          : _failureKind(latest);
      _record(kind, body, messages);
      if (kind == 'overflow' || kind == 'rate_limit') {
        await _fail(request, kind);
        return;
      }
      if (summary && _hold && !File(summaryReleasePath).existsSync()) {
        final hold = Completer<void>();
        _held.add(hold);
        final timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
          if (File(summaryReleasePath).existsSync()) _releaseHeld();
        });
        try {
          await hold.future;
        } finally {
          timer.cancel();
        }
        if (_stopped) return;
        _record('released', body, messages);
      }
      if (toolCount > 0) {
        await _answerToolCalls(
          request,
          _toolCalls(decoded, toolCount),
          stream: decoded['stream'] == true,
        );
      } else {
        await _answer(
          request,
          summary ? jsonEncode(summaryBody) : ordinaryAnswer,
          stream: decoded['stream'] == true,
        );
      }
      _record('answered', body, messages);
    } catch (_) {
      if (!_stopped) _record('error', body, messages);
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {}
    }
  }

  void _record(String kind, String body, [int messages = 0]) {
    final counts = _counts
        .map((needle) => '$needle=${needle.allMatches(body).length}')
        .join(' ');
    File(_log).writeAsStringSync(
      '${++_seq} $kind messages=$messages${counts.isEmpty ? '' : ' $counts'}\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  Future<void> _fail(HttpRequest request, String kind) {
    final limited = kind == 'rate_limit';
    final code = limited ? 'rate_limit' : 'context_length_exceeded';
    request.response.statusCode = limited ? 429 : 400;
    if (limited) request.response.headers.set('Retry-After', '30');
    return _json(request, {
      'error': {'type': kind, 'code': code, 'message': 'scripted $code'},
    });
  }

  List<String> _availableToolNames(Map<String, dynamic> decoded) {
    final tools = decoded['tools'];
    if (tools is! List) return const [];
    final names = <String>[];
    for (final tool in tools) {
      if (tool is! Map) continue;
      final function = tool['function'];
      final name = function is Map ? function['name']?.toString() : null;
      if (name != null && name.isNotEmpty) names.add(name);
    }
    return names;
  }

  List<String> _selectedToolNames(Map<String, dynamic> decoded, int count) {
    final preferred = <String>[];
    if (_toolName != null) {
      preferred.add(_toolName!);
    } else {
      final available = _availableToolNames(decoded);
      preferred.addAll(available.where((name) => name.startsWith('mcp__')));
      preferred.addAll(available.where((name) => !name.startsWith('mcp__')));
      if (preferred.isEmpty) preferred.add('scripted_tool');
    }
    return List.generate(count, (index) => preferred[index % preferred.length]);
  }

  List<Map<String, dynamic>> _toolCalls(
    Map<String, dynamic> decoded,
    int count,
  ) {
    final names = _selectedToolNames(decoded, count);
    final arguments = jsonEncode(_toolArguments);
    return [
      for (var index = 0; index < count; index++)
        {
          'id': 'call_scripted_${index + 1}',
          'type': 'function',
          'function': {'name': names[index], 'arguments': arguments},
        },
    ];
  }

  Future<void> _answerToolCalls(
    HttpRequest request,
    List<Map<String, dynamic>> toolCalls, {
    required bool stream,
  }) async {
    if (!stream) {
      await _json(request, {
        'id': 'chatcmpl-scripted',
        'object': 'chat.completion',
        'model': 'scripted-model',
        'choices': [
          {
            'index': 0,
            'message': {
              'role': 'assistant',
              'content': null,
              'tool_calls': toolCalls,
            },
            'finish_reason': 'tool_calls',
          },
        ],
        'usage': {
          'prompt_tokens': 10,
          'completion_tokens': 10,
          'total_tokens': 20,
        },
      });
      return;
    }
    request.response.headers.contentType = ContentType('text', 'event-stream');
    Map<String, dynamic> chunk(Map<String, dynamic> delta, String? finish) => {
      'id': 'chatcmpl-scripted',
      'object': 'chat.completion.chunk',
      'model': 'scripted-model',
      'choices': [
        {'index': 0, 'delta': delta, 'finish_reason': finish},
      ],
    };
    final deltaCalls = [
      for (var index = 0; index < toolCalls.length; index++)
        {'index': index, ...toolCalls[index]},
    ];
    for (final data in [
      chunk({'role': 'assistant'}, null),
      chunk({'tool_calls': deltaCalls}, null),
      chunk(<String, dynamic>{}, 'tool_calls'),
    ]) {
      request.response.write('data: ${jsonEncode(data)}\n\n');
    }
    request.response.write('data: [DONE]\n\n');
    await request.response.close();
  }

  Future<void> _json(HttpRequest request, Map<String, dynamic> body) async {
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
    await request.response.close();
  }

  Future<void> _answer(
    HttpRequest request,
    String content, {
    required bool stream,
  }) async {
    if (!stream) {
      await _json(request, {
        'id': 'chatcmpl-scripted',
        'object': 'chat.completion',
        'model': 'scripted-model',
        'choices': [
          {
            'index': 0,
            'message': {'role': 'assistant', 'content': content},
            'finish_reason': 'stop',
          },
        ],
        'usage': {
          'prompt_tokens': 10,
          'completion_tokens': 10,
          'total_tokens': 20,
        },
      });
      return;
    }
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

  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(
      'usage: fvm dart run tool/scripted_provider.dart [--port N] [--log PATH]\n'
      '  [--hold-summary] [--rate-limit-summary] [--count A,B]\n'
      '  [--tool NAME] [--tool-args JSON]\n'
      'Markers: $toolCallMarker (one tool call), $twoToolCallsMarker (two calls).\n'
      'Without --tool, connector tools (mcp__*) are preferred over other tools.\n'
      'A two-hour life ends the fixture and prints "stopped: <reason>".',
    );
    return;
  }

  final rawToolArgs = argument('--tool-args');
  Map<String, dynamic> toolArguments = const {};
  if (rawToolArgs != null) {
    final decoded = jsonDecode(rawToolArgs);
    if (decoded is! Map<String, dynamic>) {
      stderr.writeln('--tool-args must be a JSON object');
      exitCode = 64;
      return;
    }
    toolArguments = decoded;
  }
  final fixture = await ScriptedProviderFixture.start(
    port: int.tryParse(argument('--port') ?? '') ?? 58999,
    logPath: argument('--log'),
    holdSummary: args.contains('--hold-summary'),
    rateLimitSummary: args.contains('--rate-limit-summary'),
    countNeedles: argument('--count')?.split(',') ?? const [],
    toolName: argument('--tool'),
    toolArguments: toolArguments,
    onStop: (reason) => stdout.writeln('stopped: $reason'),
  );
  for (final signal in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
    signal.watch().listen(
      (_) => fixture.stop(reason: 'signal').then((_) => exit(0)),
    );
  }
  stdout.writeln('${fixture.baseUrl} (release ${fixture.summaryReleasePath})');
}
