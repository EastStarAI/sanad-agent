import 'dart:convert';
import 'dart:io';

import 'flutter_vm_controller.dart';
import 'models.dart';
import 'tree_state.dart';

/// Default hard deadline for one driver action, in seconds.
const int defaultActionTimeoutSeconds = 30;

/// Launcher-provided artifact build cost, in milliseconds.
///
/// `sanad-dev ui` sets this only on an invocation that had to compile the
/// driver artifact; a cached artifact, a standalone CLI run, or the JIT path
/// leaves it unset, so `build_ms` is reported exactly once per cold start
/// instead of being charged to every call.
const String driverBuildMsEnvVar = 'SANAD_DEV_UI_BUILD_MS';

/// Longest text field a human-readable `snapshot` or `find` prints.
///
/// A message body can be hundreds of thousands of characters, which buries the
/// keys that make a snapshot useful. Machine JSON keeps the full value; this
/// bound applies only to the printed form.
const int maxSnapshotTextLength = 200;

/// Environment variable carrying the active Home's local gateway endpoint
/// record, so a batch can notice an agent restart between two steps.
const String driverEndpointRecordEnvVar = 'SANAD_DEV_ENDPOINT_RECORD';

/// Bounds one text field for human-readable output.
///
/// The suffix states the omitted length and the option that restores it, so a
/// shortened read is never mistaken for the whole value.
String projectSnapshotText(String text, {int maxLength = maxSnapshotTextLength}) {
  if (text.length <= maxLength) return text;
  return '${text.substring(0, maxLength)}… '
      '(+${text.length - maxLength} chars; --full-text for the full value)';
}

class CliRunner {
  final List<String> args;

  /// Overrides the snapshot generation store; tests inject a temp location.
  final UiTreeGenerationStore? generationStore;

  /// Root directory for the default generation store; tests inject a temp dir.
  final Directory? generationRoot;

  /// Artifact build cost to report, when this process was told about one.
  final int? buildMs;

  /// Endpoint record of the active Home, or null when this process is not
  /// managed by `sanad-dev`.
  ///
  /// A batch uses the daemon pid it names to refuse a step that was built on a
  /// screen read from before an agent restart. The path is injected by tests;
  /// `sanad-dev ui` exports it for the runtime it already resolved.
  final String? agentEndpointRecordPath;

  CliRunner(this.args, {this.generationStore, this.generationRoot, int? buildMs, String? agentEndpointRecordPath})
      : buildMs = buildMs ?? _parseBuildMs(Platform.environment[driverBuildMsEnvVar]),
        agentEndpointRecordPath = agentEndpointRecordPath ?? Platform.environment[driverEndpointRecordEnvVar];

  static int? _parseBuildMs(String? raw) {
    final value = int.tryParse(raw ?? '');
    return value != null && value > 0 ? value : null;
  }

  /// Emits one JSON result, adding the cold artifact cost when it applies.
  void _printJson(Map<String, dynamic> payload) {
    final cost = buildMs;
    print(
      json.encode(
        cost == null ? payload : {...payload, 'build_ms': cost},
      ),
    );
  }

  /// Reports a pre-flight failure without ever polluting `--json` stdout.
  ///
  /// Machine callers parse stdout as exactly one JSON document; a validation
  /// failure therefore becomes that document instead of a human `❌` line.
  int _fail(String message, {required bool isJson}) {
    if (isJson) {
      _printJson({'status': 'error', 'error': message});
    } else {
      print('❌ $message');
    }
    return 1;
  }

  Future<int> run() async {
    if (args.isEmpty ||
        args.first == 'help' ||
        args.first == '-h' ||
        args.first == '--help') {
      _printUsage();
      return 0;
    }

    final command = args.first.toLowerCase();
    var commandArgs = args.sublist(1);
    var attachPaths = const <String>[];
    String? attachError;

    // Attach consumes its own option values before any flag interpretation, so
    // a filename equal to `--help` or `--no-verify` stays a filename.
    if (command == 'attach') {
      final parsed = _consumeAttachArgs(commandArgs);
      commandArgs = parsed.remaining;
      attachPaths = parsed.paths;
      attachError = parsed.error;
    }

    if (commandArgs.contains('-h') || commandArgs.contains('--help')) {
      _printUsage();
      return 0;
    }
    final isJson = _hasFlag(commandArgs, '--json');
    if (attachError != null) return _fail(attachError, isJson: isJson);
    final explicitUrl =
        _getOption(commandArgs, '--vm-url') ?? _getOption(commandArgs, '-u');

    try {
      switch (command) {
        case 'snapshot':
        case 'inspect':
          return await _handleSnapshot(commandArgs, explicitUrl, isJson);

        case 'find':
          return await _handleFind(commandArgs, explicitUrl, isJson);

        case 'auth-url':
          return await _handleAuthUrl(explicitUrl, isJson);

        case 'tap':
          return await _handleTap(commandArgs, explicitUrl, isJson);

        case 'hover':
          return await _handleHover(commandArgs, explicitUrl, isJson);

        case 'attach':
          return await _handleAttach(
            commandArgs,
            attachPaths,
            explicitUrl,
            isJson,
          );

        case 'enter-text':
        case 'entertext':
        case 'type':
          return await _handleEnterText(commandArgs, explicitUrl, isJson);

        case 'scroll':
          return await _handleScroll(commandArgs, explicitUrl, isJson);

        case 'wait-for':
        case 'waitfor':
        case 'wait':
          return await _handleWaitFor(commandArgs, explicitUrl, isJson);

        case 'screenshot':
        case 'capture':
          return await _handleScreenshot(commandArgs, explicitUrl, isJson);

        case 'batch':
        case 'run':
          return await _handleBatch(commandArgs, explicitUrl, isJson);

        case 'ext':
          return await _handleExt(commandArgs, explicitUrl);

        default:
          if (isJson) {
            return _fail('Unknown command: "$command"', isJson: true);
          }
          print('❌ Unknown command: "$command"');
          _printUsage();
          return 1;
      }
    } catch (e) {
      if (isJson) {
        print(json.encode({'status': 'error', 'error': e.toString()}));
      } else if (command == 'auth-url') {
        stderr.writeln('Authentication URL unavailable: $e');
      } else {
        print('❌ Error executing command "$command": $e');
      }
      return 1;
    }
  }

  Future<FlutterVmController> _connect({
    required String? explicitUrl,
    required Duration rpcTimeout,
    bool connectDriver = false,
  }) async {
    final controller = await FlutterVmController.connect(
      explicitUrl: explicitUrl,
      connectDriver: connectDriver,
    );
    controller.rpcTimeout = rpcTimeout;
    // Key the counter by the *resolved* endpoint so an invocation without an
    // explicit --vm-url still uses its own Client's counter.
    controller.generationStore =
        generationStore ??
        UiTreeGenerationStore.forVmServiceUrl(
          controller.serviceUrl,
          root: generationRoot,
        );
    return controller;
  }

  Future<int> _handleAuthUrl(String? explicitUrl, bool isJson) async {
    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: const Duration(seconds: defaultActionTimeoutSeconds),
    );
    try {
      final authUrl = await controller.authUrl();
      if (isJson) {
        _printJson({'status': 'ok', 'auth_url': authUrl});
      } else {
        print(authUrl);
      }
      return 0;
    } finally {
      await controller.close();
    }
  }

  Future<int> _handleSnapshot(
    List<String> cmdArgs,
    String? explicitUrl,
    bool isJson,
  ) async {
    final filter = _getOption(cmdArgs, '--filter') ?? _getOption(cmdArgs, '-f');
    final within = _getOption(cmdArgs, '--within') ?? _getOption(cmdArgs, '-w');
    final onlyWithKeys = _hasFlag(cmdArgs, '--only-keys');
    final fullText = _hasFlag(cmdArgs, '--full-text');
    final interactive = _hasFlag(cmdArgs, '--interactive') || _hasFlag(cmdArgs, '-i');
    final compact = _hasFlag(cmdArgs, '--compact') || _hasFlag(cmdArgs, '-c');
    final noBounds = _hasFlag(cmdArgs, '--no-bounds') || compact;
    final fresh = _hasFlag(cmdArgs, '--fresh');
    final timeoutSec = _getIntOption(
      cmdArgs,
      '--timeout',
      defaultVal: defaultActionTimeoutSeconds,
    );

    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: Duration(seconds: timeoutSec),
    );
    try {
      final capture = fresh
          ? await controller.captureSettledTree(
              filter: filter,
              within: within,
              includeBounds: !noBounds,
              onlyWithKeys: onlyWithKeys,
              interactiveOnly: interactive,
              timeout: Duration(seconds: timeoutSec),
            )
          : await controller.captureTree(
              filter: filter,
              within: within,
              includeBounds: !noBounds,
              onlyWithKeys: onlyWithKeys,
              interactiveOnly: interactive,
            );
      final elements = capture.elements;
      final generation = controller.generationStore?.next();

      if (isJson) {
        _printJson({
          'status': 'ok',
          'count': elements.length,
          'generation': generation,
          'signature': capture.signature,
          // `fresh` is true only on a `--fresh` capture; `settled` then reports
          // whether two consecutive trees actually agreed.
          'fresh': fresh,
          if (fresh) 'settled': capture.settled,
          'elements': elements.map((e) => e.toJson()).toList(),
        });
      } else {
        _printElementsFormatted(elements, compact: compact, fullText: fullText);
        print(
          'generation: $generation'
          '${fresh ? (capture.settled ? ' (fresh)' : ' (fresh, unsettled)') : ''}',
        );
      }
      return 0;
    } finally {
      await controller.close();
    }
  }

  Future<int> _handleFind(
    List<String> cmdArgs,
    String? explicitUrl,
    bool isJson,
  ) async {
    final key = _getOption(cmdArgs, '--key') ?? _getOption(cmdArgs, '-k');
    final text = _getOption(cmdArgs, '--text') ?? _getOption(cmdArgs, '-t');
    final type = _getOption(cmdArgs, '--type');
    final query = _getOption(cmdArgs, '--query') ?? _getOption(cmdArgs, '-q');
    final within = _getOption(cmdArgs, '--within') ?? _getOption(cmdArgs, '-w');
    final interactive = _hasFlag(cmdArgs, '--interactive') || _hasFlag(cmdArgs, '-i');
    final compact = _hasFlag(cmdArgs, '--compact') || _hasFlag(cmdArgs, '-c');
    final fullText = _hasFlag(cmdArgs, '--full-text');
    final timeoutSec = _getIntOption(cmdArgs, '--timeout', defaultVal: defaultActionTimeoutSeconds);

    if (key == null && text == null && type == null && query == null) {
      return _fail(
        'Must provide at least one filter: --key, --text, --type, or --query',
        isJson: isJson,
      );
    }

    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: Duration(seconds: timeoutSec),
    );
    try {
      final matches = await controller.findElements(
        key: key,
        text: text,
        type: type,
        query: query,
        within: within,
        interactiveOnly: interactive,
      );
      final generation = controller.generationStore?.next();

      if (isJson) {
        _printJson({
          'status': 'ok',
          'found': matches.isNotEmpty,
          'count': matches.length,
          'generation': generation,
          'elements': matches.map((e) => e.toJson()).toList(),
        });
      } else {
        if (matches.isEmpty) {
          print(
            '⚠️ No matching elements found${within != null ? " within '$within'" : ""}.',
          );
        } else {
          print('🔍 Found ${matches.length} matching element(s)${within != null ? " within '$within'" : ""}:');
          _printElementsFormatted(matches, compact: compact, fullText: fullText);
        }
      }
      return matches.isNotEmpty ? 0 : 1;
    } finally {
      await controller.close();
    }
  }

  Future<int> _handleTap(
    List<String> cmdArgs,
    String? explicitUrl,
    bool isJson,
  ) async {
    final key = _getOption(cmdArgs, '--key') ?? _getOption(cmdArgs, '-k');
    final text = _getOption(cmdArgs, '--text') ?? _getOption(cmdArgs, '-t');
    final type = _getOption(cmdArgs, '--type');
    final within = _getOption(cmdArgs, '--within') ?? _getOption(cmdArgs, '-w');
    final index = _getIntOption(
      cmdArgs,
      '--index',
      defaultVal: _getIntOption(cmdArgs, '-i', defaultVal: 0),
    );
    final xValue = _getOption(cmdArgs, '-x');
    final yValue = _getOption(cmdArgs, '-y');
    final coords = _getOption(cmdArgs, '--coords');
    double? targetX = xValue == null ? null : double.tryParse(xValue);
    double? targetY = yValue == null ? null : double.tryParse(yValue);
    if (coords != null && coords.contains(',')) {
      final parts = coords.split(',');
      targetX = double.tryParse(parts[0].trim());
      targetY = double.tryParse(parts[1].trim());
    }

    final timeoutSec = _getIntOption(
      cmdArgs,
      '--timeout',
      defaultVal: defaultActionTimeoutSeconds,
    );
    final delayMs = _getIntOption(cmdArgs, '--delay', defaultVal: 300);
    final verifyMs = _getIntOption(
      cmdArgs,
      '--verify-timeout',
      defaultVal: 2000,
    );
    final expect =
        _getOption(cmdArgs, '--expect') ?? _getOption(cmdArgs, '--expect-key');
    final expectAbsent =
        _getOption(cmdArgs, '--expect-absent') ??
        _getOption(cmdArgs, '--expect-gone');
    final noVerify = _hasFlag(cmdArgs, '--no-verify');
    // `--hold-ms` turns the same pointer sequence into a long press. It is
    // rejected here, before a connection, so a typo cannot become a 5-minute
    // press that the Client has to survive.
    final holdOption = _getOption(cmdArgs, '--hold-ms');
    final holdMs = holdOption == null ? null : int.tryParse(holdOption);
    if (holdOption != null &&
        (holdMs == null || holdMs < 0 || holdMs > maxTapHoldMs)) {
      return _fail(
        '--hold-ms must be an integer between 0 and $maxTapHoldMs',
        isJson: isJson,
      );
    }
    // `--verify` opts into strict verification: the same unchanged tree that a
    // plain tap reports becomes a failure.
    final strictVerify =
        !noVerify &&
        (_hasFlag(cmdArgs, '--verify') ||
            _hasFlag(cmdArgs, '--strict-verify'));

    if (key == null &&
        text == null &&
        type == null &&
        (targetX == null || targetY == null)) {
      return _fail(
        'Must provide target identifier: --key, --text, --type, or --coords x,y',
        isJson: isJson,
      );
    }

    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: Duration(seconds: timeoutSec),
    );
    try {
      final res = await controller.tap(
        key: key,
        text: text,
        type: type,
        within: within,
        index: index,
        x: targetX,
        y: targetY,
        holdMs: holdMs,
        timeout: Duration(seconds: timeoutSec),
        postDelay: Duration(milliseconds: delayMs),
        expect: expect,
        expectAbsent: expectAbsent,
        verify: !noVerify,
        strictVerify: strictVerify,
        verifyTimeout: Duration(milliseconds: verifyMs),
      );

      if (isJson) {
        _printJson(res.toJson());
      } else {
        print(res.toString());
      }
      return res.success ? 0 : 1;
    } finally {
      await controller.close();
    }
  }

  Future<int> _handleHover(
    List<String> cmdArgs,
    String? explicitUrl,
    bool isJson,
  ) async {
    final key = _getOption(cmdArgs, '--key') ?? _getOption(cmdArgs, '-k');
    final text = _getOption(cmdArgs, '--text') ?? _getOption(cmdArgs, '-t');
    final type = _getOption(cmdArgs, '--type');
    final within = _getOption(cmdArgs, '--within') ?? _getOption(cmdArgs, '-w');
    final index = _getIntOption(
      cmdArgs,
      '--index',
      defaultVal: _getIntOption(cmdArgs, '-i', defaultVal: 0),
    );
    final coords = _getOption(cmdArgs, '--coords');
    double? targetX = double.tryParse(_getOption(cmdArgs, '-x') ?? '');
    double? targetY = double.tryParse(_getOption(cmdArgs, '-y') ?? '');
    if (coords != null && coords.contains(',')) {
      final parts = coords.split(',');
      targetX = double.tryParse(parts[0].trim());
      targetY = double.tryParse(parts[1].trim());
    }

    // The dwell is bounded here, before a connection, and bounded again by the
    // Client, which also keeps its own automatic exit at that bound.
    final msOption = _getOption(cmdArgs, '--ms');
    final dwellMs = msOption == null ? null : int.tryParse(msOption);
    if (msOption != null &&
        (dwellMs == null || dwellMs < 0 || dwellMs > maxHoverMs)) {
      return _fail(
        '--ms must be an integer between 0 and $maxHoverMs',
        isJson: isJson,
      );
    }

    if (key == null &&
        text == null &&
        type == null &&
        (targetX == null || targetY == null)) {
      return _fail(
        'Must provide target identifier: --key, --text, --type, or --coords x,y',
        isJson: isJson,
      );
    }

    final timeoutSec = _getIntOption(
      cmdArgs,
      '--timeout',
      defaultVal: defaultActionTimeoutSeconds,
    );
    final noVerify = _hasFlag(cmdArgs, '--no-verify');
    final strictVerify =
        !noVerify &&
        (_hasFlag(cmdArgs, '--verify') ||
            _hasFlag(cmdArgs, '--strict-verify'));

    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: Duration(seconds: timeoutSec),
    );
    try {
      final res = await controller.hover(
        key: key,
        text: text,
        type: type,
        within: within,
        index: index,
        x: targetX,
        y: targetY,
        dwell: Duration(milliseconds: dwellMs ?? hoverDefaultMs),
        expect:
            _getOption(cmdArgs, '--expect') ?? _getOption(cmdArgs, '--expect-key'),
        expectAbsent:
            _getOption(cmdArgs, '--expect-absent') ??
            _getOption(cmdArgs, '--expect-gone'),
        verify: !noVerify,
        strictVerify: strictVerify,
      );

      if (isJson) {
        _printJson(res.toJson());
      } else {
        print(res.toString());
      }
      return res.success ? 0 : 1;
    } finally {
      await controller.close();
    }
  }

  Future<int> _handleAttach(
    List<String> cmdArgs,
    List<String> rawPaths,
    String? explicitUrl,
    bool isJson,
  ) async {
    if (rawPaths.isEmpty || rawPaths.any((path) => path.isEmpty)) {
      return _fail(
        'attach requires at least one --path <file>.',
        isJson: isJson,
      );
    }
    final callerDir =
        Platform.environment['SANAD_DEV_CALLER_DIR'] ??
        Directory.current.path;
    final separator = Platform.pathSeparator;
    final paths = [
      for (final raw in rawPaths)
        File(raw).isAbsolute
            ? raw
            : '$callerDir${callerDir.endsWith(separator) ? '' : separator}$raw',
    ];
    final timeoutSec = _getIntOption(
      cmdArgs,
      '--timeout',
      defaultVal: defaultActionTimeoutSeconds,
    );
    final delayMs = _getIntOption(cmdArgs, '--delay', defaultVal: 300);
    final verifyMs = _getIntOption(
      cmdArgs,
      '--verify-timeout',
      defaultVal: 2000,
    );
    final verify = !_hasFlag(cmdArgs, '--no-verify');

    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: Duration(seconds: timeoutSec),
    );
    try {
      final res = await controller.attach(
        paths,
        timeout: Duration(seconds: timeoutSec),
        postDelay: Duration(milliseconds: delayMs),
        verify: verify,
        verifyTimeout: Duration(milliseconds: verifyMs),
      );
      if (isJson) {
        _printJson(res.toJson());
      } else {
        print(res.toString());
      }
      return res.success ? 0 : 1;
    } finally {
      await controller.close();
    }
  }

  Future<int> _handleEnterText(
    List<String> cmdArgs,
    String? explicitUrl,
    bool isJson,
  ) async {
    final key = _getOption(cmdArgs, '--key') ?? _getOption(cmdArgs, '-k');
    final textOption =
        _getOption(cmdArgs, '--text') ?? _getOption(cmdArgs, '-t');
    final positionalText = _getLeadingPositional(cmdArgs);
    if (textOption == null && positionalText == null) {
      return _fail(
        'Must provide text through --text or a leading positional value.',
        isJson: isJson,
      );
    }
    final text = textOption ?? positionalText!;
    final noTapFirst = _hasFlag(cmdArgs, '--no-tap-first');
    final timeoutSec = _getIntOption(
      cmdArgs,
      '--timeout',
      defaultVal: defaultActionTimeoutSeconds,
    );
    final delayMs = _getIntOption(cmdArgs, '--delay', defaultVal: 300);
    final verifyMs = _getIntOption(
      cmdArgs,
      '--verify-timeout',
      defaultVal: 2000,
    );
    final verify = !_hasFlag(cmdArgs, '--no-verify');

    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: Duration(seconds: timeoutSec),
    );
    try {
      final res = await controller.enterText(
        text,
        key: key,
        tapFirst: !noTapFirst,
        timeout: Duration(seconds: timeoutSec),
        postDelay: Duration(milliseconds: delayMs),
        verify: verify,
        verifyTimeout: Duration(milliseconds: verifyMs),
      );

      if (isJson) {
        _printJson(res.toJson());
      } else {
        print(res.toString());
      }
      return res.success ? 0 : 1;
    } finally {
      await controller.close();
    }
  }

  Future<int> _handleScroll(
    List<String> cmdArgs,
    String? explicitUrl,
    bool isJson,
  ) async {
    final key = _getOption(cmdArgs, '--key') ?? _getOption(cmdArgs, '-k');
    final rawDx = _getOption(cmdArgs, '--dx');
    final rawDy = _getOption(cmdArgs, '--dy');
    var dx = rawDx == null ? 0.0 : double.tryParse(rawDx) ?? 0.0;
    var dy = rawDy == null ? 0.0 : double.tryParse(rawDy) ?? 0.0;
    final direction = _getOption(cmdArgs, '--direction')?.toLowerCase();
    final to = _getOption(cmdArgs, '--to')?.toLowerCase();
    final untilVisible = _getOption(cmdArgs, '--until-visible');
    final timeoutSec = _getIntOption(
      cmdArgs,
      '--timeout',
      defaultVal: defaultActionTimeoutSeconds,
    );

    if (direction != null &&
        direction != 'down' &&
        direction != 'up' &&
        direction != 'left' &&
        direction != 'right') {
      return _fail(
        '--direction must be up, down, left, or right.',
        isJson: isJson,
      );
    }
    if (to != null && to != 'top' && to != 'bottom') {
      return _fail('--to must be top or bottom.', isJson: isJson);
    }
    if (to != null && untilVisible != null) {
      return _fail(
        '--to and --until-visible cannot be combined.',
        isJson: isJson,
      );
    }
    // Deltas are scroll offsets: positive moves toward a larger offset. With
    // no direction and no explicit delta the command keeps its historical
    // default of scrolling one step down.
    if (direction == 'down') {
      dx = 0;
      dy = 300.0;
    } else if (direction == 'up') {
      dx = 0;
      dy = -300.0;
    } else if (direction == 'right') {
      dx = 300.0;
      dy = 0;
    } else if (direction == 'left') {
      dx = -300.0;
      dy = 0;
    } else if (rawDx == null && rawDy == null) {
      dy = 300.0;
    }

    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: Duration(seconds: timeoutSec),
    );
    try {
      final res = await controller.scroll(
        key: key,
        dx: dx,
        dy: dy,
        to: to,
        untilVisibleKey: untilVisible,
        timeout: Duration(seconds: timeoutSec),
      );

      if (isJson) {
        _printJson(res.toJson());
      } else {
        print(res.toString());
      }
      return res.success ? 0 : 1;
    } finally {
      await controller.close();
    }
  }

  Future<int> _handleWaitFor(
    List<String> cmdArgs,
    String? explicitUrl,
    bool isJson,
  ) async {
    final key = _getOption(cmdArgs, '--key') ?? _getOption(cmdArgs, '-k');
    final text = _getOption(cmdArgs, '--text') ?? _getOption(cmdArgs, '-t');
    final type = _getOption(cmdArgs, '--type');
    final absent = _hasFlag(cmdArgs, '--absent');
    final noWait = _hasFlag(cmdArgs, '--no-wait');
    final timeoutSec = _getIntOption(
      cmdArgs,
      '--timeout',
      defaultVal: defaultActionTimeoutSeconds,
    );

    if (key == null && text == null && type == null) {
      return _fail(
        'Must provide target identifier: --key, --text, or --type',
        isJson: isJson,
      );
    }

    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: Duration(seconds: timeoutSec),
    );
    try {
      final res = await controller.waitFor(
        key: key,
        text: text,
        type: type,
        absent: absent,
        timeout: Duration(seconds: timeoutSec),
        noWait: noWait,
      );

      if (isJson) {
        _printJson(res.toJson());
      } else {
        print(res.toString());
      }
      return res.success ? 0 : 1;
    } finally {
      await controller.close();
    }
  }

  Future<int> _handleScreenshot(
    List<String> cmdArgs,
    String? explicitUrl,
    bool isJson,
  ) async {
    final out = _getOption(cmdArgs, '--out') ?? _getOption(cmdArgs, '-o');
    final timeoutSec = _getIntOption(
      cmdArgs,
      '--timeout',
      defaultVal: defaultActionTimeoutSeconds,
    );

    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: Duration(seconds: timeoutSec),
      connectDriver: true,
    );
    try {
      final file = await controller.screenshot(outputPath: out);

      if (isJson) {
        _printJson({
          'status': 'ok',
          'file_path': file.path,
          'absolute_path': file.absolute.path,
          'size_bytes': await file.length(),
        });
      } else {
        print('📸 Screenshot successfully saved to: ${file.path}');
      }
      return 0;
    } finally {
      await controller.close();
    }
  }

  Future<int> _handleBatch(
    List<String> cmdArgs,
    String? explicitUrl,
    bool isJson,
  ) async {
    final filePath = _getOption(cmdArgs, '--file') ?? _getOption(cmdArgs, '-f');
    final rawJson = _getOption(cmdArgs, '--json-steps');
    final timeoutSec = _getIntOption(
      cmdArgs,
      '--timeout',
      defaultVal: defaultActionTimeoutSeconds,
    );

    String content = '';
    if (filePath != null) {
      final callerDir = Platform.environment['SANAD_DEV_CALLER_DIR'];
      File file = File(filePath);
      if (!file.existsSync() && callerDir != null) {
        file = File('$callerDir/$filePath');
      }
      if (!file.existsSync() && filePath.startsWith('client/')) {
        file = File(filePath.substring(7));
      }
      if (!file.existsSync()) {
        file = File('../$filePath');
      }

      if (!file.existsSync()) {
        return _fail('Batch recipe file not found: $filePath', isJson: isJson);
      }
      content = await file.readAsString();
    } else if (rawJson != null) {
      content = rawJson;
    } else {
      // Read from stdin
      content = await utf8.decoder.bind(stdin).join();
    }

    if (content.trim().isEmpty) {
      if (isJson) {
        _printJson({'status': 'error', 'error': 'No batch steps provided.'});
      } else {
        print('❌ No batch steps provided.');
      }
      return 1;
    }

    final parsedVars = _parseBatchVars(cmdArgs);
    if (parsedVars.error != null) {
      if (isJson) {
        _printJson({'status': 'error', 'error': parsedVars.error});
      } else {
        print('❌ ${parsedVars.error}');
      }
      return 1;
    }
    final substituted = _substituteRecipeVars(content, parsedVars.vars);
    if (substituted.error != null) {
      if (isJson) {
        _printJson({'status': 'error', 'error': substituted.error});
      } else {
        print('❌ ${substituted.error}');
      }
      return 1;
    }
    content = substituted.content;

    final decoded = json.decode(content);
    final List list = decoded is List
        ? decoded
        : (decoded['steps'] as List? ?? []);
    final steps = <BatchStep>[];
    for (final (index, rawStep) in list.indexed) {
      if (rawStep is! Map<String, dynamic>) {
        throw FormatException('Step ${index + 1} must be a JSON object.');
      }
      try {
        steps.add(BatchStep.fromJson(rawStep));
      } on FormatException catch (error) {
        final action = rawStep['action'];
        final name = action is String ? action : 'snapshot';
        throw FormatException('Step ${index + 1} ($name): ${error.message}');
      }
    }

    if (!isJson) {
      print('🚀 Running batch with ${steps.length} steps...');
    }
    final reportFile = _getOption(cmdArgs, '--report-file');
    // One value drives both sides: the launcher budgets the wall clock with the
    // batch `--timeout`, and the driver applies the same value to every step
    // that declares no timeout of its own.
    final defaultStepTimeout = Duration(seconds: timeoutSec);
    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: batchRpcTimeout(steps, defaultStepTimeout),
    );
    try {
      // Every completed step is persisted before the next one starts, so a
      // wall-clock kill still leaves the completed evidence on disk for the
      // launcher to report.
      void persist(List<DriverActionResult> soFar) {
        if (reportFile == null) return;
        try {
          final file = File(reportFile);
          if (!file.parent.existsSync()) {
            file.parent.createSync(recursive: true);
          }
          final staging = File('${file.path}.$pid.tmp');
          staging.writeAsStringSync(
            json.encode({
              'steps_total': steps.length,
              'completed': soFar.length,
              'results': soFar.map((r) => r.toJson()).toList(),
            }),
            flush: true,
          );
          staging.renameSync(file.path);
        } catch (_) {
          // Partial evidence is best effort; it never fails the batch.
        }
      }

      final results = await controller.runBatch(
        steps,
        defaultStepTimeout: defaultStepTimeout,
        agentEndpointRecordPath: agentEndpointRecordPath,
        onProgress: (soFar) {
          persist(soFar);
          if (!isJson) print('${soFar.length}. ${soFar.last}');
        },
      );
      persist(results);
      final allSuccess = results.every((r) => r.success);
      final skippedCount = results.where((r) => r.skipped).length;
      final passedCount = results.where((r) => r.success && !r.skipped).length;

      if (isJson) {
        _printJson({
          'status': allSuccess ? 'ok' : 'failed',
          'total': results.length,
          'steps_total': steps.length,
          'passed': passedCount,
          if (skippedCount > 0) 'skipped': skippedCount,
          'generation': controller.generationStore?.peek(),
          'results': results.map((r) => r.toJson()).toList(),
        });
      } else {
        print('\n--- Batch Execution Summary ---');
        print(
          '$passedCount/${results.length} '
          'completed steps succeeded'
          '${skippedCount > 0 ? ', $skippedCount skipped' : ''}'
          ' out of ${steps.length} requested.',
        );
        DriverActionResult? rejected;
        var rejectedIndex = 0;
        for (var index = 0; index < results.length; index++) {
          if (!results[index].success) {
            rejected = results[index];
            rejectedIndex = index + 1;
            break;
          }
        }
        final remaining = steps.length - results.length;
        if (rejected == null && remaining == 0) {
          print('✅ All batch steps succeeded!');
        } else {
          final remainder = remaining > 0
              ? '; $remaining later step${remaining == 1 ? '' : 's'} '
                  'did not run.'
              : '.';
        print(
            rejected != null
                ? '❌ Step $rejectedIndex (${rejected.action}) was rejected: '
                    '${rejected.message}$remainder'
                : '❌ $remaining requested step'
                    '${remaining == 1 ? '' : 's'} did not run.',
        );
      }
      }
      return allSuccess ? 0 : 1;
    } finally {
      await controller.close();
    }
  }

  /// Calls one allowlisted Sanad Client extension and prints its JSON payload.
  ///
  /// The command exists so a tester can exercise an extension whose typed
  /// command is not (yet) part of this CLI without hand-writing a VM Service
  /// client. The name allowlist is the whole safety boundary: `ext` never
  /// reaches framework or engine controls.
  Future<int> _handleExt(List<String> cmdArgs, String? explicitUrl) async {
    final name = _getOption(cmdArgs, '--name');
    final nameError = validateSanadExtensionName(name);
    if (nameError != null) {
      print('❌ $nameError');
      return 1;
    }

    final parsedArgs = parseExtensionArguments(
      _getOption(cmdArgs, '--args'),
    );
    final argsError = parsedArgs.error;
    if (argsError != null) {
      print('❌ $argsError');
      return 1;
    }

    final extensionName = name!.trim();
    final timeoutSec = _getIntOption(
      cmdArgs,
      '--timeout',
      defaultVal: defaultActionTimeoutSeconds,
    );
    final controller = await _connect(
      explicitUrl: explicitUrl,
      rpcTimeout: Duration(seconds: timeoutSec),
    );
    try {
      final result = await controller.callExtension(
        extensionName,
        parsedArgs.arguments ?? const {},
      );
      _printJson({
        'status': 'ok',
        'extension': extensionName,
        'result': result,
      });
      return 0;
    } catch (error) {
      // The Client's own rejection is the useful diagnostic here; a raw stack
      // trace from the RPC layer would only repeat it.
      _printJson({
        'status': 'error',
        'extension': extensionName,
        'error': error.toString().split('\n').first.trim(),
      });
      return 1;
    } finally {
      await controller.close();
    }
  }

  void _printElementsFormatted(List<UiElement> elements, {bool compact = false, bool fullText = false}) {
    if (elements.isEmpty) {
      print('(No matching UI elements)');
      return;
    }
    print('Total Elements: ${elements.length}');
    for (final el in elements) {
      final keyStr = el.key != null ? ' [key: ${el.key}]' : '';
      final textStr = el.text != null ? ' text: "${fullText ? el.text : projectSnapshotText(el.text!)}"' : '';
      final hintStr = el.hint != null ? ' hint: "${el.hint}"' : '';
      final tipStr = el.tooltip != null ? ' tip: "${el.tooltip}"' : '';
      final stateStr = el.enabled == false ? ' (disabled)' : '';
      final boundsStr = (!compact && el.bounds != null) ? ' @ ${el.bounds}' : '';
      print('• ${el.type}$keyStr$textStr$hintStr$tipStr$stateStr$boundsStr');
    }
  }

  void _printUsage() {
    print('''
Flutter VM Driver CLI — Unified Interactive UI Control & Automation

Usage:
  sanad-dev ui <command> [arguments]
  fvm dart --packages=client/.dart_tool/package_config.json scripts/flutter_driver_cli.dart <command> [arguments]

Commands:
  snapshot       Inspect and dump visible UI widget tree
                 Options: --filter <query>, --within <scope>, --interactive, --compact, --only-keys, --no-bounds, --fresh, --full-text, --timeout <sec>, --json
                 JSON includes a monotonic `generation`; --fresh waits for a quiesced tree.
                 Printed text is bounded to $maxSnapshotTextLength characters; --full-text prints it whole (JSON always keeps it whole).

  find           Find element by key, text, type, or query
                 Options: --key <k>, --text <t>, --type <type>, --query <q>, --within <scope>, --interactive, --compact, --full-text, --json
                 Printed text is bounded like `snapshot`; --full-text prints it whole.

  auth-url       Print the active browser authentication URL for the selected Client
                 Options: --json

  tap            Tap an element (auto-scroll, then tap) and report the evidence
                 Options: --key <k>, --text <t>, --type <type>, --within <scope>, --index <i>, --coords x,y,
                          --hold-ms <ms> (long press), --verify, --expect <key>, --expect-absent <key>,
                          --no-verify, --verify-timeout <ms>, --timeout <sec>, --delay <ms>, --json
                 A plain tap exits 0 and reports `verified: false` with
                 `verification: no_observable_change` when nothing changed.
                 --verify, --expect, or --expect-absent make that a failure; the
                 reported `verification` stays `no_observable_change`.
                 --hold-ms holds the press for that many milliseconds (0-$maxTapHoldMs)
                 without changing anything else about the sequence; a hold of 600 ms
                 or more registers as a long press.
                 A keyed target that the hit test does not reach behind an overlay is
                 refused with `verification: obscured`, the blocker's bounds and key,
                 and no pointer event dispatched; navigate back rather than retrying.

  hover          Place a synthetic in-app mouse hover for one bounded dwell
                 Options: --key <k>, --text <t>, --type <type>, --within <scope>, --index <i>, --coords x,y,
                          --ms <ms> (dwell, 0-$maxHoverMs), --verify, --expect <key>, --expect-absent <key>,
                          --no-verify, --timeout <sec>, --json
                 The pointer enters the target, stays for --ms while the tree is
                 observed, and always exits afterwards, so MouseRegion.onEnter/onExit
                 and hover-driven Visibility react without OS input or window focus.
                 A plain hover exits 0 with `verification: no_observable_change` when
                 the tree never changed; --verify, --expect, or --expect-absent make
                 that a failure. The result names the widget the pointer actually
                 landed on when a route or overlay covers the target.

  attach         Attach local file(s) to the composer through the driver hook
                 Options: --path <file> (repeatable), --no-verify, --verify-timeout <ms>, --timeout <sec>, --delay <ms>, --json
                 Paths must be local absolute files; relative paths resolve against
                 the caller directory. Validation rejects missing, directory, symlink,
                 unsupported, or over-limit files before the draft is touched.

  enter-text     Enter text into an input field and verify the effect
                 Options: --key <k>, --text <t>, --no-tap-first, --no-verify, --verify-timeout <ms>, --timeout <sec>, --delay <ms>, --json
                 A field whose value is not exposed is verified by an observable tree change.

  scroll         Scroll inside a scrollable widget or scroll until item visible
                 Options: --key <k>, --direction <up|down|left|right>, --dx <x>, --dy <y>, --to <top|bottom>, --until-visible <target_key>, --timeout <sec>, --json
                 --dx/--dy are scroll offsets: positive moves down (vertical) or forward (horizontal); default is one 300 px step down.

  wait-for       Wait for an element to appear or disappear, then report the elapsed time
                 Options: --key <k>, --text <t>, --type <type>, --absent, --no-wait, --timeout <sec>, --json
                 --type --absent is proven by the rendered type census, because the
                 inspected tree omits unkeyed widgets with no text or interaction.
                 While that census still contains the type it keeps polling, because
                 absence can arrive later; at the deadline it fails with
                 `is still rendered (proven by the rendered type census) after Nms;
                 absence not observed`. --no-wait judges the first census instead of
                 waiting out --timeout. A wait failure always names the target and
                 what was observed, never a bare timeout.

  screenshot     Capture visual PNG screenshot
                 Options: --out <path>, --json

  batch          Execute a sequence of actions from a JSON recipe file
                 Options: --file <path>, --json-steps '<json>', --var <name=value> (repeatable),
                          --report-file <path>, --json, --timeout <sec> (default per-step deadline)
                 Steps: tap, hover, enter_text, press_key, drag, resize_window, find, texts, scroll, wait_for, snapshot, screenshot, message_bodies, sleep.
                 press_key takes "key" (enter, escape, tab, space, backspace, arrows, or one letter a-z / digit 0-9) and "modifiers" (shift, control, alt, meta); a letter or digit types into the focused text field.
                 drag takes a selector or "x"/"y", a non-zero "dx"/"dy" in pixels, and optional "duration_ms" (default 300, max 5000).
                 resize_window takes positive "width" and "height" pixels and optional "x"/"y"; desktop only (macOS, Windows, Linux).
                 find takes "key"/"text"/"type"/"query" with optional "within"; an empty match fails with target_absent.
                 texts takes "key" naming a row/subtree and optional "max_length" (default 200, max 10000) per text.
                 scroll offsets are positive down/right; "dx"/"dy" default to one 300 px step down unless "dx" is given alone.
                 A step's own timeout_seconds replaces the batch --timeout for that step.
                 A step may set "optional": true to skip (instead of failing) when its target is absent.
                 A tap step accepts `hold_ms` for a long press; a hover step accepts
                 `hover_ms` for its dwell. A step that changes the page settles the tree before the next step.
                 --var replaces {{name}} placeholders before parsing; unknown names, missing values, and malformed flags fail first.
                 --report-file receives each completed step before the next starts.
                 Example:
                   sanad-dev ui batch --file client/test/interactive/recipes/conversation-send.json \
                     --var workspace_id=ws1 --var model_option_key=model_option_foo --var message=hello
                   Recipe JSON:
                     {"steps":[{"action":"snapshot","fresh":true},{"action":"tap","key":"settings_back_to_conversations_btn","optional":true},{"action":"enter_text","key":"chat_input","text":"{{message}}"},{"action":"tap","key":"send_message_btn"},{"action":"wait_for","key":"stop_message_btn","absent":true,"timeout_seconds":60}]}

  ext            Call one allowlisted Sanad Client extension and print its JSON
                 Options: --name $sanadClientExtensionPrefix<name>, --args '<json object>', --timeout <sec>
                 Only $sanadClientExtensionPrefix names are accepted; framework and
                 engine controls (ext.flutter.*) are refused before connecting.
                 --args takes a flat JSON object of string, number, or boolean values,
                 which become the extension's string parameters. The output is one JSON
                 document: {"status":"ok","extension":...,"result":{...}}.
                 The extension runs on the same discovered managed Client as every other
                 command; it never takes window focus.

Global Options:
  --vm-url <url>     VM service endpoint (injected automatically by sanad-dev ui)
  --timeout <sec>    Hard per-action deadline, default $defaultActionTimeoutSeconds
  --json             Format output as JSON
  -h, --help         Show this help

Launcher Options (sanad-dev ui only; stripped before the driver runs):
  --wall-timeout <sec>  Hard wall-clock cap for the whole driver child process.
                        Defaults to the action deadline (--timeout, 30 s) plus
                        the post-delay, the verification window, and a 10 s
                        grace; for a batch recipe it defaults to the sum of
                        every step's deadline. The child is killed with its
                        process tree when the cap elapses and the command
                        exits 124. Use it to bound a command you expect to be
                        slow (or to prove one hangs) without changing the
                        driver's own deadline.
  --home <path>         Sanad Home whose runtime is being driven.
  --activate            Explicitly bring the owning Client window to the
                        front for a UI-changing action. Off by default: a UI
                        action never takes the owner's focus unless asked.

JSON Contract:
  Action results (tap, enter-text, scroll, wait-for, and every batch step)
  always carry `verified` as a boolean and `verification` as one of:
    key, present, absent, text, tree     -> verified: true
    no_observable_change, obscured, none, type_census -> verified: false
  `no_observable_change` means the action was dispatched and nothing observable
  changed in the window, with or without --verify; `obscured` means a keyed tap
  target was behind a route or overlay, so nothing was dispatched and the
  result carries the blocker instead; `none` means no evidence channel produced
  a verdict (verification disabled, the action failed before observation, or the
  step makes no post-condition claim); `type_census` means the rendered type
  census proved the requested absence is unprovable right now.
  Observation commands (snapshot, find, auth-url) report `status` and no
  post-condition verdict. `snapshot --fresh` sets `fresh: true` and then reports
  `settled`, which is false when the quiescence window expired first; a default
  snapshot reports `fresh: false` with no `settled` field.
  `build_ms` appears only on a call that had to compile the driver artifact
  (first run after a source or dependency change).
''');
  }

  /// Consumes every `--path` value (including flag-shaped and whitespace
  /// values) before flag interpretation. A dangling `--path` is an error.
  ({List<String> paths, List<String> remaining, String? error}) _consumeAttachArgs(
    List<String> args,
  ) {
    final paths = <String>[];
    final remaining = <String>[];
    String? error;
    for (var index = 0; index < args.length; index++) {
      final arg = args[index];
      if (arg == '--path') {
        if (index + 1 >= args.length) {
          error ??= 'dangling --path without a file value.';
          continue;
        }
        paths.add(args[index + 1]);
        index++;
      } else if (arg.startsWith('--path=')) {
        paths.add(arg.substring('--path='.length));
      } else {
        remaining.add(arg);
      }
    }
    return (paths: paths, remaining: remaining, error: error);
  }

  String? _getOption(List<String> args, String flag) {
    final idx = args.indexOf(flag);
    if (idx != -1 && idx + 1 < args.length) {
      return args[idx + 1];
    }
    for (final a in args) {
      if (a.startsWith('$flag=')) {
        return a.substring(flag.length + 1);
      }
    }
    return null;
  }

  int _getIntOption(List<String> args, String flag, {required int defaultVal}) {
    final val = _getOption(args, flag);
    if (val != null) {
      return int.tryParse(val) ?? defaultVal;
    }
    return defaultVal;
  }

  double _getDoubleOption(
    List<String> args,
    String flag, {
    required double defaultVal,
  }) {
    final val = _getOption(args, flag);
    if (val != null) {
      return double.tryParse(val) ?? defaultVal;
    }
    return defaultVal;
  }

  bool _hasFlag(List<String> args, String flag) => args.contains(flag);

  String? _getLeadingPositional(List<String> args) {
    if (args.isEmpty || args.first.startsWith('-')) return null;
    return args.first;
  }

  /// Parses repeatable `--var name=value` (or `--var=name=value`) flags.
  ({Map<String, String> vars, String? error}) _parseBatchVars(List<String> args) {
    final vars = <String, String>{};
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      String? raw;
      if (arg == '--var') {
        if (i + 1 >= args.length) {
          return (
            vars: const {},
            error: 'Missing value for --var (expected name=value).',
          );
        }
        raw = args[++i];
      } else if (arg.startsWith('--var=')) {
        raw = arg.substring('--var='.length);
      }
      if (raw == null) continue;
      final sep = raw.indexOf('=');
      if (sep <= 0) {
        return (
          vars: const {},
          error: 'Invalid --var "$raw" (expected name=value).',
        );
      }
      final name = raw.substring(0, sep).trim();
      if (!RegExp(r'^\w+$').hasMatch(name)) {
        return (vars: const {}, error: 'Invalid --var name "$name".');
      }
      vars[name] = raw.substring(sep + 1);
    }
    return (vars: vars, error: null);
  }

  /// Replaces `{{name}}` placeholders with JSON-string-escaped values.
  ({String content, String? error}) _substituteRecipeVars(
    String raw,
    Map<String, String> vars,
  ) {
    final pattern = RegExp(r'\{\{(\w+)\}\}');
    final names = pattern.allMatches(raw).map((match) => match.group(1)!).toSet();
    final supplied = vars.keys.toSet();
    final unknown = supplied.difference(names).toList()..sort();
    if (unknown.isNotEmpty) {
      return (content: '', error: 'Unknown --var: ${unknown.join(', ')}');
    }
    final missing = names.difference(supplied).toList()..sort();
    if (missing.isNotEmpty) {
      return (content: '', error: 'Missing values for: ${missing.join(', ')}');
    }
    final replaced = raw.replaceAllMapped(pattern, (match) {
      final value = vars[match.group(1)!]!;
      final encoded = json.encode(value);
      return encoded.substring(1, encoded.length - 1);
    });
    return (content: replaced, error: null);
  }
}
