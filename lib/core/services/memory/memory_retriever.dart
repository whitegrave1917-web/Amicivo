import '../../database/chat_database_repository.dart';
import '../../models/memory_entry.dart';
import '../../utils/token_estimator.dart';
import 'memory_retriever_config.dart';
import 'memory_router.dart';
import 'memory_tokenizer.dart';
import 'memory_vector_index.dart';

enum MemorySearchChannel { keyword, semantic }

class MemorySearchHit<T> {
  const MemorySearchHit({
    required this.id,
    required this.source,
    required this.text,
    required this.queries,
    required this.channels,
    required this.keywordCoverage,
    required this.semanticScore,
  });

  final String id;
  final T source;
  final String text;
  final List<String> queries;
  final Set<MemorySearchChannel> channels;
  final double keywordCoverage;
  final double? semanticScore;
}

class MemorySearchResult {
  const MemorySearchResult({
    this.memories = const [],
    this.historySnippets = const [],
    this.unavailableTargets = const {},
    this.embeddingFailed = false,
    this.estimatedTokens = 0,
  });

  final List<MemorySearchHit<MemoryEntry>> memories;
  final List<MemorySearchHit<ConversationSearchMatch>> historySnippets;
  final Set<MemoryRouteTarget> unavailableTargets;
  final bool embeddingFailed;
  final int estimatedTokens;
}

enum MemoryLookupChannel { memoryKeyword, historyFts, embedding }

typedef MemoryLookup = ({String query, MemoryLookupChannel channel});

typedef MemoryRetrievalDetails = ({
  MemoryRouteDecision tier,
  List<MemoryLookup> lookups,
  Map<MemoryLookupChannel, int> rawHits,
  List<MemorySearchHit<MemoryEntry>> memories,
  List<MemorySearchHit<ConversationSearchMatch>> history,
});

/// Executes only the targets authorized by the caller. No memory write,
/// document embedding or prompt construction is performed by a lookup.
class MemoryRetriever {
  const MemoryRetriever(
    this.repository, {
    this.vectorIndex,
    this.config = const MemoryRetrieverConfig(),
  });

  final ChatDatabaseRepository repository;
  final MemoryVectorIndex? vectorIndex;
  final MemoryRetrieverConfig config;

  Future<MemorySearchResult> retrieve(
    MemoryRoute route, {
    required Set<MemoryRouteTarget> allowedTargets,
    required bool allowPastConversationRecall,
    String? assistantId,
    String? conversationId,
    Set<String> excludedConversationIds = const {},
    void Function(MemoryRetrievalDetails)? onDetails,
    MemorySearchLimits? explicitLimits,
    bool includeAssistantMemories = false,
    Set<String> excludedMemoryIds = const {},
    MemoryType? memoryType,
    String Function(String text, List<String> tokens)? historyExcerpt,
    Future<List<ConversationSearchMatch>> Function(List<String>, int)?
    searchToolHistory,
  }) async {
    if (!route.shouldRetrieve) return const MemorySearchResult();
    final full =
        route.decision == MemoryRouteDecision.search &&
        route.confidence >= config.minSearchConfidence;
    final limits = explicitLimits ?? (full ? config.search : config.light);
    final memoryAssistantId = includeAssistantMemories ? assistantId : null;
    final lookups = <MemoryLookup>[];
    final rawHits = <MemoryLookupChannel, int>{};
    void countHits(MemoryLookupChannel channel, int count) {
      if (onDetails != null) {
        rawHits.update(
          channel,
          (previous) => previous + count,
          ifAbsent: () => count,
        );
      }
    }

    if (limits.maxResults <= 0 || limits.tokenBudget <= 0) {
      return const MemorySearchResult();
    }
    final targets = route.targets.toSet().intersection(allowedTargets);
    final unavailable = <MemoryRouteTarget>{
      if (targets.contains(MemoryRouteTarget.projectMemory))
        MemoryRouteTarget.projectMemory,
    };
    if (route.scope == MemoryRouteScope.project) {
      return MemorySearchResult(
        unavailableTargets: Set.unmodifiable(unavailable),
      );
    }
    final memories = <String, _Candidate<MemoryEntry>>{};
    final history = <String, _Candidate<ConversationSearchMatch>>{};
    var embeddingFailed = false;
    final historyAllowed =
        allowPastConversationRecall &&
        assistantId != null &&
        assistantId.isNotEmpty &&
        (searchToolHistory != null ||
            (conversationId != null && conversationId.isNotEmpty));
    if (targets.contains(MemoryRouteTarget.conversationHistory) &&
        !historyAllowed) {
      unavailable.add(MemoryRouteTarget.conversationHistory);
    }

    for (final query in route.queries.take(limits.maxQueries)) {
      final tokens = MemoryTokenizer.tokenize(query);
      if (targets.contains(MemoryRouteTarget.globalMemory) &&
          limits.memoryCandidates > 0) {
        if (tokens.isNotEmpty) {
          try {
            if (onDetails != null) {
              lookups.add((
                query: query,
                channel: MemoryLookupChannel.memoryKeyword,
              ));
            }
            final found = await repository.searchMemories(
              assistantId: memoryAssistantId,
              type: memoryType,
              tokens: tokens.map(MemoryTokenizer.escapeLike).toList(),
              matchAll: false,
              limit: limits.memoryCandidates,
            );
            countHits(MemoryLookupChannel.memoryKeyword, found.length);
            for (final entry in found) {
              _addKeyword(
                memories,
                entry.id,
                entry,
                entry.content,
                query,
                tokens,
              );
            }
          } catch (_) {
            unavailable.add(MemoryRouteTarget.globalMemory);
          }
        }
        final index = vectorIndex;
        if (index != null) {
          try {
            if (onDetails != null) {
              lookups.add((
                query: query,
                channel: MemoryLookupChannel.embedding,
              ));
            }
            final hits = await index.searchVisible(
              query,
              limit: limits.memoryCandidates,
              assistantId: memoryAssistantId,
              type: memoryType,
            );
            countHits(MemoryLookupChannel.embedding, hits.length);
            final current = {
              for (final entry in await repository.memoriesByIds(
                hits.map((hit) => hit.id).toList(),
              ))
                entry.id: entry,
            };
            for (final hit in hits) {
              final entry = current[hit.id];
              if (entry == null ||
                  (entry.scope != MemoryScope.global &&
                      (memoryAssistantId == null ||
                          entry.assistantId != memoryAssistantId)) ||
                  (memoryType != null && entry.type != memoryType) ||
                  entry.status != MemoryStatus.active ||
                  entry.content != hit.content) {
                continue;
              }
              final candidate = memories.putIfAbsent(
                entry.id,
                () => _Candidate(entry.id, entry, entry.content),
              );
              candidate.queries.add(query);
              candidate.semantic = (candidate.semantic ?? -1) > hit.score
                  ? candidate.semantic
                  : hit.score;
            }
          } catch (_) {
            embeddingFailed = true;
          }
        }
      }
      if (targets.contains(MemoryRouteTarget.conversationHistory) &&
          historyAllowed &&
          tokens.isNotEmpty &&
          limits.historyCandidates > 0) {
        try {
          if (onDetails != null) {
            lookups.add((
              query: query,
              channel: MemoryLookupChannel.historyFts,
            ));
          }
          final found = searchToolHistory != null
              ? await searchToolHistory(tokens, limits.historyCandidates)
              : await repository.searchConversationMatches(
                  tokens: tokens,
                  assistantId: assistantId,
                  excludeConversationId: conversationId,
                  excludedConversationIds: excludedConversationIds,
                  includeUnassignedAssistant: false,
                  limit: limits.historyCandidates,
                );
          countHits(MemoryLookupChannel.historyFts, found.length);
          for (final message in found) {
            final id = message.messageId;
            final text =
                (searchToolHistory == null
                        ? message.messageContent
                        : message.searchableText)
                    ?.trim();
            if (id == null ||
                text == null ||
                text.isEmpty ||
                (message.messageRole != 'user' &&
                    message.messageRole != 'assistant')) {
              continue;
            }
            final original = message.messageContent?.trim();
            final scoreText =
                original != null &&
                    tokens.any(MemoryEntry.normalizeContent(original).contains)
                ? original
                : text;
            _addKeyword(
              history,
              id,
              message,
              text,
              query,
              tokens,
              scoreText: scoreText,
            );
          }
        } catch (_) {
          unavailable.add(MemoryRouteTarget.conversationHistory);
        }
      }
    }

    final ranked = <_Candidate<Object>>[
      ...(memories.values
              .where((candidate) => !excludedMemoryIds.contains(candidate.id))
              .toList()
            ..sort(_compare))
          .take(limits.memoryCandidates),
      ...(history.values.toList()..sort(_compare)).take(
        limits.historyCandidates,
      ),
    ]..sort(_compare);
    final selectedMemories = <MemorySearchHit<MemoryEntry>>[];
    final selectedHistory = <MemorySearchHit<ConversationSearchMatch>>[];
    var remaining = limits.tokenBudget;
    for (final candidate in ranked) {
      if (selectedMemories.length + selectedHistory.length >=
              limits.maxResults ||
          remaining <= 12) {
        break;
      }
      final sourceText =
          candidate is _Candidate<ConversationSearchMatch> &&
              historyExcerpt != null
          ? historyExcerpt(
              candidate.text,
              MemoryTokenizer.tokenize(candidate.queries.first),
            )
          : candidate.text;
      final text = _excerpt(
        sourceText,
        (remaining - 12).clamp(0, config.maxTokensPerResult).toInt(),
      );
      if (text.isEmpty) continue;
      if (candidate is _Candidate<MemoryEntry>) {
        selectedMemories.add(candidate.hit(text));
      } else if (candidate is _Candidate<ConversationSearchMatch>) {
        selectedHistory.add(candidate.hit(text));
      }
      remaining -= estimateTokens(text) + 12;
    }
    if (onDetails != null) {
      onDetails((
        tier: full ? MemoryRouteDecision.search : MemoryRouteDecision.light,
        lookups: List.unmodifiable(lookups),
        rawHits: Map.unmodifiable(rawHits),
        memories: List.unmodifiable(
          memories.values.map((item) => item.hit(item.text)),
        ),
        history: List.unmodifiable(
          history.values.map((item) => item.hit(item.text)),
        ),
      ));
    }
    return MemorySearchResult(
      memories: List.unmodifiable(selectedMemories),
      historySnippets: List.unmodifiable(selectedHistory),
      unavailableTargets: Set.unmodifiable(unavailable),
      embeddingFailed: embeddingFailed,
      estimatedTokens: limits.tokenBudget - remaining,
    );
  }

  static void _addKeyword<T>(
    Map<String, _Candidate<T>> output,
    String id,
    T source,
    String text,
    String query,
    List<String> tokens, {
    String? scoreText,
  }) {
    final normalized = MemoryEntry.normalizeContent(scoreText ?? text);
    final hits = tokens.where(normalized.contains).length;
    if (hits == 0) return;
    final candidate = output.putIfAbsent(
      id,
      () => _Candidate(id, source, text),
    );
    final coverage = hits / tokens.length;
    if (coverage > candidate.keyword) candidate.keyword = coverage;
    candidate.queries.add(query);
  }

  static int _compare(_Candidate<Object> a, _Candidate<Object> b) {
    final tier = b.tier.compareTo(a.tier);
    if (tier != 0) return tier;
    final coverage = b.keyword.compareTo(a.keyword);
    if (coverage != 0) return coverage;
    // Quantize the similarity for a consistent total order and allow
    // importance to break ties among comparably relevant memories.
    final similarity = ((b.semantic ?? 0) * 100).floor().compareTo(
      ((a.semantic ?? 0) * 100).floor(),
    );
    if (similarity != 0) return similarity;
    final importance = b.importance.compareTo(a.importance);
    if (importance != 0) return importance;
    return a.id.compareTo(b.id);
  }

  static String _excerpt(String value, int budget) {
    final runes = value.runes.take(budget * 8).toList();
    var low = 0;
    var high = runes.length;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (estimateTokens(String.fromCharCodes(runes.take(mid))) <= budget) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return String.fromCharCodes(runes.take(low)).trim();
  }
}

class _Candidate<T> {
  _Candidate(this.id, this.source, this.text);
  final String id;
  final T source;
  final String text;
  final queries = <String>{};
  double keyword = 0;
  double? semantic;

  int get tier => semantic != null && keyword > 0
      ? 3
      : semantic != null || keyword == 1
      ? 2
      : 1;

  int get importance => source is MemoryEntry
      ? ((source as MemoryEntry).metadata.effectiveImportance ??
                MemoryImportance.normal)
            .index
      : MemoryImportance.normal.index;

  MemorySearchHit<T> hit(String excerpt) => MemorySearchHit(
    id: id,
    source: source,
    text: excerpt,
    queries: List.unmodifiable(queries),
    channels: Set.unmodifiable({
      if (keyword > 0) MemorySearchChannel.keyword,
      if (semantic != null) MemorySearchChannel.semantic,
    }),
    keywordCoverage: keyword,
    semanticScore: semantic,
  );
}
