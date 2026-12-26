import 'dart:async';
import 'dart:convert';

import '../../models/conversation.dart';
import '../../models/memory_entry.dart';
import '../../models/usage_event.dart';
import '../../models/workspace_binding.dart';
import '../../providers/assistant_provider.dart';
import '../../providers/settings_provider.dart';
import '../chat/chat_service.dart';
import '../../utils/token_estimator.dart';
import '../../../utils/utf16_safe_cut.dart';
import '../api/chat_api_service.dart';
import 'digest_reader.dart';
import 'digest_prompts.dart';
import 'memory_retriever.dart';
import 'memory_router.dart';

typedef DigestModel =
    Future<String> Function(
      String instructions,
      String input,
      Duration timeout,
    );
typedef DigestSource = ({String? conversationId, String id, String role});
typedef DigestFinding = ({String text, List<DigestSource> sources});
typedef DigestEvidence = ({
  DigestSource source,
  String text,
  String? fullMemory,
});
typedef DigestResearch = ({
  Map<String, DigestEvidence> evidence,
  Future<void> Function() revalidate,
  DigestBatch batch,
  List<DigestFinding> findings,
  int rounds,
  List<String> tools,
  Map<String, DigestCursor> history,
});

enum DigestFailure {
  stale,
  invalid,
  denied,
  repeated,
  limit,
  timeout,
  unavailable,
  rejected,
}

/// Local read-only actions work even on models without native tool calling.
/// The model never gets a general chat tool dispatcher or a write handle.
class DigestAgent {
  const DigestAgent(
    this.reader,
    this.model, {
    this.timeout = const Duration(minutes: 3),
    this.maxRounds = 5,
    this.maxCalls = 12,
    this.prompts = const {},
  });
  final DigestReader reader;
  final DigestModel model;
  final Map<DigestPart, String> prompts;
  final Duration timeout;
  final int maxRounds, maxCalls;

  // Accept a single Markdown wrapper, never extract JSON from surrounding prose.
  static Object? decodeReply(String raw) {
    final text = raw.trim();
    final fence = RegExp(
      r'^```(?:json)?([\s\S]*)```$',
      caseSensitive: false,
    ).firstMatch(text);
    return jsonDecode(fence?.group(1) ?? text);
  }

  /// Entry point for a background job. No change to the live chat loop.
  static Future<DigestResearch?> investigateChat({
    required ChatService chat,
    required AssistantProvider assistants,
    required SettingsProvider settings,
    required String conversationId,
    DigestCursor? after,
  }) async {
    final agent = forChat(
      chat: chat,
      assistants: assistants,
      settings: settings,
      conversationId: conversationId,
    );
    return agent?.investigate(
      conversationId,
      after: after,
      recent: chat.getAllConversations(),
    );
  }

  static DigestAgent? forChat({
    required ChatService chat,
    required AssistantProvider assistants,
    required SettingsProvider settings,
    required String conversationId,
  }) {
    final target = chat.getConversation(conversationId);
    final owner = target?.assistantId;
    final db = chat.chatRepositoryOrNull;
    if (target == null ||
        owner == null ||
        db == null ||
        settings.legacyMemoryMode ||
        target.summaryExcluded ||
        target.isGroupConversation ||
        chat.isTemporaryConversation(conversationId)) {
      return null;
    }
    final workspace = target.extras[WorkspaceBinding.keyId];
    if (workspace != null && workspace is! String) return null;
    final reader = DigestReader(
      db,
      assistant: () => assistants.getById(owner),
      workspaceId: workspace as String?,
      isTemporary: chat.isTemporaryConversation,
    );
    return DigestAgent(
      reader,
      configuredModel(settings, reader),
      prompts: settings.digestPrompts(settings.resolvedMemoryPromptLang),
    );
  }

  /// Only send history to the explicitly configured summary model.
  static DigestModel configuredModel(
    SettingsProvider settings,
    DigestReader reader,
  ) {
    final provider = settings.summaryModelProvider;
    final model = settings.summaryModelId;
    return (instructions, input, remaining) async {
      final a = reader.assistant();
      if (a == null ||
          settings.legacyMemoryMode ||
          provider == null ||
          model == null ||
          settings.summaryModelProvider != provider ||
          settings.summaryModelId != model) {
        throw DigestFailure.unavailable;
      }
      final config = settings.providerConfigs[provider];
      if (config == null ||
          !config.enabled ||
          !config.enabledModels.contains(model)) {
        throw DigestFailure.unavailable;
      }
      final result = await ChatApiService.generateMessage(
        config: config,
        modelId: model,
        textOnly: true,
        builtInToolMode: BuiltInToolMode.none,
        requestTimeout: remaining,
        reasoning: settings.summaryGenerationReasoningFor(a),
        attribution: UsageAttribution(UsagePurpose.summary, assistantId: a.id),
        messages: [
          {'role': 'system', 'content': instructions},
          {'role': 'user', 'content': input},
        ],
      );
      return result.text;
    };
  }

  Future<DigestResearch?> investigate(
    String id, {
    DigestCursor? after,
    Iterable<Conversation> recent = const [],
  }) async {
    final instructions =
        '${prompts[DigestPart.research] ?? DigestPrompts.researchEn}\n${DigestPrompts.researchFormat}';
    final watch = Stopwatch()..start();
    Duration left() {
      final remaining = timeout - watch.elapsed;
      if (remaining <= Duration.zero) throw DigestFailure.timeout;
      return remaining;
    }

    try {
      final batch = await reader.read(id, after: after);
      if (batch == null) return null;
      if (batch.lines.isEmpty) {
        return (
          batch: batch,
          findings: const <DigestFinding>[],
          rounds: 0,
          evidence: const <String, DigestEvidence>{},
          revalidate: () async {
            if (!await reader.isCurrent(id, batch.next)) {
              throw DigestFailure.stale;
            }
          },
          tools: const <String>[],
          history: const <String, DigestCursor>{},
        );
      }
      final owner = reader.assistant()?.id;
      if (owner == null) throw DigestFailure.stale;
      final session = _Research(reader, owner, batch);
      await session.prepare(recent);
      var retriedFormat = false;
      for (var round = 1; round <= maxRounds; round++) {
        await session.validate();
        final input = session.input(
          maxRounds - round,
          maxCalls - session.calls.length,
        );
        if (estimateTokens(input) > 28000) throw DigestFailure.limit;
        final remaining = left();
        final raw = await model(
          retriedFormat
              ? '$instructions\nReturn exactly one JSON object for the supplied evidence. No prose or code fences.'
              : instructions,
          input,
          remaining,
        ).timeout(remaining);
        left();
        await session.validate();
        if (raw.length > 24000) throw DigestFailure.invalid;
        final Object? value;
        try {
          value = decodeReply(raw);
        } on FormatException {
          // Spend one remaining round, retaining the evidence and read budget.
          if (retriedFormat || round == maxRounds) rethrow;
          retriedFormat = true;
          continue;
        }
        if (value is! Map || value.length != 1) throw DigestFailure.invalid;
        if (value['findings'] case List entries) {
          return (
            batch: batch,
            findings: session.finish(entries),
            rounds: round,
            evidence: Map<String, DigestEvidence>.unmodifiable(
              session.evidenceByRef,
            ),
            revalidate: session.validate,
            tools: List<String>.unmodifiable(session.calls),
            history: Map<String, DigestCursor>.unmodifiable(session.history),
          );
        }
        final calls = value['calls'];
        if (calls is! List || calls.isEmpty) throw DigestFailure.invalid;
        if (round == maxRounds ||
            calls.length + session.calls.length > maxCalls) {
          throw DigestFailure.limit;
        }
        for (final call in calls) {
          left();
          await session.execute(call);
        }
      }
      throw DigestFailure.limit;
    } on DigestFailure {
      rethrow;
    } on TimeoutException {
      throw DigestFailure.timeout;
    } on FormatException {
      throw DigestFailure.invalid;
    } catch (_) {
      throw DigestFailure.unavailable;
    }
  }
}

class _Research {
  _Research(this.reader, this.owner, this.batch);
  final DigestReader reader;
  final String owner;
  final DigestBatch batch;
  final chats = <String, String>{};
  final titles = <String, String>{};
  final history = <String, DigestCursor>{};
  final memories = <String, MemoryEntry>{};
  final evidenceByRef = <String, DigestEvidence>{};
  final sources = <String, DigestSource>{};
  final calls = <String>[];
  final seen = <String>{};
  final results = <Object>[];

  Future<void> prepare(Iterable<Conversation> recent) async {
    chats['c0'] = batch.conversationId;
    for (final c in recent) {
      if (chats.length >= 12) break;
      if (c.assistantId != owner ||
          c.summaryExcluded ||
          c.isGroupConversation ||
          c.extras[WorkspaceBinding.keyId] != reader.workspaceId ||
          chats.containsValue(c.id) ||
          !await reader.permits(c.id, owner)) {
        continue;
      }
      final key = 'c${chats.length}';
      chats[key] = c.id;
      titles[key] = truncateHeadTailUtf16Safe(c.title, 100, marker: '…');
    }
  }

  bool get memoryEnabled => reader.assistant()?.enableMemory == true;

  Future<bool> visible(MemoryEntry entry) async {
    if (!memoryEnabled ||
        entry.status != MemoryStatus.active ||
        (entry.scope == MemoryScope.assistant && entry.assistantId != owner)) {
      return false;
    }
    final origin = entry.metadata.sourceConversationId;
    return origin == null || await reader.permits(origin, owner);
  }

  Future<void> validate() async {
    if (reader.assistant()?.id != owner ||
        !await reader.isCurrent(batch.conversationId, batch.next)) {
      throw DigestFailure.stale;
    }
    for (final id in chats.values.skip(1)) {
      if (!await reader.permits(id, owner)) throw DigestFailure.stale;
    }
    for (final e in history.entries) {
      if (!await reader.isCurrent(e.key, e.value)) throw DigestFailure.stale;
    }
    if (memories.isNotEmpty) {
      final current = await reader.db.memoriesByIds(memories.keys.toList());
      if (current.length != memories.length) throw DigestFailure.stale;
      for (final m in current) {
        if (!await visible(m) || memories[m.id]?.content != m.content) {
          throw DigestFailure.stale;
        }
      }
    }
  }

  Map<String, dynamic> evidence(String? chat, Map<String, dynamic> row) {
    final source = (
      conversationId: chat == null ? null : chats[chat],
      id: row['id'] as String,
      role: row['role'] as String,
    );
    final key = sources.keys.firstWhere(
      (k) => sources[k] == source,
      orElse: () => 's${sources.length}',
    );
    sources[key] = source;
    final text = row['text'] as String;
    if ((evidenceByRef[key]?.text.length ?? -1) < text.length) {
      evidenceByRef[key] = (
        source: source,
        text: text,
        fullMemory: chat == null ? memories[source.id]?.content : null,
      );
    }
    return {...row, 'ref': key};
  }

  String input(int rounds, int remaining) => jsonEncode({
    'newMessages': [
      for (final line in batch.lines) evidence('c0', jsonDecode(line)),
    ],
    'chats': {'c0': 'current', ...titles},
    'memoryEnabled': memoryEnabled,
    'roundsAfterThis': rounds,
    'callsRemaining': rounds == 0 ? 0 : remaining,
    'results': results,
  });

  Future<void> execute(Object? call) async {
    if (call is! Map<String, dynamic> || call['tool'] is! String) {
      throw DigestFailure.invalid;
    }
    final tool = call['tool'] as String;
    final historyTool = tool == 'chat_search' || tool == 'read_message_context';
    if (!historyTool &&
        tool != 'memory_read' &&
        tool != 'memory_search_profile') {
      throw DigestFailure.denied;
    }
    final search = tool == 'chat_search' || tool == 'memory_search_profile';
    final arg = call[search ? 'query' : 'id'];
    if (arg is! String ||
        arg.trim().isEmpty ||
        arg.length > 200 ||
        call.length != (historyTool ? 3 : 2)) {
      throw DigestFailure.invalid;
    }
    final chat = call['chat'];
    final id = chats[chat];
    if (historyTool ? id == null : !memoryEnabled) throw DigestFailure.denied;
    if (!seen.add(
      jsonEncode([tool, chat, search ? arg.trim().toLowerCase() : arg]),
    )) {
      throw DigestFailure.repeated;
    }
    calls.add(tool);
    final rows = <Object>[];
    if (historyTool) {
      final cursor = history[id] ?? await reader.checkpoint(id!, owner);
      if (cursor == null) throw DigestFailure.stale;
      history[id!] = cursor;
      if (search) {
        for (final hit in await reader.search(id, arg)) {
          rows.add(
            evidence(chat, {
              'id': hit.messageId,
              'text': hit.excerpt,
              'role': hit.role,
            }),
          );
        }
      } else {
        for (final line in await reader.context(id, arg)) {
          rows.add(evidence(chat, jsonDecode(line)));
        }
      }
    } else {
      final candidates = <MemoryEntry>[];
      if (search) {
        final retriever = MemoryRetriever(reader.db);
        const target = MemoryRouteTarget.globalMemory;
        final hits = await retriever.retrieve(
          MemoryRoute.explicitSearch(arg, target),
          allowedTargets: const {target},
          allowPastConversationRecall: false,
          assistantId: owner,
          includeAssistantMemories: true,
          explicitLimits: retriever.config.toolLimits(6),
        );
        candidates.addAll(hits.memories.map((m) => m.source));
      } else {
        candidates.addAll(await reader.db.memoriesByIds([arg]));
      }
      for (final m in candidates) {
        if (!await visible(m)) continue;
        memories.putIfAbsent(m.id, () => m);
        rows.add(
          evidence(null, {
            'id': m.id,
            'role': 'memory',
            'text': truncateHeadTailUtf16Safe(
              m.content,
              search ? 400 : 2000,
              marker: '…',
            ),
          }),
        );
      }
    }
    results.add({'call': call, 'rows': rows});
  }

  List<DigestFinding> finish(List entries) {
    if (entries.length > 16) throw DigestFailure.limit;
    final findings = <DigestFinding>[];
    for (final item in entries) {
      if (item is! Map || item.length != 2) throw DigestFailure.invalid;
      final text = item['text'], refs = item['refs'];
      if (text is! String ||
          text.trim().isEmpty ||
          text.runes.length > 500 ||
          refs is! List ||
          refs.isEmpty ||
          refs.length > 6 ||
          refs.any((key) => !sources.containsKey(key))) {
        throw DigestFailure.invalid;
      }
      findings.add((
        text: text.trim(),
        sources: List<DigestSource>.unmodifiable(
          refs.toSet().map((key) => sources[key]!),
        ),
      ));
    }
    return List.unmodifiable(findings);
  }
}
