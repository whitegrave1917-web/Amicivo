class MemorySearchLimits {
  const MemorySearchLimits({
    required this.maxQueries,
    required this.memoryCandidates,
    required this.historyCandidates,
    required this.maxResults,
    required this.tokenBudget,
  }) : assert(maxQueries > 0),
       assert(memoryCandidates >= 0),
       assert(historyCandidates >= 0),
       assert(maxResults >= 0),
       assert(tokenBudget >= 0);

  final int maxQueries;
  final int memoryCandidates;
  final int historyCandidates;
  final int maxResults;
  final int tokenBudget;
}

class MemoryRetrieverConfig {
  const MemoryRetrieverConfig({
    this.fast = const MemorySearchLimits(
      maxQueries: 1,
      memoryCandidates: 10,
      historyCandidates: 0,
      maxResults: 5,
      tokenBudget: 500,
    ),
    this.fastTimeout = const Duration(seconds: 2),
    this.light = const MemorySearchLimits(
      maxQueries: 1,
      memoryCandidates: 8,
      historyCandidates: 8,
      maxResults: 4,
      tokenBudget: 600,
    ),
    this.search = const MemorySearchLimits(
      maxQueries: 4,
      memoryCandidates: 24,
      historyCandidates: 24,
      maxResults: 10,
      tokenBudget: 1600,
    ),
    this.embeddingThreshold = 0.8,
    this.quickThreshold = defaultQuickThreshold,
    this.toolSearch = const MemorySearchLimits(
      maxQueries: 1,
      memoryCandidates: 24,
      historyCandidates: 24,
      maxResults: 20,
      tokenBudget: 2400,
    ),
    this.minSearchConfidence = 0.65,
    this.maxTokensPerResult = 256,
    this.embeddingBatchSize = 8,
    this.vectorCapacity = 2000,
    this.embeddingTimeout = const Duration(seconds: 4),
    this.indexInterval = const Duration(minutes: 1),
  }) : assert(quickThreshold >= 0 && quickThreshold <= 1),
       assert(embeddingThreshold >= 0 && embeddingThreshold <= 1),
       assert(minSearchConfidence >= 0 && minSearchConfidence <= 1),
       assert(maxTokensPerResult > 0),
       assert(embeddingBatchSize > 0),
       assert(vectorCapacity > 0);

  final MemorySearchLimits fast;
  final Duration fastTimeout;
  final MemorySearchLimits light;
  final MemorySearchLimits search;
  final MemorySearchLimits toolSearch;

  MemorySearchLimits toolLimits(int requestedResults) => MemorySearchLimits(
    maxQueries: toolSearch.maxQueries,
    memoryCandidates: toolSearch.memoryCandidates,
    historyCandidates: toolSearch.historyCandidates,
    maxResults: requestedResults.clamp(0, toolSearch.maxResults),
    tokenBudget: toolSearch.tokenBudget,
  );

  static const defaultQuickThreshold = 0.65;
  final double quickThreshold;
  final double embeddingThreshold;
  final double minSearchConfidence;
  final int maxTokensPerResult;
  final int embeddingBatchSize;
  final int vectorCapacity;
  final Duration embeddingTimeout;
  final Duration indexInterval;
}
