import 'package:flutter/material.dart';

import '../../../core/services/memory/memory_retriever.dart';
import '../../../core/services/memory/memory_router.dart';
import '../../../core/utils/token_estimator.dart';
import '../../../l10n/app_localizations.dart';
import '../../home/services/chat_memory_recall.dart';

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
                Text(
                  'Router · ${details.route.failure == null ? details.route.decision.name.toUpperCase() : 'ERROR'} · ${_duration(details.routerTime)}',
                ),
                if (details.route.reason.isNotEmpty)
                  SelectableText(details.route.reason),
                if (details.retrievalTime case final duration?)
                  Text('${l10n.memoryRecallQueries} · ${_duration(duration)}'),
                if (retrieval != null)
                  for (final lookup in retrieval.lookups)
                    SelectableText(
                      '${_channel(lookup.channel)} · ${lookup.query}',
                    ),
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
