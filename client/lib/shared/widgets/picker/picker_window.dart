import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/app_search_field.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/utils/app_platform.dart';

/// Width below which picker windows present as phone bottom sheets.
const double kPickerPhoneBreakpoint = 640;

/// The shared frame of every picker window: a grab handle on a phone,
/// a title row with optional refresh and gear buttons and a close button,
/// an optional search field, and a scrolling body of [slivers].
///
/// The surface is the window glass of the conversation model picker
/// ([GlassDialogSurface]: one [AppGlass.dialogFilter] blur under the
/// translucent dialog surface), never a flat solid colour. Present it with
/// [showPickerWindow], which picks the bottom sheet on a phone (safe area,
/// keyboard inset and drag-to-dismiss, as in the Change sheets) and the
/// centred dialog on a wide screen. The widget itself can also be placed
/// directly, with [isSheet] controlling the grab handle.
class PickerWindow extends StatefulWidget {
  const PickerWindow({
    super.key,
    this.title,
    this.slivers = const [],
    this.isSheet = false,
    this.fitContent = false,
    this.onRefresh,
    this.isRefreshing = false,
    this.refreshTooltip,
    this.onSettings,
    this.settingsTooltip,
    this.onClose,
    this.searchHint,
    this.onSearchChanged,
    this.searchController,
    this.searchFieldKey,
    this.scrollController,
    this.isUpdating = false,
    this.refreshKey = const Key('picker_window_refresh_btn'),
    this.settingsKey = const Key('picker_window_settings_btn'),
    this.closeKey = const Key('picker_window_close_btn'),
    this.footer,
    this.content,
  });

  /// Title slot (leading side of the header row); optional when [content]
  /// replaces the default header.
  final Widget? title;

  /// Scrolling body of the window.
  final List<Widget> slivers;

  /// Phone presentation: shows the grab handle above the title row.
  final bool isSheet;

  /// Refresh button next to the title; null hides it.
  final VoidCallback? onRefresh;
  final bool isRefreshing;
  final String? refreshTooltip;

  /// Gear button next to the title; null hides it.
  final VoidCallback? onSettings;
  final String? settingsTooltip;

  /// Close action; defaults to popping the route.
  final VoidCallback? onClose;

  /// Search field under the title, shown when [onSearchChanged] is set.
  final String? searchHint;
  final ValueChanged<String>? onSearchChanged;

  /// Optional external search controller; one is owned when omitted.
  final TextEditingController? searchController;
  final Key? searchFieldKey;

  /// Keys of the refresh, gear and close buttons; the shared defaults apply
  /// unless a surface keeps its own established keys.
  final Key refreshKey;
  final Key settingsKey;
  final Key closeKey;

  /// Optional pinned content under the scrolling body (a surface's note).
  final Widget? footer;

  /// Optional scroll controller of the body, so a caller can scroll a
  /// chosen row into view; the caller owns it.
  final ScrollController? scrollController;

  /// Shows the 2px progress line in its constant-height slot under the
  /// search field while the list updates; the list stays visible and
  /// nothing moves when it comes and goes. With it set, the refresh
  /// button stays in place (disabled, no spinner): only the line shows
  /// that work runs.
  final bool isUpdating;

  /// When true the surface takes only the height its content needs, up to
  /// the presentation's height cap, instead of filling the cap. Long content
  /// still scrolls inside the cap.
  final bool fitContent;

  /// Replaces the default header, search field and sliver body with one
  /// caller-owned content widget, keeping the sheet grab handle and the
  /// presentation's frame and height cap. The Add provider flow owns its step
  /// header and inner scroll this way.
  final Widget? content;

  @override
  State<PickerWindow> createState() => _PickerWindowState();
}

class _PickerWindowState extends State<PickerWindow> {
  TextEditingController? _ownedController;
  FocusNode? _searchFocus;

  TextEditingController get _controller => widget.searchController ?? (_ownedController ??= TextEditingController());

  String _query = '';

  @override
  void initState() {
    super.initState();
    if (widget.onSearchChanged != null && !AppPlatform.isMobile) {
      _searchFocus = FocusNode();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocus?.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _ownedController?.dispose();
    _searchFocus?.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    setState(() => _query = value);
    widget.onSearchChanged?.call(value);
  }

  void _clearSearch() {
    _controller.clear();
    _onSearchChanged('');
  }

  Widget _sheetHandle(ThemeData theme) => Padding(
    padding: const EdgeInsets.only(top: 10, bottom: 10),
    child: Center(
      child: Container(
        width: 38,
        height: 4,
        decoration: BoxDecoration(
          color: theme.colorScheme.onSurfaceVariant.withValues(
            alpha: 0.55,
          ),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final close = widget.onClose ?? () => Navigator.of(context).pop();
    final horizontal = widget.isSheet ? 16.0 : 18.0;
    final content = widget.content;
    if (content != null) {
      return Column(
        mainAxisSize: widget.fitContent ? MainAxisSize.min : MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.isSheet) _sheetHandle(theme),
          Flexible(child: content),
        ],
      );
    }
    return Column(
      mainAxisSize: widget.fitContent ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.isSheet) _sheetHandle(theme),
        Padding(
          padding: EdgeInsets.fromLTRB(
            horizontal,
            widget.isSheet ? 0 : 18,
            horizontal,
            0,
          ),
          child: Row(
            children: [
              Expanded(
                child: DefaultTextStyle(
                  style: theme.textTheme.titleMedium!,
                  child: widget.title ?? const SizedBox.shrink(),
                ),
              ),
              if (widget.onRefresh != null)
                IconButton(
                  key: widget.refreshKey,
                  tooltip: widget.refreshTooltip,
                  // While isUpdating the line below is the only progress
                  // sign: the button keeps its glyph and place, disabled.
                  icon: widget.isRefreshing && !widget.isUpdating
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: AppProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh, size: 18),
                  onPressed: widget.isRefreshing || widget.isUpdating ? null : widget.onRefresh,
                  visualDensity: VisualDensity.compact,
                ),
              if (widget.onSettings != null)
                IconButton(
                  key: widget.settingsKey,
                  tooltip: widget.settingsTooltip,
                  icon: const Icon(Icons.settings, size: 18),
                  onPressed: widget.onSettings,
                  visualDensity: VisualDensity.compact,
                ),
              IconButton(
                key: widget.closeKey,
                tooltip: l10n?.close,
                icon: const Icon(Icons.close, size: 18),
                onPressed: close,
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ),
        if (widget.onSearchChanged != null)
          Padding(
            padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, 8),
            child: AppSearchField(
              controller: _controller,
              focusNode: _searchFocus,
              query: _query,
              hintText: widget.searchHint ?? '',
              textFieldKey: widget.searchFieldKey,
              onChanged: _onSearchChanged,
              onClear: _clearSearch,
            ),
          ),
        // Constant-height slot (as under the model picker's search
        // field): the line comes and goes without moving the list.
        SizedBox(
          height: 2,
          child: widget.isUpdating
              ? Padding(
                  padding: EdgeInsets.symmetric(horizontal: horizontal),
                  child: const LinearProgressIndicator(minHeight: 2),
                )
              : null,
        ),
        Flexible(
          child: CustomScrollView(
            controller: widget.scrollController,
            shrinkWrap: widget.fitContent,
            slivers: widget.slivers.isEmpty ? const [SliverToBoxAdapter(child: SizedBox.shrink())] : widget.slivers,
          ),
        ),
        if (widget.footer != null)
          Padding(
            padding: EdgeInsets.fromLTRB(horizontal + 4, 10, horizontal + 4, widget.isSheet ? 28 : 18),
            child: widget.footer,
          )
        // A fit-content desktop window ends at its last card; give that card
        // the same ~12px of air as the gap between cards. A footer already
        // pads its own bottom, and a phone sheet already gets safe-area
        // air, so neither gets a second gap.
        else if (widget.fitContent && !widget.isSheet)
          const SizedBox(height: 12),
      ],
    );
  }
}

/// Builds the content of a picker window for the presentation
/// [showPickerWindow] chose (`isSheet` on a phone). Return a [PickerWindow]
/// (possibly inside your own stateful/listened widget) so a window whose
/// state changes — loading, refreshing, progress — rebuilds in place.
typedef PickerWindowBuilder = Widget Function(BuildContext context, bool isSheet);

/// Shows a picker window built by [builder]: a bottom sheet with a grab
/// handle on a phone (safe area, keyboard inset, drag to close) and a
/// centred dialog on a wide screen, both on the window glass with the
/// shared barrier. This function owns only the presentation; the content
/// (usually a [PickerWindow]) is the caller's and rebuilds with its state.
Future<T?> showPickerWindow<T>(
  BuildContext context, {
  required PickerWindowBuilder builder,
  double maxWidth = 480,
}) {
  final compact = MediaQuery.sizeOf(context).width < kPickerPhoneBreakpoint;
  if (compact) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: AppGlass.barrier,
      // A phone sheet owns no text field; opening it never steals focus from
      // the screen behind it (a composer or the schedule editor).
      requestFocus: !AppPlatform.isMobile,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: GlassDialogSurface(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
          child: Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.9,
            ),
            child: SafeArea(top: false, child: builder(sheetContext, true)),
          ),
        ),
      ),
    );
  }
  return showDialog<T>(
    context: context,
    barrierColor: AppGlass.barrier,
    requestFocus: !AppPlatform.isMobile,
    builder: (dialogContext) => Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(24),
      child: GlassDialogSurface(
        borderRadius: BorderRadius.circular(18),
        child: Container(
          width: maxWidth,
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.85,
          ),
          child: builder(dialogContext, false),
        ),
      ),
    ),
  );
}
