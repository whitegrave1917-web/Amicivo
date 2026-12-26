import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../models/memory_entry.dart';

const memorySnapshotIdsKey = '_cuplivoMemorySnapshotIds';

enum MemoryContextSource { profile, memory, frozenSnapshot }

/// Content and provenance are independent from chat message revisions.
final class MemoryContextBlock {
  const MemoryContextBlock({
    required this.source,
    required this.scope,
    required this.content,
    this.assistantId,
    this.recordId,
    this.origin,
    this.type,
    this.updatedAt,
  });

  final MemoryContextSource source;
  final MemoryScope? scope;
  final String content;
  final String? assistantId;
  final String? recordId;
  final MemorySource? origin;
  final MemoryType? type;
  final DateTime? updatedAt;
}

final class MemoryContext {
  MemoryContext({
    required this.assistantId,
    required Iterable<MemoryContextBlock> blocks,
  }) : blocks = List.unmodifiable(blocks);

  final int formatVersion = 1;
  final String assistantId;
  final List<MemoryContextBlock> blocks;

  /// Historical frozen prompts do not expose their original scopes.
  factory MemoryContext.fromFrozenSnapshot({
    required String assistantId,
    required String prefix,
  }) => MemoryContext(
    assistantId: assistantId,
    blocks: [
      MemoryContextBlock(
        source: MemoryContextSource.frozenSnapshot,
        scope: null,
        content: prefix,
      ),
    ],
  );

  bool get isEmpty => blocks.isEmpty;

  /// Complete digest of content and provenance, independent of wire formatting.
  String get contentVersion => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            for (final block in blocks)
              [
                block.source.name,
                block.scope?.name,
                block.assistantId,
                block.recordId,
                block.origin?.name,
                block.type?.name,
                block.updatedAt?.toIso8601String(),
                block.content,
              ],
          ]),
        ),
      )
      .toString();
}

final class MemoryCarrier {
  const MemoryCarrier({required this.revisionId, required this.prefix});
  final String revisionId;
  final String prefix;
}

final class MemorySnapshotPlan {
  const MemorySnapshotPlan({
    required this.prefix,
    required this.injectIntoId,
    required this.staleCarrierIds,
    this.selectedMemoryIds = const {},
  });

  final String prefix;
  final String? injectIntoId;
  final Set<String> staleCarrierIds;
  final Set<String> selectedMemoryIds;

  static const none = MemorySnapshotPlan(
    prefix: '',
    injectIntoId: null,
    staleCarrierIds: {},
  );
}

/// A null context represents an unavailable read. It must not erase history.
MemorySnapshotPlan planMemorySnapshot({
  required MemoryContext? context,
  required bool enabled,
  required List<MemoryCarrier> carriers,
  required String? lastUserId,
  required String? renderedPrefix,
}) {
  if (!enabled) {
    return MemorySnapshotPlan(
      prefix: '',
      injectIntoId: null,
      staleCarrierIds: {for (final carrier in carriers) carrier.revisionId},
    );
  }
  if (context == null || renderedPrefix == null) return MemorySnapshotPlan.none;

  final wanted = context.isEmpty ? '' : renderedPrefix;
  final selectedMemoryIds = {
    for (final block in context.blocks)
      if (block.source == MemoryContextSource.memory && block.recordId != null)
        block.recordId!,
  };
  String? live;
  for (final carrier in carriers) {
    if (carrier.prefix == wanted) {
      live = carrier.revisionId;
      break;
    }
  }
  if (live != null) {
    return MemorySnapshotPlan(
      prefix: wanted,
      selectedMemoryIds: selectedMemoryIds,
      injectIntoId: null,
      staleCarrierIds: {
        for (final carrier in carriers)
          if (carrier.revisionId != live) carrier.revisionId,
      },
    );
  }
  return MemorySnapshotPlan(
    prefix: wanted,
    selectedMemoryIds: selectedMemoryIds,
    injectIntoId: wanted.isEmpty || lastUserId == null || lastUserId.isEmpty
        ? null
        : lastUserId,
    staleCarrierIds: {for (final carrier in carriers) carrier.revisionId},
  );
}
