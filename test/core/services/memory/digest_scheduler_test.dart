import 'dart:async';
import 'package:Cuplivo/core/database/business_preferences.dart';
import 'package:Cuplivo/core/database/business_repository.dart';
import 'package:Cuplivo/core/services/memory/memory_repository.dart';
import 'package:Cuplivo/core/models/memory_entry.dart';
import 'package:Cuplivo/core/database/app_database.dart';
import 'package:Cuplivo/core/database/chat_database_repository.dart';
import 'package:Cuplivo/core/models/chat_message.dart';
import 'package:Cuplivo/core/models/conversation.dart';
import 'package:Cuplivo/core/services/memory/digest_scheduler.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late ChatDatabaseRepository repo;
  late DateTime now;
  late DigestScheduler queue;
  late DigestJob work;
  final calls = <String>[];
  final scopes = <String, String>{};
  var busy = false, high = false, serial = 0;
  DigestScheduler create() => DigestScheduler(
    repo,
    clock: () => now,
    busy: () => busy,
    important: (_, since) async => high,
    scopeFor: (id) => scopes[id],
    runBatch: (id, allowed) async {
      calls.add(id);
      return work(id, allowed);
    },
  );
  setUp(() async {
    now = DateTime.utc(2026);
    busy = high = false;
    serial = 0;
    calls.clear();
    scopes
      ..clear()
      ..addAll({'a': 'same', 'b': 'same'});
    work = (_, allowed) async => false;
    db = AppDatabase(
      NativeDatabase.memory(setup: AppDatabase.installSearchFunctions),
    );
    repo = ChatDatabaseRepository(db);
    for (final id in scopes.keys) {
      await repo.putConversation(
        Conversation(id: id, title: id, assistantId: 'owner'),
      );
    }
    queue = create();
  });
  tearDown(() async {
    queue.dispose();
    await db.close();
  });
  Future<void> turn([String id = 'a']) async {
    serial++;
    for (final role in ['user', 'assistant']) {
      await repo.putMessage(
        ChatMessage(
          id: '$role$serial',
          conversationId: id,
          role: role,
          content: 'not persisted in queue',
        ),
      );
    }
    await queue.completed(id, 'assistant$serial');
  }

  Future<void> wait(int hours) async {
    now = now.add(Duration(hours: hours));
    await queue.resume();
  }

  test(
    'high importance is linked to the chat and respects manual overrides and archives',
    () async {
      final prefs = BusinessPreferences(BusinessRepository(db));
      await prefs.load();
      final store = MemoryRepository(prefs);
      final m = await store.create(
        scope: MemoryScope.assistant,
        assistantId: 'owner',
        type: MemoryType.workflow,
        content: 'plan',
        source: MemorySource.manual,
        metadata: const MemoryMetadata(
          sourceConversationId: 'a',
          importance: MemoryImportance.high,
        ),
      );
      Future<bool> has() => repo.hasImportantDigestMemory('a', 'owner', 0);
      expect(await has(), isTrue);
      expect(await repo.hasImportantDigestMemory('b', 'owner', 0), isFalse);
      expect(await repo.hasImportantDigestMemory('a', 'other', 0), isFalse);
      expect(
        await repo.hasImportantDigestMemory(
          'a',
          'owner',
          DateTime.utc(2090).millisecondsSinceEpoch,
        ),
        isFalse,
      );
      await store.updateManualImportance(m.id, MemoryImportance.normal);
      expect(await has(), isFalse);
      await store.updateManualImportance(m.id, null);
      expect(await has(), isTrue);
      await store.archive(m.id);
      expect(await has(), isFalse);
    },
  );

  test('regenerating an older reply keeps its original turn', () async {
    await turn();
    await turn();
    await repo.putMessage(
      ChatMessage(
        id: 'retry',
        conversationId: 'a',
        role: 'assistant',
        groupId: 'assistant1',
        version: 1,
        content: 'retry',
      ),
    );
    expect(await repo.digestTurn('a', 'retry'), 'user1');
    expect(await repo.digestTurn('b', 'retry'), isNull);
  });

  test(
    'no material, repeated replies and weeks away do not cause polling or model work',
    () async {
      await wait(500);
      await turn();
      for (var i = 0; i < 10; i++) {
        await queue.completed('a', 'assistant1');
      }
      await wait(2);
      await wait(500);
      expect(calls, isEmpty);
      expect(
        await repo.readDigestState('idleQueue'),
        isNot(contains('not persisted')),
      );
      for (var i = 0; i < 7; i++) {
        await turn();
      }
      await wait(1);
      expect(calls, isEmpty);
      await wait(1);
      await wait(500);
      expect(calls, ['a']);
    },
  );
  test(
    'resume once after restart; later activity restarts the idle period',
    () async {
      high = true;
      await turn();
      await wait(1);
      await turn();
      await wait(1);
      expect(calls, isEmpty);
      queue.dispose();
      queue = create();
      await wait(2);
      queue.dispose();
      queue = create();
      await wait(200);
      expect(calls, ['a']);
    },
  );
  test(
    'two summaries only combine within the same scope and repeated cursor is ignored',
    () async {
      scopes['b'] = 'other';
      for (final id in scopes.keys) {
        await turn(id);
        await queue.summarized(id, 2);
        await queue.summarized(id, 2);
      }
      await wait(2);
      expect(calls, isEmpty);
      await turn();
      await queue.summarized('a', 4);
      await wait(2);
      expect(calls, ['a']);
    },
  );
  test(
    'same scope alternates threads and limits backlog to six batches',
    () async {
      for (final id in scopes.keys) {
        await turn(id);
        await queue.summarized(id, 2);
      }
      work = (_, allowed) async => true;
      await wait(2);
      expect(calls, ['a', 'b', 'a', 'b', 'a', 'b']);
      work = (_, allowed) async => false;
      await wait(5);
      expect(calls, hasLength(6));
      await wait(1);
      expect(calls, hasLength(8));
      await wait(60);
      expect(calls, hasLength(8));
    },
  );
  test('important changes during a reply count toward its idle pass', () async {
    queue.dispose();
    final started = now.subtract(const Duration(minutes: 1));
    queue = DigestScheduler(
      repo,
      clock: () => now,
      scopeFor: (id) => scopes[id],
      important: (_, since) async => since == started.millisecondsSinceEpoch,
      busy: () => false,
      runBatch: (id, _) async {
        calls.add(id);
        return false;
      },
    );
    await repo.putMessage(
      ChatMessage(
        id: 'u',
        role: 'user',
        content: 'please remember',
        conversationId: 'a',
      ),
    );
    await repo.putMessage(
      ChatMessage(
        id: 'r',
        role: 'assistant',
        content: 'saved',
        conversationId: 'a',
      ),
    );
    await queue.completed('a', 'r', started: started);
    await wait(2);
    expect(calls, ['a']);
  });

  test('cooldown and rolling 24h cap survive restart', () async {
    high = true;
    for (var i = 0; i < 4; i++) {
      await turn();
      await wait(i == 0 ? 2 : 6);
    }
    expect(calls, hasLength(3));
    queue.dispose();
    queue = create();
    await wait(5);
    expect(calls, hasLength(3));
    await wait(1);
    expect(calls, hasLength(4));
  });
  test('one retry then sleep until fresh activity', () async {
    high = true;
    work = (_, allowed) async => throw StateError('offline');
    await turn();
    await wait(2);
    await wait(6);
    await wait(500);
    expect(calls, hasLength(2));
    work = (_, allowed) async => false;
    await turn();
    await wait(2);
    expect(calls, hasLength(3));
  });
  test('busy chat defers; changed scope removes stale work', () async {
    busy = high = true;
    await turn();
    await wait(2);
    expect(calls, isEmpty);
    busy = false;
    scopes.remove('a');
    await wait(1);
    expect(calls, isEmpty);
  });
  test(
    'new activity invalidates an in-flight job; concurrent resumes do not duplicate',
    () async {
      high = true;
      final started = Completer<void>(), release = Completer<void>();
      bool? wasIdle;
      work = (_, allowed) async {
        started.complete();
        await release.future;
        wasIdle = allowed();
        return false;
      };
      await turn();
      final running = wait(2);
      await started.future;
      await queue.resume();
      await turn();
      release.complete();
      await running;
      expect(wasIdle, isFalse);
      expect(calls, ['a']);
      work = (_, allowed) async => false;
      await wait(6);
      expect(calls, ['a', 'a']);
    },
  );
}
