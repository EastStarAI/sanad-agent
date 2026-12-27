/// The arguments a Client may display for one tool call.
///
/// The ordinary projection preserves arguments except for local image paths.
/// A background result can restrict that projection further, for example by
/// using [secretRequestNamesOnly] for a secret request.
abstract final class ToolArgumentDisplay {
  /// The same projection the ordinary tool-call events and history rows use.
  static Map<String, dynamic> visible(
    String toolName,
    Map<String, dynamic> arguments,
  ) {
    if (toolName != 'view_image') return arguments;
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
          else if (field is String && field.trim().isNotEmpty) field.trim(),
      ],
    };
  }
}
