import 'dart:ui' show ImageFilter;

import 'package:flutter/widgets.dart';

/// A [BackdropFilter] that joins its enclosing [BackdropGroup] when one exists.
///
/// Every FilteredLayer captures the backdrop behind it and allocates a
/// `saveLayer`, so a screen with several glass surfaces pays for each capture on
/// every frame the layer is repainted. Inside a group, Flutter captures the
/// backdrop once for all of them.
///
/// The fallback keeps a surface correct when it is rendered outside the app
/// shell, such as an isolated widget test or a route hosted by another root.
class GlassBackdropFilter extends StatelessWidget {
  const GlassBackdropFilter({
    super.key,
    required this.filter,
    required this.child,
  });

  final ImageFilter filter;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final grouped = context.dependOnInheritedWidgetOfExactType<BackdropGroup>() != null;
    if (!grouped) {
      return BackdropFilter(filter: filter, child: child);
    }
    return BackdropFilter.grouped(filter: filter, child: child);
  }
}
