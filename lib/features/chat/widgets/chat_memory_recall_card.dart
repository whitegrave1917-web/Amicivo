import 'package:flutter/material.dart';

import '../../../core/services/memory/memory_retriever.dart';
import '../../../core/services/memory/memory_router.dart';
import '../../../core/utils/token_estimator.dart';
import '../../../l10n/app_localizations.dart';
import '../../home/services/chat_memory_recall.dart';

String routerIssueText(BuildContext context, RouterOutputIssue issue) {
  final zh = Localizations.localeOf(context).languageCode == 'zh';
  return switch (issue) {
    RouterOutputIssue.empty => zh ? '路由模型返回了空内容' : 'Empty router response',
    RouterOutputIssue.tooLong =>
      zh ? '返回内容超过 8192 个字符' : 'Router response exceeds 8192 characters',
    RouterOutputIssue.invalidJson =>
      zh
          ? '无法解析为单个 JSON 对象，请检查是否有额外说明或内容截断'
          : 'Invalid JSON. Check for extra text or a truncated response.',
    RouterOutputIssue.notObject =>
      zh ? '返回的 JSON 顶层必须是对象' : 'Expected a JSON object',
    RouterOutputIssue.missingField => zh ? '缺少必填字段' : 'Missing required field',
    RouterOutputIssue.extraField => zh ? '包含未定义的字段' : 'Unexpected field',
    RouterOutputIssue.forbiddenTarget =>
      zh ? '请求了本轮未授权的记忆来源' : 'Unauthorized retrieval target',
    RouterOutputIssue.inconsistentPlan =>
      zh ? '检索决策、范围、来源和查询互相矛盾' : 'Inconsistent retrieval plan',
    _ => zh ? '字段格式或取值错误 · ${issue.name}' : 'Invalid field: ${issue.name}',
  };
}

class ChatMemoryRecallCard extends StatelessWidget {
  const ChatMemoryRecallCard({
    super.key,
    required this.conversationId,
    required this.replyId,
  });

  final String conversationId;
  final String replyId;

  @override
  Widget build(BuildContext context) {
    final recorder = ChatRecallTraces.instance;
    return ListenableBuilder(
      listenable: recorder,
      builder: (context, _) {
        final trace = recorder.lookup(conversationId, replyId);
        if (trace == null) return const SizedBox.shrink();
        final l10n = AppLocalizations.of(context)!;
        final details = trace.details;
        final result = details.result;
        final retrieval = details.retrieval;
        final fallback =
            details.route.failure != null ||
            details.retrievalError ||
            (result?.embeddingFailed ?? false) ||
            (result?.unavailableTargets.isNotEmpty ?? false);
        final status = fallback
            ? 'ERROR'
            : retrieval == null || retrieval.lookups.isEmpty
            ? 'SKIP'
            : retrieval.tier.name.toUpperCase();
        final elapsed =
            details.routerTime + (details.retrievalTime ?? Duration.zero);
        final assembled = trace.assembledText.isEmpty
            ? 0
            : details.dispositions.values
                  .where((value) => value == 'assembled')
                  .length;
        final colors = Theme.of(context).colorScheme;
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: colors.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(color: colors.outlineVariant),
            ),
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
              key: ValueKey((
                'memory-recall',
                conversationId,
                replyId,
                trace.generationRunId,
              )),
              dense: true,
              leading: Icon(
                Icons.manage_search_outlined,
                size: 18,
                color: fallback ? colors.error : colors.onSurfaceVariant,
              ),
              title: Text(
                '${l10n.memoryRecallCard} · $status · $assembled · ${_duration(elapsed)}',
              ),
              childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!details.route.fast)
                  Text(
                    'Router · ${details.route.failure == null ? details.route.decision.name.toUpperCase() : 'ERROR'} · ${_duration(details.routerTime)}',
                  ),
                if (details.route.outputIssue case final issue?)
                  SelectableText(routerIssueText(context, issue))
                else if (details.route.reason.isNotEmpty)
                  SelectableText(details.route.reason),
                if (details.retrievalTime case final duration?)
                  Text('${l10n.memoryRecallQueries} · ${_duration(duration)}'),
                if (retrieval != null)
                  for (final lookup in retrieval.lookups)
                    SelectableText(
                      '${_channel(lookup.channel)} · ${lookup.query}',
                    ),
                if (details.route.diagnostic case final message?)
                  SelectableText(message),
                for (final message in result?.diagnostics ?? const <String>[])
                  SelectableText(message),
                for (final scan in result?.scans ?? const [])
                  RecallSimilarityPanel(scan: scan.toJson(detailed: true)),
                if (fallback)
                  Text(
                    [
                      l10n.memoryRecallDegraded,
                      if (details.route.failure case final failure?)
                        failure.name,
                      if (details.retrievalError) 'Retriever',
                      if (result?.embeddingFailed == true) 'Embedding',
                      for (final target
                          in result?.unavailableTargets ??
                              const <MemoryRouteTarget>{})
                        target.wireName,
                    ].join(' · '),
                  ),
                if (retrieval != null)
                  ExpansionTile(
                    dense: true,
                    tilePadding: EdgeInsets.zero,
                    title: Text(
                      '${l10n.memoryRecallCandidates} · ${retrieval.memories.length + retrieval.history.length}',
                    ),
                    children: [
                      for (final hit in retrieval.memories)
                        _candidate(
                          l10n,
                          details,
                          MemoryRouteTarget.globalMemory,
                          hit,
                        ),
                      for (final hit in retrieval.history)
                        _candidate(
                          l10n,
                          details,
                          MemoryRouteTarget.conversationHistory,
                          hit,
                          conversationId: hit.source.conversationId,
                        ),
                    ],
                  ),
                Text(
                  '${l10n.memoryRecallAssembled} · ${trace.assembledText.isEmpty ? 0 : estimateTokens(trace.assembledText)} tokens',
                ),
                if (trace.assembledText.isNotEmpty)
                  SelectableText(trace.assembledText),
              ],
            ),
          ),
        );
      },
    );
  }

  static String _duration(Duration duration) =>
      '${(duration.inMilliseconds / 1000).toStringAsFixed(2)} s';

  static String _channel(MemoryLookupChannel channel) => switch (channel) {
    MemoryLookupChannel.memoryKeyword => 'LIKE',
    MemoryLookupChannel.historyFts => 'FTS5',
    MemoryLookupChannel.embedding => 'Embedding',
  };

  static Widget _candidate(
    AppLocalizations l10n,
    ChatRecallDetails details,
    MemoryRouteTarget target,
    MemorySearchHit<Object> hit, {
    String? conversationId,
  }) {
    final disposition = switch (details.dispositions[(target, hit.id)]) {
      'assembled' => l10n.memoryRecallSelected,
      'duplicate' => l10n.memoryRecallDuplicate,
      'snapshot' => l10n.memoryRecallSnapshot,
      _ => l10n.memoryRecallBudget,
    };
    return ExpansionTile(
      dense: true,
      tilePadding: EdgeInsets.zero,
      title: Text(
        '${target == MemoryRouteTarget.globalMemory ? l10n.memoryRecallLongTerm : l10n.memoryRecallHistory} · $disposition',
      ),
      subtitle: Text(
        [
          hit.id,
          if (conversationId != null) conversationId,
          if (hit.channels.contains(MemorySearchChannel.keyword))
            '${target == MemoryRouteTarget.globalMemory ? 'LIKE' : 'FTS5'} ${(hit.keywordCoverage * 100).toStringAsFixed(0)}%',
          if (hit.semanticScore case final score?)
            'Embedding ${score.toStringAsFixed(3)}',
        ].join(' · '),
      ),
      children: [
        SelectableText(String.fromCharCodes(hit.text.runes.take(600))),
      ],
    );
  }
}

/// Render the same pre-filter statistics for a live reply and a saved log.
/// Build the potentially long score list lazily, only on demand.
class RecallSimilarityPanel extends StatelessWidget {
  const RecallSimilarityPanel({super.key, required this.scan, this.openSource});
  final Map<String, dynamic> scan;
  final void Function(String id)? openSource;

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    String fmt(Object? n) => n is num ? n.toStringAsFixed(3) : '—';
    final threshold = scan['threshold'];
    final count = scan['count'];
    final scores = scan['scores'];
    final label = zh ? '向量相似度' : 'Vector similarity';
    final summary = zh
        ? '最高 ${fmt(scan['max'])} · 平均 ${fmt(scan['mean'])}'
        : 'Max ${fmt(scan['max'])} · Mean ${fmt(scan['mean'])}';
    final passed = zh
        ? '门槛 ${fmt(threshold)} · ${scan['passed']} / $count 达标'
        : 'Cutoff ${fmt(threshold)} · ${scan['passed']} / $count passed';
    final limit = scan['limit'];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text('$label · $passed'),
      subtitle: Text(summary),
      trailing: scores is List && scores.isNotEmpty
          ? const Icon(Icons.chevron_right)
          : null,
      onTap: scores is! List || scores.isEmpty
          ? null
          : () => showDialog<void>(
              context: context,
              builder: (dialog) => AlertDialog(
                title: Text(label),
                content: SizedBox(
                  width: 460,
                  height: 420,
                  child: ListView.builder(
                    itemCount: scores.length,
                    itemBuilder: (_, i) {
                      final pair = scores[i];
                      if (pair is! List ||
                          pair.length != 2 ||
                          pair.first is! String ||
                          pair.last is! num) {
                        return const SizedBox.shrink();
                      }
                      final id = pair.first as String;
                      final score = pair.last as num;
                      final reason = threshold is num && score < threshold
                          ? (zh ? '低于门槛' : 'Below cutoff')
                          : limit is int && i >= limit
                          ? (zh ? '超出候选上限' : 'Outside candidate limit')
                          : (zh ? '向量候选' : 'Vector candidate');
                      return ListTile(
                        dense: true,
                        title: Text('${fmt(score)} · $reason'),
                        subtitle: Text(id),
                        onTap: openSource == null
                            ? null
                            : () => openSource!(id),
                      );
                    },
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: Text(
                      MaterialLocalizations.of(context).closeButtonLabel,
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
