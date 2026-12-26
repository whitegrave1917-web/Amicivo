import 'dart:io';

import '../../../core/database/chat_database_repository.dart';
import '../../../core/models/memory_entry.dart';
import '../../../core/services/memory/memory_retriever.dart';
import '../../../core/services/memory/memory_router.dart';
import '../../../core/services/network/local_event_log.dart';
import '../../../core/utils/token_estimator.dart';
import 'chat_memory_recall.dart';

typedef RecallLogRow = Map<String, dynamic>;

/// A separate, bounded stream under the existing local logs directory.
class MemoryRecallLogs {
  MemoryRecallLogs({Future<Directory> Function()? directory})
    : _log = LocalEventLog('memory-recall', directory: directory);

  static final instance = MemoryRecallLogs();
  final LocalEventLog _log;

  void record(
    String conversationId,
    String replyId,
    ChatRecallTrace trace, {
    required bool detailed,
  }) => _log.record(
    (time) =>
        encode(conversationId, replyId, trace, time: time, detailed: detailed),
  );

  Future<List<RecallLogRow>> read() => _log.read();

  Future<void> clear() => _log.clear();
  static RecallLogRow encode(
    String conversationId,
    String replyId,
    ChatRecallTrace trace, {
    required DateTime time,
    required bool detailed,
  }) {
    final details = trace.details;
    final result = details.result;
    final retrieval = details.retrieval;
    final fallback =
        details.route.failure != null ||
        details.retrievalError ||
        (result?.embeddingFailed ?? false) ||
        (result?.unavailableTargets.isNotEmpty ?? false);
    final sources = <Map<String, Object?>>[];
    final counts = {
      for (final channel in MemoryLookupChannel.values) channel.name: [0, 0, 0],
    };
    for (final lookup in retrieval?.lookups ?? const <MemoryLookup>[]) {
      counts[lookup.channel.name]![0]++;
    }
    for (final entry
        in retrieval?.rawHits.entries ??
            const <MapEntry<MemoryLookupChannel, int>>[]) {
      counts[entry.key.name]![1] = entry.value;
    }
    final ranked = {
      for (final hit in result?.memories ?? const [])
        (MemoryRouteTarget.globalMemory, hit.id),
      for (final hit in result?.historySnippets ?? const [])
        (MemoryRouteTarget.conversationHistory, hit.id),
    };
    var assembledCount = 0;
    void add(
      MemorySearchHit<Object> hit,
      MemoryRouteTarget target, {
      String? chatId,
    }) {
      final disposition = details.dispositions[(target, hit.id)];
      final assembled =
          trace.assembledText.isNotEmpty && disposition == 'assembled';
      final channels = [
        if (hit.channels.contains(MemorySearchChannel.keyword))
          target == MemoryRouteTarget.globalMemory
              ? MemoryLookupChannel.memoryKeyword
              : MemoryLookupChannel.historyFts,
        if (hit.channels.contains(MemorySearchChannel.semantic))
          MemoryLookupChannel.embedding,
      ];
      for (final channel in channels) {
        if (ranked.contains((target, hit.id))) counts[channel.name]![2]++;
      }
      if (assembled) assembledCount++;
      sources.add({
        'target': target.wireName,
        'id': hit.id,
        if (chatId != null) 'conversationId': chatId,
        'outcome': assembled
            ? 'assembled'
            : disposition == 'assembled'
            ? 'notApplied'
            : disposition ?? 'outsideBudget',
        'channels': [for (final channel in channels) channel.name],
        if (detailed) 'keywordCoverage': hit.keywordCoverage,
        if (hit.semanticScore != null) 'semanticScore': hit.semanticScore,
      });
    }

    if (retrieval != null) {
      for (final hit in retrieval.memories) {
        add(hit, MemoryRouteTarget.globalMemory);
      }
      for (final hit in retrieval.history) {
        add(
          hit,
          MemoryRouteTarget.conversationHistory,
          chatId: hit.source.conversationId,
        );
      }
    }
    // Explicit allowlist. Model-generated queries, reasons, retrieved text and
    // assembled input can contain user text or credentials and stay in memory.
    return {
      'v': 1,
      'time': time.toIso8601String(),
      'conversationId': conversationId,
      'replyId': replyId,
      if (trace.generationRunId != null) 'runId': trace.generationRunId,
      'decision': details.route.failure == null
          ? details.route.decision.name
          : 'error',
      'status': fallback
          ? 'ERROR'
          : retrieval == null || retrieval.lookups.isEmpty
          ? 'SKIP'
          : retrieval.tier.name.toUpperCase(),
      'fallback': fallback,
      'degraded': fallback && (retrieval?.rawHits.isNotEmpty ?? false),
      if (details.route.fast) 'fast': true,
      'routerMs': details.routerTime.inMilliseconds,
      if (details.retrievalTime case final duration?)
        'retrievalMs': duration.inMilliseconds,
      'injectedTokens': trace.assembledText.isEmpty
          ? 0
          : estimateTokens(trace.assembledText),
      'counts': counts,
      'uniqueCandidates':
          (retrieval?.memories.length ?? 0) + (retrieval?.history.length ?? 0),
      'selectedMemories': result?.memories.length ?? 0,
      'selectedHistory': result?.historySnippets.length ?? 0,
      'assembledCount': assembledCount,
      'sources': sources,
      if (result != null && result.scans.isNotEmpty)
        'vectorScans': [
          for (final scan in result.scans) scan.toJson(detailed: detailed),
        ],
      'diagnostics': [
        if (details.route.diagnostic case final message?) message,
        ...?result?.diagnostics,
      ],
      if (details.route.outputIssue case final issue?)
        'routerIssue': issue.name,
      'errors': [
        if (details.route.failure case final failure?) failure.name,
        if (details.retrievalError) 'retrievalFailed',
        if (result?.embeddingFailed == true) 'embeddingFailed',
        for (final target
            in result?.unavailableTargets ?? const <MemoryRouteTarget>{})
          target.wireName,
      ],
      if (detailed) ...{
        if (!details.route.fast) 'confidence': details.route.confidence,
        'scope': details.route.scope.name,
        'targets': [
          for (final target in details.route.targets) target.wireName,
        ],
        'plannedQueries': details.route.queries.length,
      },
    };
  }

  static Future<String?> currentSource(
    ChatDatabaseRepository repository,
    RecallLogRow source,
  ) async {
    final id = source['id'];
    if (id is! String || id.isEmpty) return null;
    switch (source['target']) {
      case 'global_memory':
        final entries = await repository.memoriesByIds([id]);
        final entry = entries.firstOrNull;
        return entry?.scope == MemoryScope.global ? entry?.content : null;
      case 'conversation_history':
        final message = await repository.getMessage(id);
        if (message != null &&
            message.conversationId == source['conversationId']) {
          return message.content;
        }
    }
    return null;
  }
}
