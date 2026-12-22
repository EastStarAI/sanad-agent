import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/utils/app_platform.dart';

/// Formats a draft attachment's size for the composer attachment rail.
String formatAttachmentBytes(int bytes) {
  if (bytes >= 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
  return '$bytes B';
}

/// Reads the composer's input cubit, or `null` when this subtree has none.
ConversationInputCubit? maybeInputCubit(BuildContext context) {
  try {
    return context.read<ConversationInputCubit>();
  } on ProviderNotFoundException {
    return null;
  }
}

/// Reads the dictation cubit, or `null` on surfaces without dictation.
///
/// Uses `watch` on purpose: the send button has to rebuild the moment a
/// dictation session starts or ends, because that is when it becomes enabled
/// even though the composer is still empty.
DictationCubit? maybeDictationCubit(BuildContext context) {
  try {
    return context.watch<DictationCubit>();
  } on ProviderNotFoundException {
    return null;
  }
}

/// Same lookup for event handlers and shortcut callbacks.
///
/// `watch` is illegal outside the build phase, so anything triggered by a tap
/// or a key must read the cubit instead of subscribing to it.
DictationCubit? readDictationCubit(BuildContext context) {
  try {
    return context.read<DictationCubit>();
  } on ProviderNotFoundException {
    return null;
  }
}

/// Whether the platform currently shows a software keyboard.
///
/// Reads the view inset, not focus, so a hardware keyboard (an iPad with a
/// Magic Keyboard, or a phone with a Bluetooth one) is never mistaken for a
/// software keyboard that should be hidden. The view is read directly because
/// `Scaffold` already removes the bottom inset from the body's `MediaQuery`.
bool softwareKeyboardVisible(BuildContext context) => View.of(context).viewInsets.bottom > 0;

/// Drops the software keyboard before a mobile overlay (picker, menu, sheet)
/// covers the composer.
///
/// Mobile-only, and a no-op when no software keyboard is visible so hardware
/// keyboards keep focus and typing. The default `scope` disposition clears the
/// scope's remembered child, so closing the overlay never restores focus; only
/// an explicit composer tap raises the IME again (#488). Desktop and web keep
/// their existing route-focus behavior.
void dismissComposerKeyboardForOverlay(BuildContext context) {
  if (!AppPlatform.isMobile) return;
  if (!softwareKeyboardVisible(context)) return;
  FocusManager.instance.primaryFocus?.unfocus();
}

/// Drops the composer focus a closing drawer would restore.
///
/// The drawer focuses its own scope on open (at drag start for a swipe) and
/// hands the remembered focus back on close, which raises the IME again
/// (#488). The keyboard inset may already be falling by then, so this cannot
/// gate on it the way an overlay open does.
void dismissComposerKeyboardForDrawer() {
  if (!AppPlatform.isMobile) return;
  FocusManager.instance.primaryFocus?.unfocus();
}

