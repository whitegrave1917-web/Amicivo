import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../database/chat_database_repository.dart';
import '../../models/workspace_binding.dart';
import '../../providers/assistant_provider.dart';
import '../../providers/settings_provider.dart';
import '../chat/chat_service.dart';
import 'digest_synthesis.dart';

typedef _Map = Map<String, dynamic>;
typedef DigestJob = Future<bool> Function(String id, bool Function() stillIdle);

/// One local queue. Alarms are one-shot; no periodic task or OS wake lock.
/// An idle session is bounded even when a thread has years of unread history.
class DigestScheduler {
  DigestScheduler(
    this.db, {
    required this.scopeFor,
    required this.important,
    required this.runBatch,
    required this.busy,
    this.options,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  factory DigestScheduler.forChat({
    required ChatService chat,
    required AssistantProvider assistants,
    required SettingsProvider settings,
    required bool Function() busy,
  }) {
    final db = chat.chatRepositoryOrNull!;
    return DigestScheduler(
      db,
      busy: busy,
      options: (id) =>
          DigestSynthesis.optionsFor(chat, chat.getConversation(id)!),
      scopeFor: (id) {
        final c = chat.getConversation(id);
        final owner = c?.assistantId;
        if (c == null ||
            owner == null ||
            owner.isEmpty ||
            c.isGroupConversation ||
            c.summaryExcluded ||
            chat.isTemporaryConversation(id) ||
            settings.legacyMemoryMode) {
          return null;
        }
        final a = assistants.getById(owner);
        final provider = settings.summaryModelProvider;
        final model = settings.summaryModelId;
        final config = settings.providerConfigs[provider];
        if (a == null ||
            !a.generateConversationSummary ||
            !a.allowPastConversationRecall ||
            config == null ||
            !config.enabled ||
            model == null ||
            !config.isModelEnabled(model)) {
          return null;
        }
        final workspace = c.extras[WorkspaceBinding.keyId];
        if (workspace != null && workspace is! String) return null;
        return sha256
            .convert(
              utf8.encode(jsonEncode([owner, workspace, provider, model])),
            )
            .toString();
      },
      important: (id, since) async {
        final owner = chat.getConversation(id)?.assistantId;
        if (owner == null || assistants.getById(owner)?.enableMemory != true) {
          return false;
        }
        return db.hasImportantDigestMemory(id, owner, since);
      },
      runBatch: (id, allowed) async {
        final snapshot = await DigestSynthesis.updateChat(
          chat: chat,
          assistants: assistants,
          settings: settings,
          conversationId: id,
          stillIdle: allowed,
        );
        return snapshot?.hasMore ?? false;
      },
    );
  }

  static const _key = 'idleQueue';
  static const _hour = 3600000;
  final ChatDatabaseRepository db;
  final String? Function(String id) scopeFor;
  final Future<bool> Function(String id, int sinceMs) important;
  final DigestJob runBatch;
  final Future<DigestOptions> Function(String)? options;
  final bool Function() busy;
  final DateTime Function() clock;
  int get _now => clock().millisecondsSinceEpoch;
  Timer? _timer;
  bool _disposed = false, _running = false;
  int _activity = 0;
  Future<void> _tail = Future.value();

  static Future<
    ({int chats, int turns, int summaries, bool paused, DateTime? due})
  >
  status(ChatDatabaseRepository db, Set<String> ids) async {
    final queue = _Queue(await db.readDigestState(_key));
    final pending = queue.pending.entries
        .where((e) => ids.contains(e.key))
        .map((e) => e.value)
        .toList();
    final due = queue.due;
    return (
      chats: pending.length,
      turns: pending.fold<int>(0, (n, e) => n + e.turns.length),
      summaries: pending.fold<int>(0, (n, e) => n + e.summaries),
      paused: pending.isNotEmpty && pending.every((e) => e.failures >= 2),
      due: pending.isEmpty || due == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(due),
    );
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }

  // Serialize only short queue edits. Never hold a DB lock across model calls.
  Future<void> _edit(
    Future<void> Function(_Queue q) change, {
    void Function()? committed,
  }) {
    return _tail = _tail
        .then((_) async {
          if (_disposed) return;
          final old = await db.readDigestState(_key);
          final q = _Queue(old);
          await change(q);
          final value = q.encode();
          if (old != value && !(old == null && q.pending.isEmpty)) {
            final ok = await db.publishDigestState(
              _key,
              expected: old,
              value: value,
              validate: () async {},
            );
            if (!ok) throw StateError('digest_queue_changed');
          }
          committed?.call();
          _arm(q.due);
        })
        .catchError((Object e) {
          debugPrint('Digest queue unavailable: ${e.runtimeType}');
        });
  }

  void _arm(int? due) {
    _timer?.cancel();
    if (_disposed || due == null || _running) return;
    _timer = Timer(
      Duration(milliseconds: due - _now),
      () => unawaited(resume()),
    );
  }

  Future<void> completed(String id, String replyId, {DateTime? started}) {
    _activity++;
    final at = _now;
    return _edit((q) async {
      final scope = scopeFor(id);
      if (scope == null) {
        q.pending.remove(id);
        return;
      }
      final prefs = await options?.call(id) ?? const DigestOptions();
      if (!prefs.automatic) {
        q.pending.remove(id);
        return;
      }
      final turn = await db.digestTurn(id, replyId);
      if (turn == null) return;
      final item = q.pending[id];
      final entry = item != null && item.scope == scope
          ? item
          : _Pending(scope, started?.millisecondsSinceEpoch ?? at);
      q.pending[id] = entry;
      if (entry.turns.length < 8) entry.turns.add(turn);
      entry.failures = 0;
      final due = at + prefs.hours * _hour;
      if ((q.wake ?? 0) < due) q.wake = due;
    });
  }

  Future<void> summarized(String id, int cursor) => _edit((q) async {
    final entry = q.pending[id];
    if (entry == null ||
        entry.scope != scopeFor(id) ||
        cursor <= entry.summaryCursor) {
      return;
    }
    entry.summaryCursor = cursor;
    entry.summaries++;
    q.wake ??= _now;
  });

  Future<void> resume() async {
    if (_disposed || _running) return;
    _running = true;
    _timer?.cancel();
    final generation = _activity;
    final jobs = <String, String>{};
    var claimed = false;
    try {
      await _edit(
        (q) async {
          if (q.due == null || q.due! > _now) return;
          if (busy()) {
            q.wake = _now + 300000;
            return;
          }
          q.pending.removeWhere((id, item) => scopeFor(id) != item.scope);
          if (options != null) {
            for (final id in q.pending.keys.toList()) {
              if (!(await options!(id)).automatic) q.pending.remove(id);
            }
          }
          final groups = <String, List<String>>{};
          for (final e in q.pending.entries) {
            if (e.value.failures < 2) (groups[e.value.scope] ??= []).add(e.key);
          }
          for (final ids in groups.values) {
            var turns = 0, summaries = 0, ready = false;
            for (final id in ids) {
              final entry = q.pending[id]!;
              turns += entry.turns.length;
              summaries += entry.summaries;
              ready = ready || entry.ready || entry.failures > 0;
            }
            if (!ready && turns < 8 && summaries < 2) {
              for (final id in ids) {
                if (await important(id, q.pending[id]!.since)) {
                  ready = true;
                  break;
                }
              }
              if (!ready) continue;
            }
            for (final id in ids) {
              final item = q.pending[id]!;
              item.ready = true;
              jobs[id] = item.scope;
            }
          }
          q.wake = null;
          if (jobs.isEmpty) return;
          // Reserve an attempt before dispatch so restarts cannot bypass limits.
          q.runs.removeWhere((time) => time <= _now - 24 * _hour);
          q.runs.add(_now);
          q.wake = _now + 6 * _hour;
        },
        committed: () {
          claimed = jobs.isNotEmpty;
        },
      );
      if (!claimed) return;
      var budget = 6;
      while (jobs.isNotEmpty && budget-- > 0) {
        final id = jobs.keys.first;
        final scope = jobs.remove(id)!;
        bool allowed() =>
            !_disposed &&
            generation == _activity &&
            !busy() &&
            scopeFor(id) == scope;
        if (!allowed()) break;
        var more = false, failed = false;
        try {
          more = await runBatch(id, allowed);
        } catch (e) {
          failed = true;
          debugPrint('Digest deferred: ${e.runtimeType}');
        }
        if (!allowed()) break;
        await _edit((q) async {
          final entry = q.pending[id];
          if (entry == null ||
              generation != _activity ||
              entry.scope != scope) {
            return;
          }
          if (failed) {
            entry.failures++;
          } else if (!more) {
            q.pending.remove(id);
          } else {
            entry.failures = 0;
            // Rotate partially read threads behind any waiting sessions.
            q.pending.remove(id);
            q.pending[id] = entry;
            jobs[id] = scope;
          }
          if (!q.pending.values.any((e) => e.ready && e.failures < 2)) {
            q.wake = null;
          }
        });
      }
    } finally {
      _running = false;
      if (!_disposed) await _edit((_) async {});
    }
  }
}

class _Queue {
  final pending = <String, _Pending>{};
  final runs = <int>[];
  int? wake;
  _Queue(String? raw) {
    if (raw == null) return;
    final value = jsonDecode(raw) as _Map;
    wake = value['wake'] as int?;
    runs.addAll((value['runs'] as List).cast<int>());
    for (final e in (value['pending'] as _Map).entries) {
      pending[e.key] = _Pending.restore(e.value);
    }
  }
  int? get due {
    var at = wake;
    if (at == null || pending.isEmpty) return null;
    if (runs.isNotEmpty) {
      final cooldown = runs.last + 6 * DigestScheduler._hour;
      if (at < cooldown) at = cooldown;
      if (runs.length >= 3) {
        final tomorrow = runs.first + 24 * DigestScheduler._hour;
        if (at < tomorrow) at = tomorrow;
      }
    }
    return at;
  }

  String encode() =>
      jsonEncode({'pending': pending, 'wake': wake, 'runs': runs});
}

class _Pending {
  _Pending(this.scope, this.since);
  final String scope;
  final int since;
  final turns = <String>{};
  int summaries = 0, summaryCursor = 0, failures = 0;
  bool ready = false;
  _Pending.restore(_Map row) : scope = row['scope'], since = row['since'] {
    turns.addAll((row['turns'] as List).cast<String>());
    summaries = row['summaries'];
    summaryCursor = row['cursor'];
    failures = row['failures'];
    ready = row['ready'];
  }
  _Map toJson() => {
    'scope': scope,
    'since': since,
    'turns': turns.toList(),
    'summaries': summaries,
    'cursor': summaryCursor,
    'failures': failures,
    'ready': ready,
  };
}
