import '../../database/chat_database_repository.dart';
import '../../models/memory_entry.dart';
import '../../models/user_profile_field.dart';
import '../../utils/token_estimator.dart';
import 'memory_block_builder.dart';
import 'memory_prompts.dart';
import 'memory_context.dart';

typedef MemorySnapshotState = ({
  String prefix,
  String hash,
  bool isEmpty,
  MemoryContext context,
});

/// The same effective profile and memory blocks for requests and usage caches.
Future<MemorySnapshotState> readMemorySnapshot({
  required ChatDatabaseRepository repository,
  required String assistantId,
  required MemoryPromptLang lang,
  required int maxItems,
  required Set<MemoryType> fullInjectionTypes,
  bool includeProfile = true,
  int? coreLimit,
  int coreTokenBudget = 240,
}) async {
  final data = await repository.readMemorySnapshotData(
    assistantId: assistantId,
  );
  final fields = includeProfile ? data.profile : const <UserProfileField>[];
  final visible = coreLimit == null
      ? data.memories
      : selectCoreMemories(
          data.memories,
          lang: lang,
          limit: coreLimit,
          tokenBudget: coreTokenBudget,
        );
  final totals = <MemoryType, int>{};
  for (final entry in visible) {
    totals.update(entry.type, (count) => count + 1, ifAbsent: () => 1);
  }
  final profileBlock = !includeProfile
      ? ''
      : MemoryBlockBuilder.buildProfileBlock(fields: fields, lang: lang);
  final memoryBlock = coreLimit == null
      ? MemoryBlockBuilder.buildMemoryBlock(
          visible: visible,
          totalByType: totals,
          lang: lang,
          maxItems: maxItems,
          fullInjectionTypes: fullInjectionTypes,
        )
      : _renderCoreMemories(visible, lang);
  final context = MemoryContext(
    assistantId: assistantId,
    blocks: [
      for (final field in fields)
        if (field.value.trim().isNotEmpty)
          MemoryContextBlock(
            source: MemoryContextSource.profile,
            scope: MemoryScope.global,
            content: field.value,
            recordId: field.key,
            origin: field.source,
            updatedAt: field.updatedAt,
          ),
      for (final entry in visible)
        MemoryContextBlock(
          source: MemoryContextSource.memory,
          scope: entry.scope,
          assistantId: entry.assistantId,
          content: entry.content,
          recordId: entry.id,
          origin: entry.source,
          type: entry.type,
          updatedAt: entry.updatedAt,
        ),
    ],
  );
  return (
    context: context,
    prefix: MemoryBlockBuilder.buildFullSnapshotPrefix(
      profileBlock,
      memoryBlock,
      lang,
    ),
    hash: MemoryBlockBuilder.hashBlocks(profileBlock, memoryBlock),
    isEmpty:
        visible.isEmpty && fields.every((field) => field.value.trim().isEmpty),
  );
}

String _renderCoreMemories(List<MemoryEntry> entries, MemoryPromptLang lang) =>
    entries.isEmpty
    ? ''
    : MemoryBlockBuilder.buildMemoryBlock(
        visible: entries,
        totalByType: const {},
        lang: lang,
        maxItems: entries.length,
      );

List<MemoryEntry> selectCoreMemories(
  List<MemoryEntry> visible, {
  required MemoryPromptLang lang,
  required int limit,
  required int tokenBudget,
}) {
  final ranked =
      visible
          .where(
            (entry) =>
                !entry.pinned &&
                entry.status == MemoryStatus.active &&
                entry.metadata.effectiveImportance == MemoryImportance.high &&
                entry.metadata.stability != MemoryStability.temporary,
          )
          .toList()
        ..sort((a, b) {
          final stable =
              (b.metadata.stability == MemoryStability.stable ? 1 : 0)
                  .compareTo(
                    a.metadata.stability == MemoryStability.stable ? 1 : 0,
                  );
          if (stable != 0) return stable;
          final verified =
              (b.metadata.lastVerifiedAt?.microsecondsSinceEpoch ?? 0)
                  .compareTo(
                    a.metadata.lastVerifiedAt?.microsecondsSinceEpoch ?? 0,
                  );
          return verified == 0 ? a.id.compareTo(b.id) : verified;
        });
  final selected = <MemoryEntry>[];
  for (final entry in ranked) {
    if (selected.length >= limit) break;
    if (estimateTokens(_renderCoreMemories([...selected, entry], lang)) <=
        tokenBudget) {
      selected.add(entry);
    }
  }
  // Explicit pins are independent of automatic core selection and its budget.
  return [
    ...visible.where((e) => e.pinned && e.status == MemoryStatus.active),
    ...selected,
  ];
}
