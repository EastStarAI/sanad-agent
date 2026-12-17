/// Single visible surface rule between the projected local row and the composer.
///
/// While a pending request has a local send, its bubble is the one visible
/// copy: the composer shows no text. The draft and the outbox keep the text so
/// a refusal restores the exact draft and a restart restores the bubble.
class PendingComposerVisibility {
  const PendingComposerVisibility._();

  static String visibleText({
    required String draftText,
    required String? pendingRequestId,
    required bool hasLocalSend,
  }) {
    if (pendingRequestId != null && pendingRequestId.isNotEmpty && hasLocalSend) return '';
    return draftText;
  }
}
