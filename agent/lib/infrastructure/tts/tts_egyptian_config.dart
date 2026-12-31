/// Configuration for the Egyptian read-aloud helper.
///
/// The helper folder comes from the existing config owner
/// (`ModelAwareRuntimePolicy.ttsEgyptianHelperDir`, `tts.egyptian_helper_dir`
/// in `config.yaml`); this file holds only the timing and boundary constants
/// the worker uses.
library;

/// How long the helper stays warm after the last sentence before it is stopped.
const Duration egyptianTtsIdleTimeout = Duration(minutes: 2);

/// Bound on waiting for the helper's `ready` line (first start is ~6.5 s).
const Duration egyptianTtsReadyTimeout = Duration(seconds: 60);

/// Bound on waiting for a polite `quit` before the helper is killed.
const Duration egyptianTtsShutdownTimeout = Duration(seconds: 3);

/// No-progress limit while a sentence is being produced: a helper that stops
/// answering stdout is torn down with `helper_stalled`.
const Duration egyptianTtsProgressTimeout = Duration(seconds: 15);

/// Longest the daemon's exit path waits for an existing worker to close.
const Duration egyptianTtsExitCloseTimeout = Duration(milliseconds: 500);

/// Byte limit for one stdout line, checked before JSON decoding.
const int egyptianTtsMaxLineBytes = 16 * 1024;

/// Largest PCM chunk one `sound` line may decode to (2048 samples).
const int egyptianTtsMaxChunkBytes = 4096;

/// The Egyptian helper settings the daemon reads once.
class TtsEgyptianConfig {
  const TtsEgyptianConfig({
    this.helperDir,
    this.idleTimeout = egyptianTtsIdleTimeout,
    this.readyTimeout = egyptianTtsReadyTimeout,
    this.shutdownTimeout = egyptianTtsShutdownTimeout,
    this.progressTimeout = egyptianTtsProgressTimeout,
  });

  /// Folder that holds the `eghelper` executable. Null means not installed.
  final String? helperDir;

  final Duration idleTimeout;
  final Duration readyTimeout;
  final Duration shutdownTimeout;
  final Duration progressTimeout;
}
