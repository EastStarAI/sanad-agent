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
    required this.title,
    this.slivers = const [],
    this.isSheet = false,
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
  });

  /// Title slot (leading side of the header row).
  final Widget title;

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

  @override
  State<PickerWindow> createState() => _PickerWindowState();
}

class _PickerWindowState extends State<PickerWindow> {
  TextEditingController? _ownedController;
  FocusNode? _searchFocus;

  TextEditingController get _controller =>
      widget.searchController ?? (_ownedController ??= TextEditingController());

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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final close = widget.onClose ?? () => Navigator.of(context).pop();
    final horizontal = widget.isSheet ? 16.0 : 18.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.isSheet)
          Padding(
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
          ),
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
                  child: widget.title,
                ),
              ),
              if (widget.onRefresh != null)
                IconButton(
                  key: const Key('picker_window_refresh_btn'),
                  tooltip: widget.refreshTooltip,
                  icon: widget.isRefreshing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: AppProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh, size: 18),
                  onPressed: widget.isRefreshing ? null : widget.onRefresh,
                  visualDensity: VisualDensity.compact,
                ),
              if (widget.onSettings != null)
                IconButton(
                  key: const Key('picker_window_settings_btn'),
                  tooltip: widget.settingsTooltip,
                  icon: const Icon(Icons.settings, size: 18),
                  onPressed: widget.onSettings,
                  visualDensity: VisualDensity.compact,
                ),
              IconButton(
                key: const Key('picker_window_close_btn'),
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
        Flexible(
          child: CustomScrollView(
            slivers: widget.slivers.isEmpty
                ? const [SliverToBoxAdapter(child: SizedBox.shrink())]
                : widget.slivers,
          ),
        ),
      ],
    );
  }
}

/// Shows a [PickerWindow]: a bottom sheet with a grab handle on a phone
/// (safe area, keyboard inset, drag to close) and a centred dialog on a
/// wide screen, both on the window glass with the shared barrier.
Future<T?> showPickerWindow<T>(
  BuildContext context, {
  required Widget title,
  List<Widget> slivers = const [],
  VoidCallback? onRefresh,
  bool isRefreshing = false,
  String? refreshTooltip,
  VoidCallback? onSettings,
  String? settingsTooltip,
  VoidCallback? onClose,
  String? searchHint,
  ValueChanged<String>? onSearchChanged,
  TextEditingController? searchController,
  Key? searchFieldKey,
  double maxWidth = 480,
}) {
  Widget window(BuildContext context, bool isSheet) => PickerWindow(
    title: title,
    slivers: slivers,
    isSheet: isSheet,
    onRefresh: onRefresh,
    isRefreshing: isRefreshing,
    refreshTooltip: refreshTooltip,
    onSettings: onSettings,
    settingsTooltip: settingsTooltip,
    onClose: onClose,
    searchHint: searchHint,
    onSearchChanged: onSearchChanged,
    searchController: searchController,
    searchFieldKey: searchFieldKey,
  );

  final compact = MediaQuery.sizeOf(context).width < kPickerPhoneBreakpoint;
  if (compact) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: AppGlass.barrier,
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
            child: SafeArea(top: false, child: window(sheetContext, true)),
          ),
        ),
      ),
    );
  }
  return showDialog<T>(
    context: context,
    barrierColor: AppGlass.barrier,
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
          child: window(dialogContext, false),
        ),
      ),
    ),
  );
}
