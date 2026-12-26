import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../database/chat_database_repository.dart';
import '../../models/assistant.dart';
import '../../models/workspace_binding.dart';
import '../../utils/token_estimator.dart';
import '../../../utils/utf16_safe_cut.dart';
import 'memory_retriever.dart';
import 'memory_router.dart';

typedef _Revision = ({String id, int clock, bool streaming});

/// Store with the digest only after successful generation. No raw text.
final class DigestCursor {
  const DigestCursor._(this.count, this.offset, this.signature);
  final int count;
  // Unicode scalar offset inside the next partially read message.
  final int offset;
  final String signature;

  Map<String, Object> toJson() => {
    'count': count,
    'offset': offset,
    'signature': signature,
  };

  static DigestCursor? parse(Object? value) {
    if (value case {
      'count': int count,
      'offset': int offset,
      'signature': String hash,
    }) {
      if (count >= 0 && offset >= 0 && hash.length == 64) {
        return DigestCursor._(count, offset, hash);
      }
    }
    return null;
  }
}

typedef DigestBatch = ({
  String conversationId,
  List<String> lines,
  DigestCursor next,
  bool hasMore,
  bool restarted,
});

/// Reads original text, independently of the lossy per-chat summary cursor.
/// One reader is confined to one assistant and workspace.
final class DigestReader {
  DigestReader(
    this.db, {
    required this.assistant,
    required this.workspaceId,
    required this.isTemporary,
  });
  final ChatDatabaseRepository db;
  final Assistant? Function() assistant;
  final String? workspaceId;
  final bool Function(String) isTemporary;

  Future<String?> _owner(String id) async {
    final c = await db.getConversation(id);
    final a = assistant();
    if (a == null ||
        !a.allowPastConversationRecall ||
        !a.generateConversationSummary ||
        c == null ||
        c.assistantId != a.id ||
        c.isGroupConversation ||
        c.summaryExcluded ||
        isTemporary(id) ||
        c.extras[WorkspaceBinding.keyId] != workspaceId) {
      return null;
    }
    return a.id;
  }

  DigestCursor _cursor(
    String owner,
    String id,
    List<_Revision> rows,
    int count,
    int offset,
  ) {
    final data = jsonEncode([
      'digest.v1',
      owner,
      workspaceId,
      id,
      count,
      offset,
      for (final r in rows.take(count + (offset > 0 ? 1 : 0))) [r.id, r.clock],
    ]);
    return DigestCursor._(
      count,
      offset,
      sha256.convert(utf8.encode(data)).toString(),
    );
  }

  bool _matches(
    String owner,
    String id,
    List<_Revision> rows,
    DigestCursor cursor,
  ) =>
      cursor.count + (cursor.offset > 0 ? 1 : 0) <= rows.length &&
      _cursor(owner, id, rows, cursor.count, cursor.offset).signature ==
          cursor.signature;

  /// Check again after slow model calls. Appended turns stay unread.
  Future<bool> isCurrent(String id, DigestCursor cursor) async {
    final owner = await _owner(id);
    if (owner == null) return false;
    final rows = await db.digestRevisions(id);
    return _matches(owner, id, rows, cursor) && await _owner(id) == owner;
  }

  /// An investigator may search within an authorized thread, never widen the
  /// query to all chats by omitting the conversation ID.
  Future<List<({String messageId, String role, String excerpt})>> search(
    String id,
    String query,
  ) async {
    final owner = await _owner(id);
    if (owner == null || id.isEmpty || query.trim().isEmpty) return const [];
    const target = MemoryRouteTarget.conversationHistory;
    final retriever = MemoryRetriever(db);
    final result = await retriever.retrieve(
      MemoryRoute.explicitSearch(query, target),
      allowedTargets: const {target},
      allowPastConversationRecall: true,
      assistantId: owner,
      explicitLimits: retriever.config.toolLimits(6),
      searchToolHistory: (tokens, limit) => db.searchConversationMatches(
        tokens: tokens,
        conversationId: id,
        assistantId: owner,
        includeUnassignedAssistant: false,
        limit: limit,
      ),
    );
    if (await _owner(id) != owner) return const [];
    return [
      for (final hit in result.historySnippets)
        if (hit.source.conversationId == id)
          (messageId: hit.id, role: hit.source.messageRole!, excerpt: hit.text),
    ];
  }

  /// Neighbours follow selected dialogue order, not raw revision order.
  Future<List<String>> context(
    String id,
    String messageId, {
    int radius = 3,
  }) async {
    final owner = await _owner(id);
    if (owner == null) return const [];
    final rows = await db.digestRevisions(id);
    final index = rows.indexWhere((r) => r.id == messageId);
    if (index < 0) return const [];
    final n = radius.clamp(0, 5);
    final start = (index - n).clamp(0, index);
    final end = (index + n + 1).clamp(0, rows.length);
    final window = rows.sublist(start, end);
    if (window.any((r) => r.streaming)) return const [];
    final messages = await db.getMessageTexts([for (final r in window) r.id]);
    final cursor = _cursor(owner, id, rows, end, 0);
    if (!await isCurrent(id, cursor)) return const [];
    return [
      for (final m in messages)
        if (m.text.trim().isNotEmpty)
          jsonEncode({
            'id': m.id,
            'role': m.role,
            'text': truncateHeadTailUtf16Safe(m.text, 1200, marker: '…'),
          }),
    ];
  }

  /// Recheck the persisted scope before offering a conversation to the agent.
  Future<bool> permits(String id, String assistantId) async =>
      id.isNotEmpty &&
      assistantId.isNotEmpty &&
      await _owner(id) == assistantId;

  /// Snapshot the selected history before a follow-up tool reads text.
  Future<DigestCursor?> checkpoint(String id, String assistantId) async {
    if (!await permits(id, assistantId)) return null;
    final rows = await db.digestRevisions(id);
    if (rows.any((r) => r.streaming)) return null;
    return _cursor(assistantId, id, rows, rows.length, 0);
  }

  // Count the same selected revisions as read(), without loading message bodies.
  Future<({int done, int total, bool streaming, bool partial})> progress(
    String id,
    DigestCursor? after,
  ) async {
    final rows = await db.digestRevisions(id);
    final owner = assistant()?.id;
    final valid =
        owner != null && after != null && _matches(owner, id, rows, after);
    return (
      done: valid ? after.count : 0,
      total: rows.length,
      streaming: rows.any((r) => r.streaming),
      partial: valid && after.offset > 0,
    );
  }

  Future<DigestBatch?> read(
    String id, {
    DigestCursor? after,
    int budget = 12000,
    int maxMessages = 60,
  }) async {
    if (budget < 128 || maxMessages < 1) {
      throw ArgumentError('Invalid digest limits');
    }
    final owner = await _owner(id);
    if (owner == null) return null;
    final rows = await db.digestRevisions(id);
    if (rows.any((r) => r.streaming)) return null;
    final restarted = after != null && !_matches(owner, id, rows, after);
    // An invalid prefix replaces the old source, never append to it.
    if (restarted) after = null;
    var index = after?.count ?? 0;
    var offset = after?.offset ?? 0;
    if (index == rows.length && !restarted) return null;
    final stop = (index + maxMessages).clamp(0, rows.length);
    final lines = <String>[];
    var remaining = budget;
    outer:
    while (index < stop) {
      final ids = rows
          .skip(index)
          .take((stop - index).clamp(1, 8))
          .map((r) => r.id)
          .toList();
      final messages = await db.getMessageTexts(ids);
      if (messages.length != ids.length) return null;
      for (final m in messages) {
        if (m.isStreaming || m.id != rows[index].id) return null;
        if (m.text.trim().isEmpty) {
          index++;
          continue;
        }
        String encode(String body) => jsonEncode({
          'id': m.id,
          'role': m.role,
          'offset': offset,
          'text': body,
        });
        final runes = m.text.runes
            .skip(offset)
            .take(remaining * 8 + 1)
            .toList();
        if (runes.isEmpty) return null;
        var size = runes.length;
        var line = encode(String.fromCharCodes(runes));
        var cost = estimateTokens(line) + 1;
        if (cost > remaining && lines.isNotEmpty) break outer;
        while (cost > remaining && size > 1) {
          size = (size * remaining ~/ cost).clamp(1, size - 1);
          line = encode(String.fromCharCodes(runes, 0, size));
          cost = estimateTokens(line) + 1;
        }
        if (cost > remaining) {
          throw StateError('Digest budget cannot fit a message header');
        }
        lines.add(line);
        final partial =
            size < runes.length ||
            (runes.length == remaining * 8 + 1 &&
                m.text.runes.skip(offset + size).isNotEmpty);
        if (partial) {
          offset += size;
          break outer;
        }
        offset = 0;
        index++;
        remaining -= cost;
        if (remaining < 32) break outer;
      }
    }
    final next = _cursor(owner, id, rows, index, offset);
    if (!await isCurrent(id, next)) return null;
    return (
      conversationId: id,
      lines: List<String>.unmodifiable(lines),
      next: next,
      hasMore: index < rows.length,
      restarted: restarted,
    );
  }
}
