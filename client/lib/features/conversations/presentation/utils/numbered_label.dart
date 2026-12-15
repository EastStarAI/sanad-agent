/// Composes small UI fragments that are punctuation, digits, or a shortcut
/// prefix rather than translatable copy.
///
/// Every localized sentence still comes from `AppLocalizations`; these helpers
/// only join a translated label with a value so no English sentence is built by
/// concatenation inside a widget.
String numberedLabel(int index, String label) => '$index  $label';

/// Renders a metadata line as a bullet item.
String bulletLabel(String label) => '•  $label';

/// Renders `label: value`, or the bare `label: ` prefix when the value is empty.
String labelledValue(String label, String value) => '$label: $value';

/// Renders a whole-number percentage.
String percentLabel(int value) => '$value%';
