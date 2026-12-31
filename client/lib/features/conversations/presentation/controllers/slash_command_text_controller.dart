import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/presentation/utils/file_reference_link.dart';
import 'package:sanad_client/features/conversations/presentation/utils/skill_composer_utils.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';

class SlashCommandDispatchToken {
  final SlashCommandEntry entry;
  final int start;
  final int end;

  const SlashCommandDispatchToken({
    required this.entry,
    required this.start,
    required this.end,
  });
}

class ComposerFileToken {
  final String path;
  final String fileName;

  const ComposerFileToken({
    required this.path,
    required this.fileName,
  });

  String get exportText => FileReferenceLink.format(fileName: fileName, path: path);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComposerFileToken &&
          runtimeType == other.runtimeType &&
          path == other.path &&
          fileName == other.fileName;

  @override
  int get hashCode => Object.hash(path, fileName);
}

class SlashCommandDispatchExport {
  final String plainText;
  final List<SlashCommandDispatchToken> tokens;
  final List<ComposerFileToken> fileTokens;

  const SlashCommandDispatchExport({
    required this.plainText,
    required this.tokens,
    this.fileTokens = const [],
  });
}

class SlashCommandTextController extends TextEditingController {
  static const int _tokenCodePointStart = 0xE000;
  static const int _tokenCodePointEnd = 0xF8FF;
  static final RegExp _whitespaceRune = RegExp(r'^\s$');
  static final RegExp _wordSegment = RegExp(r'\s+|\S+');

  /// How long one dictated word takes to rise from invisible to solid.
  static const Duration wordFadeRise = Duration(milliseconds: 200);

  /// Delay between consecutive dictated words rising.
  static const Duration wordFadeStagger = Duration(milliseconds: 35);

  /// Hard ceiling for a whole fade, however long the dictated result is:
  /// the stagger compresses so the last word still finishes inside this.
  static const Duration wordFadeMaxTotal = Duration(milliseconds: 600);

  final Map<String, SlashCommandEntry> _tokensByMarker = <String, SlashCommandEntry>{};
  final Map<String, ComposerFileToken> _fileTokensByMarker = <String, ComposerFileToken>{};
  int _nextTokenCodePoint = _tokenCodePointStart;

  // Visual-only dictation word fade: one range, one birth timestamp. The
  // editing value is never rewritten for the fade; only the colour alpha of
  // the words inside the range changes while it runs.
  int? _fadeStart;
  int? _fadeEnd;
  DateTime? _fadeBornAt;
  bool _fadeReduceMotion = false;
  TickerProvider? _fadeVsync;
  Ticker? _fadeTicker;
  Duration _fadeFrameAge = Duration.zero;

  /// Opacity of dictated word [index] of [count] at [now]: born invisible,
  /// rises over [wordFadeRise] after a [wordFadeStagger] per-word delay,
  /// compressed so even the last word finishes within [wordFadeMaxTotal].
  static double dictationWordAlpha({
    required DateTime bornAt,
    required DateTime now,
    required int index,
    required int count,
    bool reduceMotion = false,
  }) {
    if (reduceMotion || count <= 0) return 1;
    final staggerUs = index <= 0 || count <= 1
        ? 0
        : _minInt(
            wordFadeStagger.inMicroseconds,
            (wordFadeMaxTotal.inMicroseconds - wordFadeRise.inMicroseconds) ~/ (count - 1),
          );
    final elapsedUs = now.difference(bornAt).inMicroseconds - staggerUs * index;
    if (elapsedUs <= 0) return 0;
    final t = (elapsedUs / wordFadeRise.inMicroseconds).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  static int _minInt(int a, int b) => a < b ? a : b;

  /// Records that the words in `[start, end)` were just written by dictation
  /// and should rise one by one. Notifies listeners so the next build picks
  /// the fade up; the value itself is untouched, so value listeners that
  /// compare values see no change.
  void noteDictationWordFade({
    required int start,
    required int end,
    required DateTime bornAt,
    bool reduceMotion = false,
  }) {
    final clampedStart = start.clamp(0, text.length);
    final clampedEnd = end.clamp(clampedStart, text.length);
    if (clampedEnd <= clampedStart) {
      clearDictationWordFade();
      return;
    }
    clearDictationWordFade();
    _fadeStart = clampedStart;
    _fadeEnd = clampedEnd;
    _fadeBornAt = bornAt;
    _fadeReduceMotion = reduceMotion;
    _startWordFadeTicker();
    notifyListeners();
  }

  /// The mounted editor supplies vsync; the mic may come and go independently.
  void setDictationFadeVsync(TickerProvider? vsync) {
    _fadeTicker?.dispose();
    _fadeTicker = null;
    _fadeVsync = vsync;
    _startWordFadeTicker();
  }

  void _startWordFadeTicker() {
    final vsync = _fadeVsync;
    if (vsync == null || !isDictationWordFadeActive) return;
    _fadeTicker?.dispose();
    final priorAge = _fadeFrameAge;
    _fadeTicker = vsync.createTicker((elapsed) {
      _fadeFrameAge = priorAge + elapsed;
      refreshDictationWordFade();
    })..start();
  }

  void clearDictationWordFade() {
    _fadeTicker?.stop();
    _fadeFrameAge = Duration.zero;
    _fadeStart = null;
    _fadeEnd = null;
    _fadeBornAt = null;
    _fadeReduceMotion = false;
  }

  bool get isDictationWordFadeActive {
    final bornAt = _fadeBornAt;
    if (bornAt == null || _fadeReduceMotion) return false;
    return _wordFadeNow(bornAt).difference(bornAt) < wordFadeMaxTotal;
  }

  DateTime _wordFadeNow(DateTime bornAt) {
    final now = DateTime.now();
    final frameTime = bornAt.add(_fadeFrameAge);
    return now.isAfter(frameTime) ? now : frameTime;
  }

  @override
  void dispose() {
    _fadeTicker?.dispose();
    super.dispose();
  }

  /// Repaints the fading words at the current time. Returns true while the
  /// fade is still running; the last active frame runs once at full opacity
  /// and clears the fade, so a ticker driving this stops by itself.
  bool refreshDictationWordFade() {
    if (_fadeBornAt == null) return false;
    if (_fadeReduceMotion) {
      clearDictationWordFade();
      return false;
    }
    final active = isDictationWordFadeActive;
    if (!active) clearDictationWordFade();
    notifyListeners();
    return active;
  }

  SlashCommandTextController();

  Map<String, ComposerFileToken> get fileTokensByMarker => Map.unmodifiable(_fileTokensByMarker);

  String exportPlainText() {
    return exportForDispatch().plainText;
  }

  SlashCommandDispatchExport exportForDispatch() {
    final buffer = StringBuffer();
    final tokens = <SlashCommandDispatchToken>[];
    final fileTokens = <ComposerFileToken>[];
    for (final rune in text.runes) {
      final character = String.fromCharCode(rune);
      final slashToken = _tokensByMarker[character];
      final fileToken = _fileTokensByMarker[character];
      if (slashToken != null) {
        final start = buffer.length;
        buffer.write(slashToken.insertText);
        tokens.add(
          SlashCommandDispatchToken(
            entry: slashToken,
            start: start,
            end: buffer.length,
          ),
        );
      } else if (fileToken != null) {
        buffer.write(fileToken.exportText);
        fileTokens.add(fileToken);
      } else {
        buffer.write(character);
      }
    }
    return SlashCommandDispatchExport(
      plainText: buffer.toString(),
      tokens: tokens,
      fileTokens: fileTokens,
    );
  }

  TextEditingValue applySlashCommandSelection({
    required TextEditingValue value,
    required SkillSlashQuery query,
    required SlashCommandEntry entry,
  }) {
    final marker = _allocateTokenMarker();
    _tokensByMarker[marker] = entry;
    final trailingSpacer = _needsTrailingSpacer(value, cursorIndex: query.cursorIndex) ? ' ' : '';
    final updatedText = value.text.replaceRange(
      query.slashIndex,
      query.cursorIndex,
      '$marker$trailingSpacer',
    );
    final selectionOffset = query.slashIndex + 1 + trailingSpacer.length;
    return value.copyWith(
      text: updatedText,
      selection: TextSelection.collapsed(offset: selectionOffset),
      composing: TextRange.empty,
    );
  }

  TextEditingValue insertFilePathToken({
    required TextEditingValue value,
    required String path,
    String? fileName,
  }) {
    final resolvedName = (fileName != null && fileName.trim().isNotEmpty)
        ? fileName.trim()
        : path.split(RegExp(r'[/\\]')).last.trim();
    final name = resolvedName.isEmpty ? 'file' : resolvedName;

    final marker = _allocateTokenMarker();
    _fileTokensByMarker[marker] = ComposerFileToken(
      path: path,
      fileName: name,
    );

    final selection = value.selection.isValid ? value.selection : TextSelection.collapsed(offset: value.text.length);
    final start = selection.start;
    final end = selection.end;
    final before = value.text.substring(0, start);
    final after = value.text.substring(end);
    final leadingSpace = before.isNotEmpty && !RegExp(r'\s$').hasMatch(before) ? ' ' : '';
    final trailingSpace = after.isEmpty || !RegExp(r'^\s').hasMatch(after) ? ' ' : '';
    final insertion = '$leadingSpace$marker$trailingSpace';

    return value.copyWith(
      text: value.text.replaceRange(start, end, insertion),
      selection: TextSelection.collapsed(offset: start + insertion.length),
      composing: TextRange.empty,
    );
  }

  void insertFileToken(String path, {String? fileName}) {
    value = insertFilePathToken(value: value, path: path, fileName: fileName);
  }

  void setDraftText(String rawText) {
    if (rawText.isEmpty) {
      _tokensByMarker.clear();
      _fileTokensByMarker.clear();
      value = TextEditingValue.empty;
      return;
    }

    final buffer = StringBuffer();
    int lastEnd = 0;

    for (final match in FileReferenceLink.pattern.allMatches(rawText)) {
      final reference = FileReferenceLink.parse(match);
      if (reference == null) {
        // Not a valid file URI: the text stays as typed and remains sendable.
        continue;
      }
      final marker = _allocateTokenMarker();
      _fileTokensByMarker[marker] = ComposerFileToken(
        path: reference.path,
        fileName: reference.fileName,
      );
      buffer.write(rawText.substring(lastEnd, match.start));
      buffer.write(marker);
      lastEnd = match.end;
    }

    buffer.write(rawText.substring(lastEnd));

    final newText = buffer.toString();
    value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: newText.length),
      composing: TextRange.empty,
    );
  }

  @override
  set value(TextEditingValue newValue) {
    _pruneMissingTokens(newValue.text);
    _adjustWordFadeForEdit(text, newValue.text);
    super.value = newValue;
  }

  /// Keeps a recorded fade pointing at the same words after an edit that
  /// happened outside its range, and drops it when the edit touched the
  /// range (a user edit, an undo, or dictation's own next write, which
  /// records a fresh fade right after).
  void _adjustWordFadeForEdit(String oldText, String newText) {
    final start = _fadeStart;
    final end = _fadeEnd;
    if (start == null || end == null) return;
    final limit = oldText.length < newText.length ? oldText.length : newText.length;
    var prefix = 0;
    while (prefix < limit && oldText.codeUnitAt(prefix) == newText.codeUnitAt(prefix)) {
      prefix++;
    }
    if (prefix >= end) return; // The change starts at or after the fade.
    var suffix = 0;
    while (suffix < limit - prefix &&
        oldText.codeUnitAt(oldText.length - 1 - suffix) == newText.codeUnitAt(newText.length - 1 - suffix)) {
      suffix++;
    }
    final oldEditEnd = oldText.length - suffix;
    if (oldEditEnd <= start) {
      // The whole edit sits before the fade: shift it by the length delta.
      final delta = newText.length - oldText.length;
      final shiftedStart = (start + delta).clamp(0, newText.length);
      final shiftedEnd = (end + delta).clamp(shiftedStart, newText.length);
      if (shiftedEnd <= shiftedStart) {
        clearDictationWordFade();
      } else {
        _fadeStart = shiftedStart;
        _fadeEnd = shiftedEnd;
      }
      return;
    }
    clearDictationWordFade();
  }

  /// Whole words fully inside the fade range, mapped from their start offset
  /// to their fade index. Token markers and whitespace break words, so a
  /// fading word is never split inside itself.
  Map<int, int> _dictationFadeWordIndexByStart() {
    final start = _fadeStart;
    final end = _fadeEnd;
    if (start == null || end == null || _fadeBornAt == null || _fadeReduceMotion) {
      return const {};
    }
    if (value.composing.isValid) return const {};
    final indexByStart = <int, int>{};
    var wordStart = -1;
    var offset = 0;
    void closeWord(int at) {
      if (wordStart < 0) return;
      if (wordStart >= start && at <= end) indexByStart[wordStart] = indexByStart.length;
      wordStart = -1;
    }

    for (final rune in text.runes) {
      final character = String.fromCharCode(rune);
      final isBoundary =
          _tokensByMarker.containsKey(character) ||
          _fileTokensByMarker.containsKey(character) ||
          _whitespaceRune.hasMatch(character);
      if (isBoundary) {
        closeWord(offset);
      } else if (wordStart < 0) {
        wordStart = offset;
      }
      offset += character.length;
    }
    closeWord(offset);
    return indexByStart;
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final effectiveStyle = style ?? const TextStyle();
    final children = <InlineSpan>[];
    final buffer = StringBuffer();
    final fadeIndexByStart = _dictationFadeWordIndexByStart();
    final fadeBornAt = _fadeBornAt;
    var offset = 0;
    var plainStart = 0;

    void flush() {
      if (buffer.isEmpty) {
        return;
      }
      final runText = buffer.toString();
      buffer.clear();
      if (fadeIndexByStart.isEmpty || fadeBornAt == null) {
        children.add(TextSpan(text: runText, style: effectiveStyle));
        return;
      }
      // Split only at whitespace boundaries: fading words keep their
      // shaping (Arabic joining, combining marks) whole, and only the
      // colour alpha differs from the base style.
      final now = _wordFadeNow(fadeBornAt);
      final baseColor = effectiveStyle.color ?? colorScheme.onSurface;
      final plain = StringBuffer();
      void flushPlain() {
        if (plain.isEmpty) return;
        children.add(TextSpan(text: plain.toString(), style: effectiveStyle));
        plain.clear();
      }

      for (final match in _wordSegment.allMatches(runText)) {
        final segment = match.group(0)!;
        final index = fadeIndexByStart[plainStart + match.start];
        if (index == null) {
          plain.write(segment);
          continue;
        }
        final alpha = dictationWordAlpha(
          bornAt: fadeBornAt,
          now: now,
          index: index,
          count: fadeIndexByStart.length,
        );
        if (alpha >= 1) {
          plain.write(segment);
          continue;
        }
        flushPlain();
        children.add(
          TextSpan(
            text: segment,
            style: effectiveStyle.copyWith(
              color: baseColor.withValues(alpha: baseColor.a * alpha),
            ),
          ),
        );
      }
      flushPlain();
    }

    for (final rune in text.runes) {
      final character = String.fromCharCode(rune);
      final slashToken = _tokensByMarker[character];
      final fileToken = _fileTokensByMarker[character];

      if (slashToken == null && fileToken == null) {
        if (buffer.isEmpty) plainStart = offset;
        buffer.write(character);
        offset += character.length;
        continue;
      }
      offset += character.length;

      flush();
      if (slashToken != null) {
        children.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(slashToken.type.icon, size: 16, color: colorScheme.primary),
                const SizedBox(width: 4),
                Text(
                  slashToken.command,
                  style: AppTypography.text(
                    context,
                    color: colorScheme.primary,
                  ),
                ),
              ],
            ),
          ),
        );
      } else if (fileToken != null) {
        children.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FileExtensionIcon(fileName: fileToken.fileName, size: 16),
                const SizedBox(width: 4),
                Text(
                  fileToken.fileName,
                  style: AppTypography.text(
                    context,
                    color: colorScheme.primary,
                  ),
                ),
              ],
            ),
          ),
        );
      }
    }

    flush();
    return TextSpan(style: effectiveStyle, children: children);
  }

  String _allocateTokenMarker() {
    // First attempt from _nextTokenCodePoint to _tokenCodePointEnd
    while (_nextTokenCodePoint <= _tokenCodePointEnd) {
      final marker = String.fromCharCode(_nextTokenCodePoint);
      _nextTokenCodePoint += 1;
      if (_tokensByMarker.containsKey(marker) || _fileTokensByMarker.containsKey(marker)) {
        continue;
      }
      return marker;
    }

    // Wrap around to _tokenCodePointStart and reuse released markers
    _nextTokenCodePoint = _tokenCodePointStart;
    while (_nextTokenCodePoint <= _tokenCodePointEnd) {
      final marker = String.fromCharCode(_nextTokenCodePoint);
      _nextTokenCodePoint += 1;
      if (!_tokensByMarker.containsKey(marker) && !_fileTokensByMarker.containsKey(marker)) {
        return marker;
      }
    }

    throw StateError('No composer token markers are available.');
  }

  bool _needsTrailingSpacer(
    TextEditingValue value, {
    required int cursorIndex,
  }) {
    if (cursorIndex >= value.text.length) {
      return true;
    }
    return value.text[cursorIndex].trim().isNotEmpty;
  }

  void _pruneMissingTokens(String currentText) {
    final activeMarkers = currentText.runes.map(String.fromCharCode).toSet();
    _tokensByMarker.removeWhere((marker, _) => !activeMarkers.contains(marker));
    _fileTokensByMarker.removeWhere((marker, _) => !activeMarkers.contains(marker));
  }
}
