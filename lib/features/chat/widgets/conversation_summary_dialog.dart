import 'package:flutter/material.dart';

import '../../../core/models/conversation.dart';
import '../../../core/services/chat/chat_service.dart';
import '../../../l10n/app_localizations.dart';

Future<void> showConversationSummaryDialog(
  BuildContext context,
  ChatService chat,
  String id,
) async {
  if (!context.mounted) return;
  final original = chat.getCompleteConversation(id)?.copyWith();
  if (original == null ||
      original.isGroupConversation ||
      chat.isTemporaryConversation(id)) {
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) => ConversationSummaryDialog(chat: chat, original: original),
  );
}

class ConversationSummaryDialog extends StatefulWidget {
  const ConversationSummaryDialog({
    super.key,
    required this.chat,
    required this.original,
  });
  final ChatService chat;
  final Conversation original;

  @override
  State<ConversationSummaryDialog> createState() => _SummaryState();
}

class _SummaryState extends State<ConversationSummaryDialog> {
  late final _text = TextEditingController(text: widget.original.summary);
  late bool _excluded = widget.original.summaryExcluded;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save(bool zh) async {
    if (_saving) return;
    final old = widget.original;
    final changed = _text.text != (old.summary ?? '');
    if (!changed && _excluded == old.summaryExcluded) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final text = _text.text.trim();
      final value = changed ? (text.isEmpty ? null : text) : old.summary;
      // A new handwritten note covers the conversation so far. Editing an
      // existing one must not swallow replies pending automatic summarization.
      final cursor = value == null
          ? 0
          : old.summary == null
          ? await widget.chat.resolveMessageCount(old.id)
          : old.lastSummarizedMessageCount;
      await widget.chat.saveSummarySettings(
        old,
        summary: value,
        excluded: _excluded,
        cursor: cursor,
      );
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      final conflict =
          error is StateError && error.message == 'summary_changed';
      setState(() {
        _saving = false;
        _error = conflict
            ? (zh
                  ? '摘要已更新，请复制修改后重新打开。'
                  : 'Summary changed. Copy your edits and reopen.')
            : (zh ? '保存失败，请重试。' : 'Could not save. Try again.');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final zh = l.localeName.startsWith('zh');
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        title: Text(l.memoryTraceTriggerSummary),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.original.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _text,
                readOnly: _saving,
                minLines: 4,
                maxLines: 9,
                decoration: InputDecoration(
                  hintText: l.assistantEditSummaryDialogHint,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(zh ? '排除此对话摘要' : 'Exclude this summary'),
                value: _excluded,
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _excluded = value),
              ),
              Text(
                _excluded
                    ? (zh
                          ? '暂停自动摘要，其他聊天不再引用这份摘要。聊天原文仍可搜索。'
                          : 'Automatic summaries pause and other chats omit this note. Original messages remain searchable.')
                    : (zh
                          ? '新聊天最多引用前 500 字。已固定的摘要不会随编辑更新。'
                          : 'New chats use up to 500 characters. Existing snapshots keep their original text.'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (_error != null)
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: Text(l.sideDrawerCancel),
          ),
          FilledButton(
            onPressed: _saving ? null : () => _save(zh),
            child: Text(l.sideDrawerSave),
          ),
        ],
      ),
    );
  }
}
