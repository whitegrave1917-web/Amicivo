import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../providers/assistant_provider.dart';
import '../../providers/settings_provider.dart';
import '../chat/chat_service.dart';
import '../../models/conversation.dart';
import '../../models/assistant.dart';
import '../../models/workspace_binding.dart';
import '../../models/memory_entry.dart';
import '../../utils/token_estimator.dart';
import 'digest_agent.dart';
import 'digest_prompts.dart';
import 'digest_reader.dart';
import 'memory_prompts.dart';

part 'digest_controls.dart';

typedef _Json = Map<String, dynamic>;
String _hash(String value) => sha256.convert(utf8.encode(value)).toString();

/// A published snapshot contains provenance, never the raw research packet.
class DigestSnapshot {
  const DigestSnapshot._(
    this._items,
    this._positions,
    this.revision, {
    this.hasMore = false,
  });
  final bool hasMore;
  final List<_Json> _items;
  final _Json _positions;
  final int revision;
  String get text => _render(_items);

  // Keep presentation out of stored text and the next model's previous items.
  static String _render(List<_Json> items) {
    final prefix = items.length > 1 ? '• ' : '';
    return items
        .map((item) {
          final text = (item['text'] as String)
              .replaceAll(RegExp(r'[\r\n]+'), ' ')
              .replaceFirst(RegExp(r'^[-*•]\s+'), '');
          return '$prefix$text';
        })
        .join('\n');
  }

  DigestCursor? cursor(String id) => DigestCursor.parse(_positions[id]);
  List<String> get sourceIds => [
    for (final item in _items)
      for (final source in item['sources'] as List) source['id'] as String,
  ];
}

class DigestSynthesis {
  DigestSynthesis(this.agent, {required this.language, this.stillIdle})
    : owner = agent.reader.assistant()?.id ?? '';
  final bool Function()? stillIdle;
  final DigestAgent agent;
  final MemoryPromptLang language;
  final String owner;
  DigestReader get reader => agent.reader;
  String get _scope => _hash(jsonEncode([owner, reader.workspaceId]));

  /// One explicit pass. Scheduling is owned by the background caller.
  static Future<DigestSnapshot?> updateChat({
    required ChatService chat,
    required AssistantProvider assistants,
    required SettingsProvider settings,
    required String conversationId,
    bool restart = false,
    bool Function()? stillIdle,
  }) async {
    final agent = DigestAgent.forChat(
      chat: chat,
      assistants: assistants,
      settings: settings,
      conversationId: conversationId,
    );
    if (agent == null) return null;
    final guarded = stillIdle == null
        ? agent
        : DigestAgent(agent.reader, (instructions, input, timeout) {
            if (!stillIdle()) throw DigestFailure.stale;
            return agent.model(instructions, input, timeout);
          }, prompts: agent.prompts);
    final service = DigestSynthesis(
      guarded,
      stillIdle: stillIdle,
      language: settings.resolvedMemoryPromptLang,
    );
    return service.update(
      conversationId,
      restart: restart,
      recent: chat.getAllConversations(),
    );
  }

  void _authorized() {
    if (stillIdle?.call() == false) throw DigestFailure.stale;
    final a = reader.assistant();
    if (owner.isEmpty ||
        a == null ||
        a.id != owner ||
        !a.allowPastConversationRecall ||
        !a.generateConversationSummary) {
      throw DigestFailure.denied;
    }
  }

  // Only source identifiers, validity checks and final sentences survive.
  Future<List<_Json>> _visible(List<_Json> items) async {
    _authorized();
    final checks = <String, bool>{};
    final memoryIds = <String>{
      for (final item in items)
        for (final source in item['sources'] as List)
          if (source['role'] == 'memory') source['id'] as String,
    };
    final memories = {
      if (memoryIds.isNotEmpty && reader.assistant()!.enableMemory)
        for (final m in await reader.db.memoriesByIds(memoryIds.toList()))
          m.id: m,
    };
    final visible = <_Json>[];
    for (final item in items) {
      final sources = item['sources'] as List;
      var keep = sources.isNotEmpty;
      for (final ref in sources) {
        if (ref['role'] == 'manual') continue;
        if (ref['role'] == 'memory') {
          final m = memories[ref['id']];
          final origin = m?.metadata.sourceConversationId;
          keep =
              m != null &&
              m.status == MemoryStatus.active &&
              (m.scope == MemoryScope.global || m.assistantId == owner) &&
              _hash(m.content) == ref['hash'] &&
              (origin == null || await reader.permits(origin, owner));
        } else {
          final id = ref['chat'] as String;
          final cursor = DigestCursor.parse(ref['cursor']);
          if (cursor == null) throw DigestFailure.invalid;
          keep = checks[cursor.signature] ??= await reader.isCurrent(
            id,
            cursor,
          );
        }
        if (!keep) break;
      }
      if (keep) visible.add(item);
    }
    _authorized();
    return visible;
  }

  _Json _decode(String? raw) {
    if (raw == null) {
      return {'revision': 0, 'positions': <String, dynamic>{}, 'items': []};
    }
    final state = jsonDecode(raw);
    if (state is! _Json ||
        state['revision'] is! int ||
        state['positions'] is! _Json ||
        state['items'] is! List) {
      throw DigestFailure.invalid;
    }
    return state;
  }

  Future<DigestSnapshot> _snapshot(_Json state) async => DigestSnapshot._(
    await _visible((state['items'] as List).cast<_Json>()),
    state['positions'] as _Json,
    state['revision'] as int,
  );

  Future<DigestSnapshot> load() async =>
      _snapshot(_decode(await reader.db.readDigestState(_scope)));

  // Opening a chat is strictly read-only with respect to digest generation.
  static DigestSynthesis? local(
    ChatService chat,
    Assistant assistant,
    Conversation target,
  ) {
    final db = chat.chatRepositoryOrNull;
    final workspace = target.extras[WorkspaceBinding.keyId];
    if (db == null ||
        target.assistantId != assistant.id ||
        target.isGroupConversation ||
        chat.isTemporaryConversation(target.id) ||
        (workspace != null && workspace is! String)) {
      return null;
    }
    final reader = DigestReader(
      db,
      assistant: () => assistant,
      workspaceId: workspace as String?,
      isTemporary: chat.isTemporaryConversation,
    );
    return DigestSynthesis(
      DigestAgent(reader, (_, input, time) => throw DigestFailure.denied),
      language: MemoryPromptLang.en,
    );
  }

  Future<Map<String, dynamic>?> freezeOpening(String target) async {
    final state = _decode(await reader.db.readDigestState(_scope));
    if (state['inject'] == false || (state['items'] as List).isEmpty) {
      return null;
    }
    final items = (await _snapshot(state))._items
        .where(
          (item) =>
              !(item['sources'] as List).any((ref) => ref['chat'] == target),
        )
        .toList();
    if (items.isEmpty) return null;
    return {'epoch': state['epoch'] ?? 0, 'items': items, 'scope': _scope};
  }

  Future<List<String>> readOpening(Object? frozen) async {
    if (frozen is! Map ||
        frozen['scope'] != _scope ||
        frozen['items'] is! List) {
      return const [];
    }
    final state = _decode(await reader.db.readDigestState(_scope));
    if (state['revision'] == 0 ||
        state['inject'] == false ||
        (state['epoch'] ?? 0) != frozen['epoch']) {
      return const [];
    }
    final items = await _visible(
      (frozen['items'] as List).take(16).cast<_Json>().toList(),
    );
    if (DigestSnapshot._render(items).runes.length > 1000) return const [];
    return [for (final item in items) item['text'] as String];
  }

  Future<_Json> _ask(String prompt, _Json packet) async {
    final input = jsonEncode(packet);
    if (estimateTokens(input) > 36000) throw DigestFailure.limit;
    try {
      final raw = await agent
          .model(prompt, input, agent.timeout)
          .timeout(agent.timeout);
      if (raw.length > 24000) throw DigestFailure.limit;
      final data = DigestAgent.decodeReply(raw);
      if (data is! _Json) throw DigestFailure.invalid;
      // Some models omit an empty deletion list. _resolve still requires
      // every previous point to be cited or explicitly dropped.
      if (data.length == 1 && data['items'] is List) {
        return {...data, 'drop': <String>[]};
      }
      return data;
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

  static Future<DigestOptions> optionsFor(
    ChatService chat,
    Conversation c,
  ) async {
    final db = chat.chatRepositoryOrNull!;
    final scope = _hash(
      jsonEncode([c.assistantId, c.extras[WorkspaceBinding.keyId]]),
    );
    final raw = await db.readDigestState(scope);
    return raw == null
        ? const DigestOptions()
        : DigestOptions._read(jsonDecode(raw));
  }

  Future<DigestSnapshot?> update(
    String conversationId, {
    bool restart = false,
    Iterable<Conversation> recent = const [],
  }) async {
    final timer = Stopwatch()..start();
    final action = restart
        ? 'restart'
        : stillIdle == null
        ? 'manual'
        : 'auto';
    DigestResearch? research;
    try {
      final note = await _generate(
        conversationId,
        recent: recent,
        restart: restart,
        observe: (r) => research = r,
      );
      await _event(
        note == null ? 'empty' : action,
        elapsed: timer.elapsedMilliseconds,
        count: note?._items.length,
        research: research,
      );
      return note;
    } catch (e) {
      await _event(
        action,
        elapsed: timer.elapsedMilliseconds,
        error: e is DigestFailure ? e.name : 'unavailable',
        research: research,
      );
      rethrow;
    }
  }

  Future<DigestSnapshot?> _generate(
    String conversationId, {
    required bool restart,
    required void Function(DigestResearch) observe,
    Iterable<Conversation> recent = const [],
  }) async {
    _authorized();
    final raw = await reader.db.readDigestState(_scope);
    final state = _decode(raw);
    final options = DigestOptions._read(state);
    if (stillIdle != null && !options.automatic) return null;
    final previous = await _snapshot(state);
    final result = await agent.investigate(
      conversationId,
      after: restart ? null : previous.cursor(conversationId),
      recent: recent,
    );
    if (result == null) return null;
    observe(result);
    final old = {
      for (var i = 0; i < previous._items.length; i++)
        'p$i': previous._items[i],
    };
    Future<void> validate() async {
      _authorized();
      await result.revalidate();
      if ((await _visible(previous._items)).length != old.length) {
        throw DigestFailure.stale;
      }
    }

    var items = previous._items;
    if (result.evidence.isNotEmpty) {
      final packet = <String, dynamic>{
        'previous': {for (final e in old.entries) e.key: e.value['text']},
        'evidence': {
          for (final e in result.evidence.entries)
            e.key: {
              'role': e.value.source.role,
              'text': e.value.text,
              'current': e.value.source.conversationId == conversationId,
            },
        },
        'findings': [
          for (final finding in result.findings)
            {
              'text': finding.text,
              'refs': [
                for (final e in result.evidence.entries)
                  if (finding.sources.contains(e.value.source)) e.key,
              ],
            },
        ],
      };
      final zh = language == MemoryPromptLang.zh;
      String text(DigestPart part) =>
          agent.prompts[part] ?? part.defaultText(language);
      final format = (zh ? DigestPrompts.format : DigestPrompts.formatEn)
          .replaceAll('1000', options.limit.toString());
      final shared = '${text(DigestPart.rules)}\n$format';
      final verdict = zh
          ? DigestPrompts.reviewFormat
          : DigestPrompts.reviewFormatEn;
      await validate();
      final draft = await _ask('${text(DigestPart.write)}\n$shared', packet);
      items = _resolve(draft, old, result);
      await validate();
      final review = await _ask(
        '${text(DigestPart.review)}\n$verdict\n$shared',
        {...packet, 'draft': draft},
      );
      if (review.containsKey('accept')) {
        if (review.length != 1 || review['accept'] is! bool) {
          throw DigestFailure.invalid;
        }
        if (review['accept'] != true) throw DigestFailure.rejected;
      } else {
        items = _resolve(review, old, result);
      }
    }
    if (DigestSnapshot._render(items).runes.length > options.limit) {
      throw DigestFailure.limit;
    }
    final positions = {
      ...previous._positions,
      conversationId: result.batch.next.toJson(),
    };
    final revision = previous.revision + 1;
    final value = jsonEncode({
      ...state,
      if (jsonEncode(state['items']) != jsonEncode(items))
        'prior': DigestControls._prior(state),
      'revision': revision,
      'savedAt': DateTime.now().toUtc().toIso8601String(),
      'items': items,
      'positions': positions,
    });
    final ok = await reader.db.publishDigestState(
      _scope,
      expected: raw,
      value: value,
      validate: () async {
        await validate();
        if ((await _visible(items)).length != items.length) {
          throw DigestFailure.stale;
        }
      },
    );
    if (!ok) throw DigestFailure.stale;
    return DigestSnapshot._(
      items,
      positions,
      revision,
      hasMore: result.batch.hasMore,
    );
  }

  List<_Json> _resolve(
    _Json output,
    Map<String, _Json> old,
    DigestResearch research,
  ) {
    final items = output['items'], drop = output['drop'];
    if (output.length != 2 ||
        items is! List ||
        drop is! List ||
        items.length > 16 ||
        drop.any((key) => !old.containsKey(key))) {
      throw DigestFailure.invalid;
    }
    final pending = old.keys.toSet()..removeAll(drop);
    final seen = <String>{};
    final parsed = <_Json>[];
    for (final item in items) {
      if (item is! _Json || item.length != 2) throw DigestFailure.invalid;
      final text = item['text'], refs = item['refs'];
      if (text is! String ||
          text.trim().isEmpty ||
          !seen.add(text.trim()) ||
          refs is! List ||
          refs.isEmpty ||
          refs.length > 6 ||
          refs.toSet().length != refs.length) {
        throw DigestFailure.invalid;
      }
      final sources = <String, _Json>{};
      var fresh = false;
      for (final key in refs) {
        final prior = old[key];
        if (prior != null) {
          if (!pending.remove(key)) throw DigestFailure.invalid;
          for (final s in prior['sources'] as List) {
            sources[jsonEncode([s['chat'], s['id']])] = s as _Json;
          }
          continue;
        }
        final evidence = research.evidence[key];
        if (evidence == null) throw DigestFailure.invalid;
        fresh = true;
        final ref = evidence.source;
        final id = ref.conversationId;
        sources[jsonEncode([id, ref.id])] = {
          'id': ref.id,
          'role': ref.role,
          if (id == null)
            'hash': _hash(evidence.fullMemory!)
          else ...{
            'chat': id,
            'cursor': (research.history[id] ?? research.batch.next).toJson(),
          },
        };
      }
      if (!fresh && (refs.length != 1 || text != old[refs.first]!['text'])) {
        throw DigestFailure.invalid;
      }
      parsed.add({'text': text.trim(), 'sources': sources.values.toList()});
    }
    if (pending.isNotEmpty) throw DigestFailure.invalid;
    if (DigestSnapshot._render(parsed).runes.length > 1000) {
      throw DigestFailure.limit;
    }
    return parsed;
  }
}
