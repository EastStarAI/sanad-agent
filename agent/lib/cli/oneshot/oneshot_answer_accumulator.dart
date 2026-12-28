import '../artifacts/run_artifacts.dart';
import '../models/cli_events.dart';

/// Accumulates one one-shot turn's answer text.
///
/// A completed `thought` step carries the full text of the segment it closes,
/// not a delta to append after its streamed chunks; when a terminal answer is
/// provided it replaces earlier segments in the final result.
class OneshotAnswerAccumulator {
  final StringBuffer _buffer = StringBuffer();
  final StringBuffer _currentSegment = StringBuffer();
  String? _lastCompletedStepText;
  bool _sawCompletedStep = false;

  bool get isEmpty => _buffer.isEmpty;
  bool get isNotEmpty => _buffer.isNotEmpty;
  String get text => _buffer.toString();

  /// Applies one assistant event and returns the text to echo to stdout, or
  /// null when the update adds nothing new to the live stream.
  String? add(CliAssistantChunkEvent event) {
    final content = event.content;
    if (event.isCompletedStep) {
      final streamed = _currentSegment.toString();
      String? written;
      if (streamed.isNotEmpty) {
        if (content != streamed) {
          final all = _buffer.toString();
          final prefix = all.endsWith(streamed)
              ? all.substring(0, all.length - streamed.length)
              : all;
          _buffer
            ..clear()
            ..write(prefix)
            ..write(content);
        }
      } else if (content.isNotEmpty) {
        _buffer.write(content);
        written = content;
      }
      _currentSegment.clear();
      _lastCompletedStepText = content;
      _sawCompletedStep = true;
      return written;
    }
    if (content.isEmpty) return null;
    _currentSegment.write(content);
    _buffer.write(content);
    _lastCompletedStepText = null;
    return content;
  }

  /// Seeds the answer from a turn that finished while reconnecting, once only.
  bool addRecorded(String text) {
    if (_buffer.isNotEmpty) return false;
    _buffer.write(text);
    return true;
  }

  /// Applies the turn's terminal message and returns the text to echo when it
  /// was not already written while streaming, or null otherwise.
  String? completeTurn(String finalMessage) {
    if (finalMessage.isEmpty) return null;
    final terminalIsSemantic =
        RunResultArtifact.hasSemanticFinalSummary(finalMessage);
    if (_buffer.isEmpty) {
      _buffer.write(finalMessage);
      return finalMessage;
    }
    if (_sawCompletedStep && terminalIsSemantic) {
      final streamed = _currentSegment.toString();
      final alreadyWritten =
          streamed == finalMessage ||
          (streamed.isEmpty && _lastCompletedStepText == finalMessage);
      _buffer
        ..clear()
        ..write(finalMessage);
      return alreadyWritten ? null : finalMessage;
    }
    if (!RunResultArtifact.hasSemanticFinalSummary(_buffer.toString()) &&
        terminalIsSemantic) {
      _buffer
        ..clear()
        ..write(finalMessage);
      return finalMessage;
    }
    return null;
  }
}
