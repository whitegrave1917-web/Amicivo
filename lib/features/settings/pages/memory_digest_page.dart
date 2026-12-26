import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/models/conversation.dart';
import '../../../core/models/workspace_binding.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/services/chat/chat_service.dart';
import '../../../core/services/memory/digest_agent.dart';
import '../../../core/services/memory/digest_scheduler.dart';
import '../../../core/services/memory/digest_synthesis.dart';
import '../../../shared/widgets/ios_switch.dart';
import '../../model/widgets/model_select_sheet.dart';
import '../widgets/memory_ui.dart';

extension on BuildContext {
  String tr(String zh, String en) =>
      Localizations.localeOf(this).languageCode == 'zh' ? zh : en;
}

class MemoryDigestPage extends StatefulWidget {
  const MemoryDigestPage({super.key});
  @override
  State<MemoryDigestPage> createState() => _MemoryDigestPageState();
}

class _MemoryDigestPageState extends State<MemoryDigestPage> {
  String? selected;
  @override
  Widget build(BuildContext context) {
    final chat = context.read<ChatService>();
    final settings = context.watch<SettingsProvider>();
    final ap = context.watch<AssistantProvider>();
    final chats = chat
        .getAllConversations()
        .where(
          (c) =>
              !c.isGroupConversation &&
              c.assistantId != null &&
              !chat.isTemporaryConversation(c.id) &&
              !c.summaryExcluded,
        )
        .toList();
    final c =
        chats
            .where((e) => e.id == (selected ?? chat.currentConversationId))
            .firstOrNull ??
        chats.where((e) => e.assistantId == ap.currentAssistantId).firstOrNull;
    final a = c?.assistantId == null ? null : ap.getById(c!.assistantId!);
    String title(Conversation entry) =>
        '${ap.getById(entry.assistantId!)?.name ?? ''} · ${entry.title}';
    Future<void> choose() async {
      final id = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: ListView.builder(
            itemCount: chats.length,
            itemBuilder: (_, i) => ListTile(
              title: Text(
                title(chats[i]),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              selected: chats[i].id == c?.id,
              onTap: () => Navigator.pop(context, chats[i].id),
            ),
          ),
        ),
      );
      if (mounted && id != null) setState(() => selected = id);
    }

    final service =
        c == null ||
            a == null ||
            settings.legacyMemoryMode ||
            !a.generateConversationSummary ||
            !a.allowPastConversationRecall
        ? null
        : DigestSynthesis.local(chat, a, c);
    final model = settings.summaryModelId;
    final provider = settings.providerConfigs[settings.summaryModelProvider];
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('重点记忆摘要', 'Continuity notes'))),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: service == null || c == null
              ? ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    if (chats.isNotEmpty)
                      ListTile(
                        title: Text(
                          c == null
                              ? context.tr('选择聊天', 'Select chat')
                              : title(c),
                        ),
                        onTap: choose,
                        trailing: const Icon(Icons.unfold_more),
                      ),
                    Text(
                      chats.isEmpty
                          ? context.tr('暂无可整理的聊天', 'No eligible chats')
                          : context.tr(
                              '请选择已开启对话摘要和历史对话召回的助手聊天，并关闭旧版记忆模式。',
                              'Select an assistant chat with summaries and history recall enabled. Turn off legacy memory.',
                            ),
                    ),
                  ],
                )
              : DigestPanel(
                  key: ValueKey(c.id),
                  service: service,
                  chatId: c.id,
                  chatTitle: title(c),
                  choose: choose,
                  ids: {
                    for (final other in chats)
                      if (other.assistantId == c.assistantId &&
                          other.extras[WorkspaceBinding.keyId] ==
                              c.extras[WorkspaceBinding.keyId])
                        other.id,
                  },
                  model:
                      model == null ||
                          provider == null ||
                          !provider.enabled ||
                          !provider.isModelEnabled(model)
                      ? null
                      : '${provider.name} / $model',
                  chooseModel: () async {
                    final picked = await showModelSelector(
                      context,
                      initialProviderKey: settings.summaryModelProvider,
                      initialModelId: model,
                      allowInherit: false,
                    );
                    if (picked != null && !picked.isInherit) {
                      await settings.setSummaryModel(
                        picked.providerKey,
                        picked.modelId,
                      );
                    }
                  },
                  run: (restart) => DigestSynthesis.updateChat(
                    restart: restart,
                    chat: chat,
                    assistants: ap,
                    settings: settings,
                    conversationId: c.id,
                  ),
                ),
        ),
      ),
    );
  }
}

class DigestPanel extends StatefulWidget {
  const DigestPanel({
    super.key,
    required this.service,
    required this.chatId,
    required this.chatTitle,
    required this.ids,
    required this.model,
    required this.choose,
    required this.chooseModel,
    required this.run,
  });
  final DigestSynthesis service;
  final String chatTitle, chatId;
  final Set<String> ids;
  final String? model;
  final VoidCallback choose, chooseModel;
  final Future<DigestSnapshot?> Function(bool restart) run;
  @override
  State<DigestPanel> createState() => _DigestPanelState();
}

class _DigestPanelState extends State<DigestPanel> {
  DigestOverview? data;
  String queue = '';
  bool busy = false;
  String? error;
  DigestSynthesis get service => widget.service;
  String tr(String zh, String en) => context.tr(zh, en);
  String date(DateTime d) => d.toLocal().toString().substring(0, 16);
  String failure(String code) => switch (code) {
    'stale' => tr('内容或权限已变化，请刷新后重试', 'Data changed. Refresh and retry.'),
    'rejected' => tr('复核未通过，已保留原摘要', 'Review rejected the draft'),
    'invalid' => tr('格式或引用不符合要求', 'Invalid format or references'),
    'limit' => tr('超过长度或调查上限', 'Length or research limit reached'),
    'timeout' => tr('整理超时', 'Timed out'),
    'denied' => tr('无读取权限', 'Access denied'),
    'repeated' => tr('重复查询，已停止', 'Repeated request stopped'),
    _ => tr('暂时无法完成，请检查模型和网络', 'Unavailable. Check model and connection.'),
  };
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (data == null && !busy && error == null) perform(() async {});
  }

  Future<void> perform(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
      if (!mounted) return;
      final view = await service.overview();
      if (!mounted) return;
      await readProgress(view.current);
      if (!mounted) return;
      final q = await DigestScheduler.status(service.reader.db, widget.ids);
      if (!mounted) return;
      data = view;
      queue = q.chats == 0
          ? tr('自动整理队列为空', 'Automatic queue empty')
          : '${tr('自动整理队列', 'Automatic queue')} · ${q.chats} ${tr('段聊天', 'chats')} · ${q.turns} ${tr('轮', 'turns')} · ${q.summaries} ${tr('次摘要', 'summaries')}\n${q.paused
                ? tr('重试已暂停，等待新消息', 'Retries paused until new activity')
                : q.due == null
                ? tr('材料不足，等待新消息', 'Waiting for more activity')
                : '${tr('下次检查', 'Next check')} ${date(q.due!)}'}';
    } catch (e) {
      if (mounted) {
        error = failure(e is DigestFailure ? e.name : 'unavailable');
        try {
          data = await service.overview();
          if (mounted) await readProgress(data!.current);
        } catch (_) {
          data = null;
        }
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> confirm(String title, String detail) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(detail)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('确认', 'Confirm')),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> edit(DigestSnapshot note) async {
    var value = note.text;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('编辑重点摘要', 'Edit notes')),
        content: SingleChildScrollView(
          child: SizedBox(
            width: 520,
            child: TextFormField(
              initialValue: value,
              minLines: 4,
              maxLines: 12,
              maxLength: 1000,
              decoration: InputDecoration(
                helperText: tr(
                  '每行一条，最多 16 条。修改用于新聊天。',
                  'One point per line, up to 16. Applies to new chats.',
                ),
                helperMaxLines: 2,
              ),
              onChanged: (text) => value = text,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, value),
            child: Text(tr('保存', 'Save')),
          ),
        ],
      ),
    );
    if (mounted && result != null && result != note.text) {
      await perform(() => service.editNote(note.revision, result));
    }
  }

  Future<void> adjust(DigestOverview view) async {
    var hours = view.options.hours, limit = view.options.limit;
    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(tr('整理参数', 'Digest settings')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${tr('闲置时间', 'Idle time')} · $hours ${tr('小时', 'h')}'),
                Slider(
                  value: hours.toDouble(),
                  min: 1,
                  max: 24,
                  divisions: 23,
                  onChanged: (n) => update(() => hours = n.round()),
                ),
                Text(
                  '${tr('生成上限', 'Generation limit')} · $limit ${tr('字', 'characters')}',
                ),
                Slider(
                  value: limit.toDouble(),
                  min: 200,
                  max: 1000,
                  divisions: 16,
                  onChanged: (n) => update(() => limit = n.round()),
                ),
                Text(
                  tr(
                    '从下一次聊天活动开始使用新时间。',
                    'The new delay applies after the next chat activity.',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('保存', 'Save')),
            ),
          ],
        ),
      ),
    );
    if (mounted && save == true) {
      await perform(
        () => service.configure(
          view.current.revision,
          hours: hours,
          limit: limit,
        ),
      );
    }
  }

  int done = 0, total = 0;
  bool streaming = false, partial = false, continuous = false, stop = false;

  Future<void> readProgress(DigestSnapshot note) async {
    final id = widget.chatId;
    final p = await service.reader.progress(id, note.cursor(id));
    if (!mounted) return;
    done = p.done;
    total = p.total;
    streaming = p.streaming;
    partial = p.partial;
  }

  Future<void> process({bool all = false, bool restart = false}) async {
    if (busy) return;
    if (restart &&
        !await confirm(
          tr('重新整理所选聊天？', 'Reprocess this chat?'),
          tr(
            '从第一条开始逐批重读，保留共享摘要作为更新基础。每批保存一次并调用摘要模型。',
            'Read from the start, updating the shared notes. Each batch calls the model and saves its result.',
          ),
        )) {
      return;
    }
    if (!mounted || busy) return;
    stop = false;
    continuous = all || restart;
    await perform(() async {
      var first = true;
      try {
        while (mounted && !stop) {
          final result = await widget.run(first && restart);
          if (!mounted) return;
          first = false;
          if (result != null) {
            await readProgress(result);
            if (!mounted) return;
            setState(() {});
          }
          if (result == null || !result.hasMore || !continuous || stop) {
            final message = result == null
                ? tr('没有可处理的新材料', 'No new material')
                : !result.hasMore
                ? tr('整理完成', 'Updated')
                : stop
                ? tr('已停止，进度已保存', 'Stopped. Progress saved.')
                : tr('本批已完成，仍有未读内容', 'Batch finished, more to read');
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(message)));
            break;
          }
        }
      } finally {
        continuous = false;
      }
    });
  }

  Widget controls() {
    final ready = widget.model != null && !streaming && total > 0;
    final unread = ready && done < total;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr(
              '所选聊天 · 已整理 $done / $total 条',
              'Selected chat · $done / $total processed',
            ),
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: total == 0 ? 0 : done / total,
            borderRadius: BorderRadius.circular(4),
          ),
          if (streaming || partial)
            Text(
              streaming
                  ? tr('等待回复完成后刷新', 'Refresh when the reply finishes')
                  : tr('下一条尚未读完', 'Next message partially read'),
            ),
          const SizedBox(height: 12),
          FilledButton.tonal(
            onPressed: unread ? () => process() : null,
            child: Text(tr('继续整理（最多 60 条）', 'Next batch (up to 60)')),
          ),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            children: [
              TextButton(
                onPressed: unread ? () => process(all: true) : null,
                child: Text(tr('整理至最新', 'Catch up')),
              ),
              TextButton(
                onPressed: ready ? () => process(restart: true) : null,
                child: Text(tr('重新整理', 'Reprocess')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _card({required List<Widget> children}) => MemorySectionCard(
    children: [
      Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    ],
  );
  Widget event(Map<String, dynamic> e) {
    final action = switch (e['action']) {
      'auto' => tr('自动整理', 'Automatic'),
      'restart' => tr('重新整理', 'Reprocess'),
      'manual' => tr('手动整理', 'Manual'),
      'edit' => tr('手动编辑', 'Edited'),
      'restore' => tr('恢复上一版', 'Restored'),
      'clear' => tr('已清空', 'Cleared'),
      'empty' => tr('没有新材料', 'No new material'),
      _ => tr('整理', 'Digest'),
    };
    return ListTile(
      title: Text(action),
      subtitle: Text(
        [
          date(DateTime.parse(e['time'])),
          if (e['error'] != null) failure(e['error']),
          if (e['messages'] != null)
            '\n${e['messages']} ${tr('条原文', 'messages')} · ${e['tools']} ${tr('次查阅', 'reads')} · ${e['findings']} ${tr('条线索', 'findings')}',
          if (e['count'] != null) '${e['count']} ${tr('条摘要要点', 'points')}',
          if (e['ms'] != null) '${(e['ms'] / 1000).toStringAsFixed(1)} s',
        ].join(' · '),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final view = data;
    final theme = Theme.of(context);
    final text = view?.current.text ?? '';
    final rev = view?.current.revision ?? 0;
    return Column(
      children: [
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => perform(() async {}),
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
              children: [
                if (busy) const LinearProgressIndicator(),
                if (error != null)
                  ListTile(
                    title: Text(
                      error!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.refresh),
                      onPressed: () => perform(() async {}),
                    ),
                  ),
                if (view != null)
                  AbsorbPointer(
                    absorbing: busy,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _card(
                          children: [
                            ListTile(
                              title: Text(
                                widget.chatTitle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                tr(
                                  '同一助手和工作区共享摘要',
                                  'Shared in this assistant and workspace',
                                ),
                              ),
                              trailing: const Icon(Icons.unfold_more),
                              onTap: widget.choose,
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 10,
                              ),
                              child: SelectableText(
                                text.isEmpty
                                    ? tr('暂无重点摘要', 'No notes yet')
                                    : text,
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  height: 1.55,
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: Text(
                                [
                                  if (view.saved != null) date(view.saved!),
                                  '${text.runes.length} ${tr('字', 'characters')}',
                                ].join(' · '),
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              child: Wrap(
                                children: [
                                  TextButton(
                                    onPressed: () => edit(view.current),
                                    child: Text(tr('编辑', 'Edit')),
                                  ),
                                  if (view.prior != null)
                                    TextButton(
                                      onPressed: () async {
                                        if (await confirm(
                                              tr(
                                                '恢复上一版？',
                                                'Restore previous version?',
                                              ),
                                              view.prior!.text.isEmpty
                                                  ? tr(
                                                      '上一版为空',
                                                      'Previous note is empty',
                                                    )
                                                  : view.prior!.text,
                                            ) &&
                                            mounted) {
                                          await perform(
                                            () => service.restore(rev),
                                          );
                                        }
                                      },
                                      child: Text(
                                        tr('恢复上一版', 'Restore previous'),
                                      ),
                                    ),
                                  if (text.isNotEmpty)
                                    TextButton(
                                      onPressed: () async {
                                        if (await confirm(
                                              tr('清空重点摘要？', 'Clear notes?'),
                                              tr(
                                                '清除当前和上一版，旧聊天也将停止引用。保留阅读进度。',
                                                'Clears both versions and stops replay in older chats. Keeps reading progress.',
                                              ),
                                            ) &&
                                            mounted) {
                                          await perform(
                                            () => service.clear(rev),
                                          );
                                        }
                                      },
                                      child: Text(
                                        tr('清空', 'Clear'),
                                        style: TextStyle(
                                          color: theme.colorScheme.error,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        _card(
                          children: [
                            ListTile(
                              title: Text(
                                tr('开场注入', 'Include at chat opening'),
                              ),
                              subtitle: Text(
                                tr('新聊天首次发送时固定内容', 'Frozen on first send'),
                              ),
                              trailing: IosSwitch(
                                value: view.options.inject,
                                onChanged: (v) => perform(
                                  () => service.configure(rev, inject: v),
                                ),
                              ),
                            ),
                            ListTile(
                              title: Text(tr('自动整理', 'Automatic updates')),
                              trailing: IosSwitch(
                                value: view.options.automatic,
                                onChanged: (v) => perform(
                                  () => service.configure(rev, automatic: v),
                                ),
                              ),
                            ),
                            ListTile(
                              title: Text(
                                tr('摘要模型（全局）', 'Summary model (global)'),
                              ),
                              subtitle: Text(
                                widget.model ?? tr('未配置', 'Not configured'),
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: widget.chooseModel,
                            ),
                            ListTile(
                              title: Text(tr('整理参数', 'Digest settings')),
                              subtitle: Text(
                                '${view.options.hours} ${tr('小时', 'h')} · ${view.options.limit} ${tr('字', 'characters')}',
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => adjust(view),
                            ),
                            if (view.options.automatic)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  4,
                                  16,
                                  12,
                                ),
                                child: Text(
                                  queue,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                            controls(),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: MemorySectionLabel(
                                text: tr('整理日志', 'Activity'),
                              ),
                            ),
                            IconButton(
                              tooltip: tr('刷新', 'Refresh'),
                              onPressed: () => perform(() async {}),
                              icon: const Icon(Icons.refresh),
                            ),
                            if (view.logs.isNotEmpty)
                              TextButton(
                                onPressed: () async {
                                  if (await confirm(
                                        tr('清除日志？', 'Clear history?'),
                                        tr(
                                          '保留摘要和阅读进度。',
                                          'Notes and cursors are retained.',
                                        ),
                                      ) &&
                                      mounted) {
                                    await perform(service.clearLogs);
                                  }
                                },
                                child: Text(tr('清除日志', 'Clear log')),
                              ),
                          ],
                        ),
                        if (view.logs.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(tr('暂无记录', 'No activity')),
                          )
                        else
                          _card(children: view.logs.map(event).toList()),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (continuous)
          SafeArea(
            top: false,
            child: TextButton(
              onPressed: stop ? null : () => setState(() => stop = true),
              child: Text(
                stop
                    ? tr('本批结束后停止', 'Stopping after this batch')
                    : tr(
                        '本批结束后停止 · 已整理 $done / $total 条',
                        'Stop after this batch · $done / $total',
                      ),
              ),
            ),
          ),
      ],
    );
  }
}
