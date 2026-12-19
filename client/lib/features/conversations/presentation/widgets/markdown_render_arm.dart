import 'package:flutter/foundation.dart';

/// Compile-time measurement arm selector for assistant Markdown rendering.
///
/// Defaults to the incremental arm. The locked BEFORE arm is opt-in only in
/// non-release measurement builds via
/// `--dart-define=SANAD_MARKDOWN_ARM=locked`; release builds never select it.
const bool useLockedMarkdownArm =
    !kReleaseMode &&
    String.fromEnvironment('SANAD_MARKDOWN_ARM') == 'locked';
