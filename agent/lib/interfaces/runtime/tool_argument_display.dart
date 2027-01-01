/// The arguments a Client may display for one tool call.
///
/// One owner for every Client-facing argument projection, so the ordinary tool
/// row, the reloaded history row and the background second entry can never
/// disagree:
///
/// * a local image path is redacted, because the path is the machine's and not
///   the conversation's;
/// * every other tool keeps its arguments as the model gave them - the
///   ordinary row already shows that same text, so hiding it here would only
///   make the two rows differ;
/// * a secret request is the one exception a caller applies explicitly
///   ([secretRequestNamesOnly]): the field names are all a later row repeats.
abstract final class ToolArgumentDisplay {
  /// The same projection the ordinary tool-call events and history rows use.
  static Map<String, dynamic> visible(
    String toolName,
    Map<String, dynamic> arguments,
  ) {
    if (toolName != 'view_image' && toolName != 'show_image') return arguments;
    return {
      'path': '[local image path redacted]',
      if (arguments['detail'] != null) 'detail': arguments['detail'],
    };
  }

  /// The arguments of a secret request: names only.
  ///
  /// The request carries the field names, their labels and the reason the card
  /// was shown. Only the names belong in a row's metadata; the labels, the
  /// reason and the values the user types never do.
  static Map<String, dynamic> secretRequestNamesOnly(
    Map<String, dynamic> arguments,
  ) {
    final fields = arguments['fields'];
    return {
      'fields': [
        for (final field in fields is List ? fields : const <Object>[])
          if (field is Map && field['name'] != null)
            field['name'].toString()
          else if (field is String && field.trim().isNotEmpty)
            field.trim(),
      ],
    };
  }
}
