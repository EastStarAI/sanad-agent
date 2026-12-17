/// Line-level Markdown syntax safety checks for incremental splitting.
///
/// Owns whole-document fallback reasons and block-boundary classifiers so the
/// splitter state machine can stay focused on finalized-line streaming.
class MarkdownLineSafety {
  const MarkdownLineSafety._();

  static bool isBlank(String content) {
    for (final code in content.codeUnits) {
      if (code != 0x20 && code != 0x09) return false;
    }
    return true;
  }

  static String? unsafeReason(
    String content, {
    required bool allowTrailingOpenLink,
    bool insideList = false,
  }) {
    if (isBlank(content)) return null;
    String body;
    if (insideList) {
      // Indentation, nested list markers, blockquotes, and thematic lines
      // inside a list block remain part of that block; splitting never occurs
      // inside the list. Cross-document inline forms are still rejected below.
      body = content.trimLeft();
      if (body.isEmpty) return null;
    } else {
      // Leading indentation: the locked parser counts 4 columns (spaces or a
      // tab after up to 3 spaces) as an indented code block.
      var leading = 0;
      while (leading < content.length) {
        final code = content.codeUnitAt(leading);
        if (code == 0x20) {
          leading += 1;
          continue;
        }
        if (code == 0x09) {
          return 'tab_indent';
        }
        break;
      }
      if (leading >= 4) {
        return 'indented_code';
      }
      final start = leading.clamp(0, content.length);
      body = content.substring(start);

      if (body.startsWith('>')) {
        return 'blockquote';
      }
    }

    final masked = _maskInlineCode(body);
    if (_opensMultiBlockHtml(masked)) {
      return 'html_or_autolink';
    }
    return _bracketUnsafe(
      masked,
      allowTrailingOpenLink: allowTrailingOpenLink,
    );
  }

  static bool isThematicBreakLine(String content) {
    var leading = 0;
    while (leading < content.length && leading < 4 && content.codeUnitAt(leading) == 0x20) {
      leading += 1;
    }
    if (leading > 3 || leading >= content.length) return false;
    final body = content.substring(leading);
    final compact = body.replaceAll(RegExp(r'[ \t]'), '');
    if (compact.length < 3) return false;
    final marker = compact.codeUnitAt(0);
    if (marker != 0x2A && marker != 0x2D && marker != 0x5F) return false; // '*', '-', '_'
    for (final unit in compact.codeUnits) {
      if (unit != marker) return false;
    }
    return true;
  }

  static bool isSetextUnderline(String content) {
    var leading = 0;
    while (leading < content.length && leading < 4 && content.codeUnitAt(leading) == 0x20) {
      leading += 1;
    }
    if (leading > 3 || leading >= content.length) return false;
    var end = content.length;
    while (end > leading) {
      final code = content.codeUnitAt(end - 1);
      if (code != 0x20 && code != 0x09) break;
      end -= 1;
    }
    if (end == leading) return false;
    final marker = content.codeUnitAt(leading);
    if (marker != 0x3D && marker != 0x2D) return false; // '=', '-'
    for (var index = leading + 1; index < end; index++) {
      if (content.codeUnitAt(index) != marker) return false;
    }
    return true;
  }

  static bool hasFenceMarker(String content) {
    var index = 0;
    while (index < content.length) {
      final code = content.codeUnitAt(index);
      if (code != 0x20 && code != 0x09) break;
      index += 1;
    }
    if (_isFenceRunAt(content, index)) return true;
    if (index >= content.length) return false;
    final marker = content.codeUnitAt(index);
    var cursor = index;
    if (marker == 0x2D || marker == 0x2B || marker == 0x2A) {
      cursor = index + 1;
    } else {
      while (cursor < content.length &&
          cursor - index < 9 &&
          content.codeUnitAt(cursor) >= 0x30 &&
          content.codeUnitAt(cursor) <= 0x39) {
        cursor += 1;
      }
      if (cursor == index || cursor >= content.length) return false;
      final delimiter = content.codeUnitAt(cursor);
      if (delimiter != 0x2E && delimiter != 0x29) return false;
      cursor += 1;
    }
    if (cursor >= content.length) return false;
    final next = content.codeUnitAt(cursor);
    if (next != 0x20 && next != 0x09) return false;
    while (cursor < content.length) {
      final code = content.codeUnitAt(cursor);
      if (code != 0x20 && code != 0x09) break;
      cursor += 1;
    }
    return _isFenceRunAt(content, cursor);
  }

  static const Set<String> _htmlBlockTags = <String>{
    'address',
    'article',
    'aside',
    'base',
    'basefont',
    'blockquote',
    'body',
    'caption',
    'center',
    'col',
    'colgroup',
    'dd',
    'details',
    'dialog',
    'dir',
    'div',
    'dl',
    'dt',
    'fieldset',
    'figcaption',
    'figure',
    'footer',
    'form',
    'frame',
    'frameset',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'head',
    'header',
    'hr',
    'html',
    'iframe',
    'legend',
    'li',
    'link',
    'main',
    'menu',
    'menuitem',
    'nav',
    'noframes',
    'ol',
    'optgroup',
    'option',
    'p',
    'param',
    'pre',
    'script',
    'section',
    'source',
    'style',
    'summary',
    'table',
    'tbody',
    'td',
    'textarea',
    'tfoot',
    'th',
    'thead',
    'title',
    'tr',
    'track',
    'ul',
  };

  static bool _opensMultiBlockHtml(String text) {
    if (!text.startsWith('<')) return false;
    final lower = text.toLowerCase();
    if (lower.startsWith('<!--') || lower.startsWith('<?') || lower.startsWith('<!')) {
      return true;
    }
    var index = 1;
    if (index < text.length && text.codeUnitAt(index) == 0x2F) {
      index += 1;
    }
    final start = index;
    while (index < text.length) {
      final code = text.codeUnitAt(index);
      final isLetter = (code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A);
      final isDigit = code >= 0x30 && code <= 0x39;
      if (!isLetter && !isDigit) break;
      index += 1;
    }
    if (index == start) return false;
    if (index < text.length) {
      final code = text.codeUnitAt(index);
      final delimiter =
          code == 0x3E || code == 0x2F || code == 0x20 || code == 0x09 || code == 0x0A || code == 0x0D;
      if (!delimiter) return false;
    }
    return _htmlBlockTags.contains(text.substring(start, index).toLowerCase());
  }

  static bool _isFenceRunAt(String content, int index) {
    if (index >= content.length) return false;
    final first = content.codeUnitAt(index);
    if (first != 0x60 && first != 0x7E) return false; // '`' or '~'
    var end = index;
    while (end < content.length && content.codeUnitAt(end) == first) {
      end += 1;
    }
    return end - index >= 3;
  }

  static String _maskInlineCode(String text) {
    final buffer = StringBuffer();
    var index = 0;
    final length = text.length;
    while (index < length) {
      if (text.codeUnitAt(index) == 0x60) {
        var runEnd = index;
        while (runEnd < length && text.codeUnitAt(runEnd) == 0x60) {
          runEnd += 1;
        }
        final runLength = runEnd - index;
        var cursor = runEnd;
        var closeStart = -1;
        while (cursor < length) {
          if (text.codeUnitAt(cursor) == 0x60) {
            var closeEnd = cursor;
            while (closeEnd < length && text.codeUnitAt(closeEnd) == 0x60) {
              closeEnd += 1;
            }
            if (closeEnd - cursor == runLength) {
              closeStart = cursor;
              break;
            }
            cursor = closeEnd;
          } else {
            cursor += 1;
          }
        }
        if (closeStart >= 0) {
          final span = closeStart + runLength - index;
          buffer.write(' ' * span);
          index = closeStart + runLength;
          continue;
        }
      }
      buffer.writeCharCode(text.codeUnitAt(index));
      index += 1;
    }
    return buffer.toString();
  }

  static bool _isEscaped(String text, int index) {
    var backslashes = 0;
    var cursor = index - 1;
    while (cursor >= 0 && text.codeUnitAt(cursor) == 0x5C) {
      backslashes += 1;
      cursor -= 1;
    }
    return backslashes.isOdd;
  }

  static String? _bracketUnsafe(
    String text, {
    required bool allowTrailingOpenLink,
  }) {
    final length = text.length;
    var index = 0;
    while (index < length) {
      if (text.codeUnitAt(index) != 0x5B) {
        index += 1;
        continue;
      }
      if (_isEscaped(text, index)) {
        index += 1;
        continue;
      }
      if (index + 1 < length && text.codeUnitAt(index + 1) == 0x5E) {
        return 'footnote';
      }
      // Find the matching closing bracket without nesting.
      var close = index + 1;
      var nested = false;
      while (close < length) {
        final unit = text.codeUnitAt(close);
        if (unit == 0x5C) {
          close += 2;
          continue;
        }
        if (unit == 0x5B) {
          nested = true;
          break;
        }
        if (unit == 0x5D) {
          break;
        }
        close += 1;
      }
      if (nested) {
        return 'nested_bracket';
      }
      if (close >= length) {
        if (allowTrailingOpenLink) {
          return null;
        }
        return 'unclosed_bracket';
      }
      if (close + 1 >= length) {
        if (allowTrailingOpenLink) {
          return null;
        }
        return 'reference_or_shortcut';
      }
      final next = text.codeUnitAt(close + 1);
      if (next == 0x3A) return 'reference_definition'; // ':'
      if (next == 0x5B) return 'reference_link'; // '['
      if (next == 0x28) {
        // Inline link destination: require the closing ')' on this line.
        var depth = 1;
        var cursor = close + 2;
        var closed = -1;
        while (cursor < length) {
          final unit = text.codeUnitAt(cursor);
          if (unit == 0x5C) {
            cursor += 2;
            continue;
          }
          if (unit == 0x28) {
            depth += 1;
          } else if (unit == 0x29) {
            depth -= 1;
            if (depth == 0) {
              closed = cursor;
              break;
            }
          }
          cursor += 1;
        }
        if (closed < 0) {
          if (allowTrailingOpenLink) {
            return null;
          }
          return 'unclosed_inline_link';
        }
        index = closed + 1;
        continue;
      }
      return 'reference_or_shortcut';
    }
    return null;
  }
}
