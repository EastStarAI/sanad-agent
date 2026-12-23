/// Adds a pending MCP elicitation decision to a permission response payload.
///
/// Values are included only for an accepted action; decline and cancel carry
/// the action alone, never submitted content.
Map<String, dynamic> elicitationDecisionFields(
  String? action,
  Map<String, dynamic>? content,
) => {
  if (action != null && action.isNotEmpty) 'elicitation_action': action,
  if (action == 'accept' && content != null) 'elicitation_content': content,
};
