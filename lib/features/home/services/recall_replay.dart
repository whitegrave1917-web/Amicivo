part of 'chat_memory_recall.dart';

/// Freeze only references, excerpt boundaries and digests. A deleted or edited
/// source cannot be recovered from this data. Never store a second copy of
/// private messages or the whole prompt in a message's extras.
final class RecallReplay {
  final blocks = <String, String>{};
  final memoryIds = <String>{};
  final historyIds = <String>{};
  final texts = <String>{};
  final _captured = <Map<String, Object>>[];
  final _frozen = <String>{};
  static String _digest(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  void capture(
    String id,
    String excerpt,
    String line, {
    String? title,
    String? sourceContent,
  }) {
    _captured.add({
      'id': id,
      'length': excerpt.length,
      'digest': _digest(line),
      if (title != null) 'title': title,
      if (sourceContent != null) 'source': _digest(sourceContent),
    });
  }

  Future<void> save(
    ChatDatabaseRepository? db,
    Conversation conversation,
    Assistant assistant,
    ChatMessage user,
    bool chinese,
  ) async {
    if (db == null ||
        _captured.isEmpty ||
        conversation.isGroupConversation ||
        conversation.assistantId != assistant.id ||
        user.role != 'user') {
      return;
    }
    try {
      await db.freezeRecall(conversation.id, user.id, {
        'assistant': assistant.id,
        'input': _digest(user.content),
        'zh': chinese,
        'items': _captured,
      });
    } catch (e) {
      debugPrint('Recall freeze unavailable: ${e.runtimeType}');
    }
  }

  bool hasSnapshot(String id) => _frozen.contains(id);

  static Future<RecallReplay> load({
    required ChatDatabaseRepository? db,
    required Conversation? conversation,
    required Assistant? assistant,
    required MemoryRecallMode mode,
    required List<ChatMessage> messages,
    required List<Map<String, dynamic>> api,
  }) async {
    final replay = RecallReplay();
    if (db == null ||
        conversation == null ||
        assistant == null ||
        conversation.isGroupConversation ||
        conversation.assistantId != assistant.id ||
        mode == MemoryRecallMode.off) {
      return replay;
    }
    final allowMemory =
        assistant.enableMemory && assistant.autoRecallLongTermMemory;
    final allowHistory =
        mode == MemoryRecallMode.smart && assistant.allowPastConversationRecall;
    if (!allowMemory && !allowHistory) return replay;
    final inputs = {
      for (final m in messages)
        if (m.role == 'user' && _isConversationText(m)) m.id: m,
    };
    final owners = <String>[];
    for (final m in api) {
      final id = m[multimodalInternalRevisionIdKey];
      if (id is String &&
          inputs.containsKey(id) &&
          m[imageContextOwnerKey] == id) {
        owners.add(id);
      }
      if (m[memorySnapshotIdsKey] case final Set<String> fixed) {
        replay.memoryIds.addAll(fixed);
      }
    }
    try {
      final rows = await db.readRecall(conversation.id, owners);
      final memory = <String>{}, history = <String>{};
      final valid = <(String, bool, List)>[];
      for (final entry in rows.entries) {
        if (entry.value case {
          'assistant': String owner,
          'input': String input,
          'zh': bool zh,
          'items': List items,
        }) {
          if (owner != assistant.id ||
              input != _digest(inputs[entry.key]!.content)) {
            continue;
          }
          replay._frozen.add(entry.key);
          valid.add((entry.key, zh, items));
          for (final item in items) {
            if (item case {'id': String id}) {
              if (item['title'] is String) {
                if (allowHistory) history.add(id);
              } else if (allowMemory) {
                memory.add(id);
              }
            }
          }
        }
      }
      final memories = {
        for (final m in await db.memoriesByIds(memory.toList()))
          if (m.status == MemoryStatus.active &&
              (m.scope == MemoryScope.global ||
                  (assistant.usesCoreMemorySelection &&
                      m.assistantId == assistant.id)))
            m.id: m,
      };
      final past = await db.recallHistorySources(
        assistant.id,
        history.toList(),
      );
      for (final (owner, zh, items) in valid) {
        final lines = <String>[];
        for (final item in items) {
          if (item case {
            'id': String id,
            'length': int length,
            'digest': String digest,
          }) {
            final title = item['title'];
            final isHistory = title is String;
            final ids = isHistory ? replay.historyIds : replay.memoryIds;
            if (ids.contains(id)) continue;
            final source = isHistory
                ? past[id]?.text.trim()
                : memories[id]?.content;
            if (source == null || length <= 0 || length > source.length) {
              continue;
            }
            if (!isHistory && _digest(source) != item['source']) {
              continue;
            }
            final text = _recallText(source.substring(0, length));
            final line = isHistory
                ? _historyLine(past[id]!.role, title, text)
                : _memoryLine(memories[id]!, text);
            if (_digest(line) != digest || !replay.texts.add(text)) continue;
            ids.add(id);
            lines.add(line);
          }
        }
        if (lines.isNotEmpty) replay.blocks[owner] = _wrapRecall(lines, zh);
      }
    } catch (e) {
      debugPrint('Recall replay unavailable: ${e.runtimeType}');
    }
    return replay;
  }

  void attach(
    List<Map<String, dynamic>> api, {
    required bool separateMessage,
    required bool contentBlock,
  }) {
    for (final e in blocks.entries) {
      applyChatMemoryRecall(
        api,
        userId: e.key,
        text: e.value,
        separateMessage: separateMessage,
        contentBlock: contentBlock,
      );
    }
  }
}
