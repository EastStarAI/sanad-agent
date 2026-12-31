import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/domain/markdown_block_splitter.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_block_cache.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_style_helper.dart';

typedef MarkdownLinkTap = void Function(String text, String? href, String title);

/// Incremental assistant Markdown body matching the single-document
/// `MarkdownBody` render configuration and output.
class MarkdownBlockBody extends StatefulWidget {
  const MarkdownBlockBody({
    super.key,
    required this.data,
    required this.isFinal,
    this.textView,
    this.onTapLink,
    this.builders,
    this.containsRtl,
    this.config = defaultMarkdownParserConfig,
  });

  final String data;
  final bool isFinal;
  final StreamTextView? textView;
  final MarkdownLinkTap? onTapLink;
  final Map<String, MarkdownElementBuilder>? builders;

  /// Exact whole-message RTL predicate, memoized by the owning row.
  final bool? containsRtl;
  final MarkdownParserConfig config;

  @override
  State<MarkdownBlockBody> createState() => MarkdownBlockBodyState();
}

class _RenderSignature {
  const _RenderSignature({
    required this.theme,
    required this.styleSheet,
    required this.textScaler,
    required this.maxWidth,
    required this.containsRtl,
    required this.ambientDirection,
    required this.localeTag,
    required this.buildersKey,
    required this.defaultTextStyle,
    required this.isFinal,
  });

  final ThemeData theme;
  final MarkdownStyleSheet styleSheet;
  final TextScaler textScaler;
  final double maxWidth;
  final bool containsRtl;
  final TextDirection ambientDirection;
  final String? localeTag;
  final String buildersKey;
  final TextStyle? defaultTextStyle;
  final bool isFinal;

  @override
  bool operator ==(Object other) {
    return other is _RenderSignature &&
        theme == other.theme &&
        styleSheet == other.styleSheet &&
        textScaler == other.textScaler &&
        maxWidth == other.maxWidth &&
        containsRtl == other.containsRtl &&
        ambientDirection == other.ambientDirection &&
        localeTag == other.localeTag &&
        buildersKey == other.buildersKey &&
        defaultTextStyle == other.defaultTextStyle &&
        isFinal == other.isFinal;
  }

  @override
  int get hashCode => Object.hash(
    theme,
    styleSheet,
    textScaler,
    maxWidth,
    containsRtl,
    ambientDirection,
    localeTag,
    buildersKey,
    defaultTextStyle,
    isFinal,
  );
}

class _BlockEntry {
  _BlockEntry({
    required this.key,
    required this.parseSource,
    required this.signature,
    required this.recognizers,
    required this.isTail,
    this.cacheEntry,
    this.ownedAst,
  });

  final String key;
  final String parseSource;
  _RenderSignature signature;
  final MarkdownParseEntry? cacheEntry;
  final List<md.Node>? ownedAst;
  final List<GestureRecognizer> recognizers;
  bool isTail;
  List<Widget> children = const <Widget>[];

  void disposeRecognizers() {
    for (final recognizer in recognizers) {
      recognizer.dispose();
    }
    recognizers.clear();
  }
}

class _MarkdownBlockBuilderDelegate implements MarkdownBuilderDelegate {
  _MarkdownBlockBuilderDelegate({
    required this.context,
    required this.onTapLink,
    required this.recognizers,
  });

  @override
  final BuildContext context;
  final MarkdownLinkTap onTapLink;
  final List<GestureRecognizer> recognizers;

  @override
  GestureRecognizer createLink(String text, String? href, String title) {
    final recognizer = TapGestureRecognizer()..onTap = () => onTapLink(text, href, title);
    recognizers.add(recognizer);
    return recognizer;
  }

  @override
  TextSpan formatText(MarkdownStyleSheet styleSheet, String code) {
    code = code.replaceAll(RegExp(r'\n$'), '');
    return TextSpan(style: styleSheet.code, text: code);
  }
}

class MarkdownBlockBodyState extends State<MarkdownBlockBody> {
  static int _ownerCounter = 0;

  final String _owner = 'markdown-row-${_ownerCounter++}';
  String get _completedOwner => '$_owner:c';
  String get _tailOwner => '$_owner:t';
  final MarkdownBlockSplitter _splitter = MarkdownBlockSplitter();
  final Map<String, _BlockEntry> _entries = <String, _BlockEntry>{};
  final Set<MarkdownParseEntry> _pinnedCompletedEntries =
      <MarkdownParseEntry>{};
  final Set<MarkdownParseEntry> _pinnedTailEntries = <MarkdownParseEntry>{};
  MarkdownBlockCache? _localCache;
  MarkdownRenderScopeHandle? _scope;
  bool _scopeInitialized = false;
  bool _tailSlotActive = false;
  int _generation = 0;
  StreamTextView? _lastView;
  String? _lastData;
  bool _hasRevision = false;
  MarkdownSplitResult? _lastResult;
  bool? _memoContainsRtl;
  Object? _memoContainsRtlToken;
  String? _memoContainsRtlText;

  MarkdownBlockCache get _cache => _scope?.cache ?? (_localCache ??= MarkdownBlockCache());

  MarkdownRenderProbe? get _probe => _scope?.probe;

  /// Clones of the parsed blocks drawn by the latest build, in draw
  /// order (the sticky whole-document fallback is one block). Callers
  /// read text positions from these without touching the protected ASTs.
  List<List<md.Node>> get drawnBlockAsts => <List<md.Node>>[
        for (final entry in _drawnEntries)
          cloneMarkdownNodes(entry.cacheEntry?.ast ?? entry.ownedAst ?? const <md.Node>[]),
      ];

  List<_BlockEntry> _drawnEntries = const <_BlockEntry>[];

  @visibleForTesting
  int get debugGeneration => _generation;

  @visibleForTesting
  int get debugEntryCount => _entries.length;

  @visibleForTesting
  int get debugFallbackEntryCount =>
      _entries.keys.where((key) => key.startsWith('fallback:')).length;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextScope = MarkdownRenderScope.maybeOf(context);
    if (!_scopeInitialized || !identical(nextScope, _scope)) {
      _resetAll(releaseOnCache: _scope?.cache ?? _localCache);
      _scopeInitialized = true;
      _scope = nextScope;
    }
  }

  @override
  void dispose() {
    _disposeEntries();
    final cache = _scope?.cache ?? _localCache;
    if (cache != null) {
      if (_tailSlotActive) {
        cache.releaseTailSlot(_owner);
        _tailSlotActive = false;
      }
      if (_pinnedCompletedEntries.isNotEmpty) {
        cache.retainForSettle(_completedOwner);
      } else {
        cache.releaseOwner(_completedOwner);
      }
      if (_pinnedTailEntries.isNotEmpty) {
        cache.retainForSettle(_tailOwner);
      } else {
        cache.releaseOwner(_tailOwner);
      }
    }
    _pinnedCompletedEntries.clear();
    _pinnedTailEntries.clear();
    super.dispose();
  }

  void _resetAll({required MarkdownBlockCache? releaseOnCache}) {
    if (releaseOnCache != null) {
      if (_tailSlotActive) {
        releaseOnCache.releaseTailSlot(_owner);
      }
      releaseOnCache.releaseOwner(_completedOwner);
      releaseOnCache.releaseOwner(_tailOwner);
    }
    _tailSlotActive = false;
    _disposeEntries();
    _pinnedCompletedEntries.clear();
    _pinnedTailEntries.clear();
    _splitter.reset();
    _entries.clear();
    _generation += 1;
    _hasRevision = false;
    _lastView = null;
    _lastData = null;
    _lastResult = null;
    _memoContainsRtl = null;
    _memoContainsRtlToken = null;
    _memoContainsRtlText = null;
  }

  void _disposeEntries() {
    for (final entry in _entries.values) {
      entry.disposeRecognizers();
    }
  }

  void _syncPins(Iterable<_BlockEntry> entries) {
    final cache = _cache;
    final desiredCompleted = <MarkdownParseEntry>{
      for (final entry in entries)
        if (entry.cacheEntry != null && !entry.isTail) entry.cacheEntry!,
    };
    final desiredTail = <MarkdownParseEntry>{
      for (final entry in entries)
        if (entry.cacheEntry != null && entry.isTail) entry.cacheEntry!,
    };
    for (final entry in _pinnedCompletedEntries.toList(growable: false)) {
      if (!desiredCompleted.contains(entry)) {
        cache.unpin(entry: entry, owner: _completedOwner);
        _pinnedCompletedEntries.remove(entry);
      }
    }
    for (final entry in desiredCompleted) {
      if (!_pinnedCompletedEntries.contains(entry)) {
        cache.pin(entry: entry, owner: _completedOwner);
        _pinnedCompletedEntries.add(entry);
      }
    }
    for (final entry in _pinnedTailEntries.toList(growable: false)) {
      if (!desiredTail.contains(entry)) {
        cache.unpin(entry: entry, owner: _tailOwner);
        _pinnedTailEntries.remove(entry);
      }
    }
    for (final entry in desiredTail) {
      if (!_pinnedTailEntries.contains(entry)) {
        cache.pin(entry: entry, owner: _tailOwner);
        _pinnedTailEntries.add(entry);
      }
    }
  }

  void _handleLinkTap(String text, String? href, String title) {
    widget.onTapLink?.call(text, href, title);
  }

  List<Widget> _buildEntryChildren({
    required _BlockEntry entry,
    required MarkdownStyleSheet styleSheet,
    required Map<String, MarkdownElementBuilder> builders,
    required bool isTail,
  }) {
    final nodes = entry.cacheEntry != null
        ? _cache.cloneNodes(entry.cacheEntry!)
        : cloneMarkdownNodes(entry.ownedAst ?? const <md.Node>[]);
    final delegate = _MarkdownBlockBuilderDelegate(
      context: context,
      onTapLink: _handleLinkTap,
      recognizers: entry.recognizers,
    );
    final builder = MarkdownBuilder(
      delegate: delegate,
      selectable: false,
      styleSheet: styleSheet,
      imageDirectory: null,
      imageBuilder: null,
      checkboxBuilder: null,
      bulletBuilder: null,
      builders: builders,
      paddingBuilders: const <String, MarkdownPaddingBuilder>{},
      listItemCrossAxisAlignment: MarkdownListItemCrossAxisAlignment.baseline,
      fitContent: true,
      softLineBreak: false,
    );
    final children = builder.build(nodes);
    _probe?.recordBuild(entry.parseSource.length, tail: isTail);
    return children;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final ambientDirection = Directionality.of(context);
    final localeTag = Localizations.maybeLocaleOf(context)?.toLanguageTag();
    final defaultTextStyle = DefaultTextStyle.of(context).style;
    final effectiveStyle = MarkdownStyleHelper.effectiveStyleSheet(
      context,
      isFinal: widget.isFinal,
    );
    // Theme and textScaler are consumed through the effective style; reading
    // them above keeps the dependency registration explicit.
    assert(theme.brightness == Theme.of(context).brightness);
    final data = widget.data;
    final view = widget.textView;
    final bufferedView = view != null && view.isBuffered ? view : null;

    // Revision and T3 append proof.
    var revisionChanged = false;
    var append = false;
    var resetLineage = false;
    if (!_hasRevision) {
      revisionChanged = true;
      resetLineage = true;
    } else if (view != null) {
      final previous = _lastView;
      if (previous != null && view.isBuffered && previous.isBuffered && identical(view.buffer, previous.buffer)) {
        if (view.end == previous.end) {
          revisionChanged = false;
        } else if (view.end > previous.end) {
          revisionChanged = true;
          append = true;
        } else {
          revisionChanged = true;
          resetLineage = true;
        }
      } else if (previous != null && identical(view, previous)) {
        revisionChanged = false;
      } else {
        revisionChanged = true;
        resetLineage = true;
      }
    } else {
      if (_lastView == null && (identical(data, _lastData) || data == _lastData)) {
        revisionChanged = false;
      } else {
        revisionChanged = true;
        resetLineage = true;
      }
    }

    final lineageResetFromPriorRevision = resetLineage && _hasRevision;
    if (resetLineage) {
      _generation += 1;
      _splitter.reset();
    }
    MarkdownSplitResult split;
    if (revisionChanged) {
      split = bufferedView != null
          ? _splitter.consumeView(
              bufferedView,
              append: append && _hasRevision && !resetLineage,
            )
          : _splitter.consume(
              data,
              append: append && _hasRevision && !resetLineage,
            );
      _lastResult = split;
      _lastView = view;
      _lastData = data;
      _hasRevision = true;
    } else {
      split = _lastResult!;
    }

    bool containsRtl;
    if (widget.containsRtl != null) {
      containsRtl = widget.containsRtl!;
    } else {
      final cached =
          _memoContainsRtl != null &&
          (identical(view, _memoContainsRtlToken) || (view == null && identical(data, _memoContainsRtlText)));
      if (!revisionChanged && cached) {
        containsRtl = _memoContainsRtl!;
      } else {
        containsRtl = TextUtils.containsRtl(data);
        _probe?.recordDirectionScan();
        _memoContainsRtl = containsRtl;
        _memoContainsRtlToken = view;
        _memoContainsRtlText = data;
      }
    }

    return LayoutBuilder(
      builder: (layoutContext, constraints) {
        final maxWidth = constraints.maxWidth;
        final builders =
            widget.builders ??
            <String, MarkdownElementBuilder>{
              'code': AppInlineCodeBuilder(
                context,
                hasRtlText: containsRtl,
                maxWidth: maxWidth,
              ),
            };
        final signature = _RenderSignature(
          theme: theme,
          styleSheet: effectiveStyle,
          textScaler: textScaler,
          maxWidth: maxWidth,
          containsRtl: containsRtl,
          ambientDirection: ambientDirection,
          localeTag: localeTag,
          buildersKey: _buildersKey(widget.builders),
          defaultTextStyle: defaultTextStyle,
          isFinal: widget.isFinal,
        );

        final ordered = <_BlockEntry>[];
        if (split.fallback) {
          final fallbackData = bufferedView != null
              ? bufferedView.materialize()
              : data;
          if (bufferedView != null) {
            _probe?.recordPrefixMaterialization(bufferedView.length);
          }
          ordered.add(
            _reconcileFallback(
              data: fallbackData,
              fallbackReason: split.fallbackReason ?? 'unknown',
              signature: signature,
              styleSheet: effectiveStyle,
              builders: builders,
            ),
          );
        } else {
          _reconcileBlocks(
            split: split,
            signature: signature,
            styleSheet: effectiveStyle,
            builders: builders,
            ordered: ordered,
            forceParse: lineageResetFromPriorRevision,
          );
        }
        _syncPins(ordered);
        _drawnEntries = List<_BlockEntry>.of(ordered);

        final flat = <Widget>[];
        for (final entry in ordered) {
          if (entry.children.isEmpty) continue;
          if (flat.isNotEmpty) {
            flat.add(SizedBox(height: effectiveStyle.blockSpacing));
          }
          for (var index = 0; index < entry.children.length; index++) {
            flat.add(
              KeyedSubtree(
                key: ValueKey('markdown_block:${entry.key}:$index'),
                child: entry.children[index],
              ),
            );
          }
        }
        if (flat.isEmpty) return const SizedBox.shrink();
        // Keep one stable wrapper so a single completed block is not remounted
        // when the live tail or spacing siblings appear beside it.
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: flat,
        );
      },
    );
  }

  String _buildersKey(Map<String, MarkdownElementBuilder>? builders) {
    if (builders == null) return 'default-code';
    final parts = builders.entries
        .map(
          (entry) => '${entry.key}:${entry.value.runtimeType}:${identityHashCode(entry.value)}',
        )
        .join(',');
    return 'custom:${identityHashCode(builders)}:$parts';
  }

  _BlockEntry _reconcileFallback({
    required String data,
    required String fallbackReason,
    required _RenderSignature signature,
    required MarkdownStyleSheet styleSheet,
    required Map<String, MarkdownElementBuilder> builders,
  }) {
    if (_tailSlotActive) {
      _cache.releaseTailSlot(_owner);
      _tailSlotActive = false;
    }
    final fallbackKey = 'fallback:$_generation';
    // Fallback owns a single whole-document entry; dispose every other
    // retained generation/block entry before building the replacement.
    for (final key in _entries.keys.toList(growable: false)) {
      if (key != fallbackKey) {
        _entries.remove(key)!.disposeRecognizers();
      }
    }
    var entry = _entries[fallbackKey];
    if (entry == null || entry.parseSource != data) {
      if (entry != null) {
        entry.disposeRecognizers();
        _entries.remove(fallbackKey);
      }
      _probe?.recordParse(data.length);
      final ast = parseMarkdownSource(data, config: widget.config);
      entry = _BlockEntry(
        key: fallbackKey,
        parseSource: data,
        signature: signature,
        recognizers: <GestureRecognizer>[],
        isTail: true,
        ownedAst: ast,
      );
      _entries[fallbackKey] = entry;
      entry.children = _buildEntryChildren(
        entry: entry,
        styleSheet: styleSheet,
        builders: builders,
        isTail: true,
      );
      _probe?.recordFallbackRevision(reason: fallbackReason);
    } else if (entry.signature != signature) {
      entry.disposeRecognizers();
      entry.children = _buildEntryChildren(
        entry: entry,
        styleSheet: styleSheet,
        builders: builders,
        isTail: true,
      );
      entry.signature = signature;
    }
    return entry;
  }

  void _reconcileBlocks({
    required MarkdownSplitResult split,
    required _RenderSignature signature,
    required MarkdownStyleSheet styleSheet,
    required Map<String, MarkdownElementBuilder> builders,
    required List<_BlockEntry> ordered,
    required bool forceParse,
  }) {
    // Fallback entries are abandoned when the document stays in the fast path.
    for (final key in _entries.keys.toList(growable: false)) {
      if (key.startsWith('fallback:')) {
        final entry = _entries.remove(key)!;
        entry.disposeRecognizers();
      }
    }
    final desiredKeys = <String>{};
    for (final block in split.blocks) {
      final key = '$_generation:${block.startLine}';
      desiredKeys.add(key);
      final existing = _entries[key];
      _BlockEntry entry;
      if (existing != null &&
          existing.parseSource == block.parseSource &&
          existing.cacheEntry?.config == widget.config) {
        entry = existing;
        if (entry.isTail) {
          entry.isTail = false;
          if (_tailSlotActive) {
            _cache.releaseTailSlot(_owner);
            _tailSlotActive = false;
          }
          _probe?.recordPromotion();
        }
        if (entry.signature != signature) {
          entry.disposeRecognizers();
          entry.children = _buildEntryChildren(
            entry: entry,
            styleSheet: styleSheet,
            builders: builders,
            isTail: false,
          );
          entry.signature = signature;
        }
      } else {
        if (existing != null) {
          existing.disposeRecognizers();
        }
        final acquisition = _cache.acquire(
          source: block.parseSource,
          config: widget.config,
          owner: _completedOwner,
          probe: _probe,
          forceParse: forceParse,
        );
        entry = _BlockEntry(
          key: key,
          parseSource: block.parseSource,
          signature: signature,
          recognizers: <GestureRecognizer>[],
          isTail: false,
          cacheEntry: acquisition.entry,
        );
        _entries[key] = entry;
        entry.children = _buildEntryChildren(
          entry: entry,
          styleSheet: styleSheet,
          builders: builders,
          isTail: false,
        );
      }
      ordered.add(entry);
    }

    if (split.tailSource.isNotEmpty) {
      final key = '$_generation:${split.tailStartLine}';
      desiredKeys.add(key);
      final existing = _entries[key];
      _BlockEntry entry;
      if (existing != null &&
          existing.parseSource == split.tailParseSource &&
          existing.cacheEntry?.config == widget.config) {
        entry = existing;
        entry.isTail = true;
        if (entry.signature != signature) {
          entry.disposeRecognizers();
          entry.children = _buildEntryChildren(
            entry: entry,
            styleSheet: styleSheet,
            builders: builders,
            isTail: true,
          );
          entry.signature = signature;
        }
      } else {
        if (existing != null) {
          existing.disposeRecognizers();
        }
        final acquisition = _cache.acquireTail(
          slot: _owner,
          source: split.tailParseSource,
          config: widget.config,
          owner: _tailOwner,
          probe: _probe,
          forceParse: forceParse,
        );
        _tailSlotActive = true;
        entry = _BlockEntry(
          key: key,
          parseSource: split.tailParseSource,
          signature: signature,
          recognizers: <GestureRecognizer>[],
          isTail: true,
          cacheEntry: acquisition.entry,
        );
        _entries[key] = entry;
        entry.children = _buildEntryChildren(
          entry: entry,
          styleSheet: styleSheet,
          builders: builders,
          isTail: true,
        );
      }
      ordered.add(entry);
    } else if (_tailSlotActive) {
      _cache.releaseTailSlot(_owner);
      _tailSlotActive = false;
    }

    for (final key in _entries.keys.toList(growable: false)) {
      if (!desiredKeys.contains(key)) {
        final entry = _entries.remove(key)!;
        entry.disposeRecognizers();
      }
    }
  }
}
