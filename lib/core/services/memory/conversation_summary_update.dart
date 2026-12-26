/// One incremental update to a conversation's own summary (not the shared digest).
class ConversationSummaryUpdate {
  const ConversationSummaryUpdate(this.template, this.previous);
  final String template;
  final String previous;

  String render(String messages) {
    var source = template;
    if (previous.isNotEmpty && !source.contains('{previous_summary}')) {
      source += '\n<previous_summary>\n{previous_summary}\n</previous_summary>';
    }
    if (!source.contains('{user_messages}') && !source.contains('{messages}')) {
      source += '\n<messages>\n{messages}\n</messages>';
    }
    return source.replaceAllMapped(
      RegExp(r'\{(previous_summary|user_messages|messages)\}'),
      (match) => match[1] == 'previous_summary' ? previous : messages,
    );
  }

  String apply(String response) {
    final text = response.trim();
    if (text == '[KEEP]' || text == previous) return previous;
    final action = RegExp(r'^\[(ADD|REVISE)\]').firstMatch(text);
    // Old custom templates expected a complete plain-text replacement.
    if (action == null && !template.contains('[ADD]')) {
      return String.fromCharCodes(text.runes.take(500));
    }
    final body = text.substring(action?.end ?? 0).trim();
    if (body.isEmpty || body.contains(RegExp(r'\[(KEEP|ADD|REVISE)\]'))) {
      throw const FormatException('invalid_summary_action');
    }
    if (body == previous) return previous;
    var next = body;
    if (previous.isNotEmpty && action?[1] != 'REVISE') {
      if (previous.contains(body)) return previous;
      if (!body.startsWith(previous)) next = '$previous\n$body';
    }
    // Never cut off an existing fact or silently consume an oversized update.
    if (next.runes.length > 500) {
      throw const FormatException('summary_too_long');
    }
    return next;
  }
}
