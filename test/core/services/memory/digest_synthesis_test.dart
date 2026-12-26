import 'dart:async';
import 'package:Cuplivo/core/database/business_preferences.dart';
import 'package:Cuplivo/core/database/business_repository.dart';
import 'package:Cuplivo/core/services/memory/memory_repository.dart';
import 'package:Cuplivo/core/models/memory_entry.dart';
import 'dart:convert';
import 'package:Cuplivo/core/database/app_database.dart';
import 'package:Cuplivo/core/database/chat_database_repository.dart';
import 'package:Cuplivo/core/models/assistant.dart';
import 'package:Cuplivo/core/models/chat_message.dart';
import 'package:Cuplivo/core/models/conversation.dart';

import 'package:Cuplivo/core/models/workspace_binding.dart';
import 'package:Cuplivo/core/services/memory/digest_reader.dart';
import 'package:Cuplivo/core/services/memory/digest_agent.dart';
import 'package:Cuplivo/core/services/memory/digest_synthesis.dart';
import 'package:Cuplivo/core/services/memory/digest_prompts.dart';
import 'package:Cuplivo/core/services/memory/memory_prompts.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late ChatDatabaseRepository repo;
  late DigestReader reader;
  late Assistant owner;
  late Conversation chat;
  var temporary = false;
  Future<void> put(String id, String content) => repo.putMessage(
    ChatMessage(id: id, conversationId: 'c', role: 'user', content: content),
  );
  setUp(() async {
    db = AppDatabase(
      NativeDatabase.memory(setup: AppDatabase.installSearchFunctions),
    );
    repo = ChatDatabaseRepository(db);
    owner = Assistant(
      id: 'a',
      name: 'a',
      allowPastConversationRecall: true,
      generateConversationSummary: true,
    );
    temporary = false;
    chat = Conversation(
      id: 'c',
      title: 'Notes',
      assistantId: 'a',
      extras: const {WorkspaceBinding.keyId: 'w'},
      summary: 'unhelpful',
      lastSummarizedMessageCount: 999,
    );
    await repo.putConversation(chat);
    reader = DigestReader(
      repo,
      assistant: () => owner,
      workspaceId: 'w',
      isTemporary: (_) => temporary,
    );
  });
  tearDown(() async => db.close());
  // Additional source checks below use the same in-memory SQLite as the reader.

  const empty = '{"findings":[]}';
  const approve = '{"accept":true}';
  const draft = '{"items":[{"text":"准备测试离线编译","refs":["s0"]}],"drop":[]}';
  const keep = '{"items":[{"text":"准备测试离线编译","refs":["p0"]}],"drop":[]}';
  const corrected =
      '{"items":[{"text":"用户考虑周末测试离线编译","refs":["s0"]}],"drop":[]}';
  final packets = <Map<String, dynamic>>[];
  final prompts = <String>[];
  DigestSynthesis service(
    List<String> replies, {
    MemoryPromptLang lang = MemoryPromptLang.zh,
    Map<DigestPart, String> templates = const {},
  }) => DigestSynthesis(
    DigestAgent(reader, (prompt, input, t) async {
      packets.add(jsonDecode(input));
      prompts.add(prompt);
      return replies.removeAt(0);
    }, prompts: templates),
    language: lang,
  );
  setUp(() {
    packets.clear();
    prompts.clear();
  });

  test(
    'custom instructions keep read tools, review verdict and evidence format',
    () async {
      await put('prompt', '准备测试离线编译');
      await service(
        [empty, draft, approve],
        templates: const {
          DigestPart.research: '查阅',
          DigestPart.write: '初稿',
          DigestPart.review: '校对',
          DigestPart.rules: '共用 1000',
        },
      ).update('c');
      expect(prompts, hasLength(3));
      expect(prompts.first, startsWith('查阅'));
      expect(prompts.first, contains('chat_search'));
      expect(prompts[1], startsWith('初稿'));
      expect(prompts.last, startsWith('校对'));
      expect(prompts.last, contains('"accept":true'));
      for (final request in prompts.skip(1)) {
        expect(request, contains('共用 1000'));
        expect(request, contains('"refs"'));
      }
    },
  );
  test(
    'mixed topics render as short bullets without polluting the next draft',
    () async {
      await put('song', '副歌降调还没试');
      await put('book', '想再读一遍结尾');
      final points = jsonEncode({
        'items': [
          {
            'text': '【编曲】副歌降调，尚未试唱',
            'refs': ['s0'],
          },
          {
            'text': '想重读小说结尾',
            'refs': ['s1'],
          },
        ],
        'drop': [],
      });
      final v = await service([empty, points, approve]).update('c');
      expect(v!.text, '• 【编曲】副歌降调，尚未试唱\n• 想重读小说结尾');
      expect((await service([]).load()).text, v.text);
      expect(prompts[1], contains('不设固定栏目'));
      expect(prompts[2], contains('每个 item 只写一个重点'));
      await put('more', '嗯');
      final same = points.replaceAll('s0', 'p0').replaceAll('s1', 'p1');
      final again = await service([
        empty,
        same,
        approve,
      ], lang: MemoryPromptLang.en).update('c');
      expect(again!.text, v.text);
      expect(packets.last['previous']['p1'], '想重读小说结尾');
      expect(prompts.last, contains('One point per item'));
    },
  );

  test(
    'editing, replay, restore and clear respect the two independent switches',
    () async {
      final d = service([]);
      await d.editNote(0, '项目甲\n计划乙\n项目甲');
      final frozen = await d.freezeOpening('other');
      expect(await d.readOpening(frozen), ['项目甲', '计划乙']);
      await d.configure(1, automatic: false, hours: 5, limit: 500);
      expect(await d.readOpening(frozen), hasLength(2));
      await d.configure(2, inject: false);
      expect(await d.readOpening(frozen), isEmpty);
      expect(await d.freezeOpening('other'), isNull);
      await d.configure(3, inject: true);
      await d.editNote(4, '新计划');
      expect(await d.readOpening(frozen), ['项目甲', '计划乙']);
      expect((await d.overview()).current.text, contains('新计划'));
      await expectLater(d.restore(4), throwsA(DigestFailure.stale));
      await d.restore(5);
      final info = await d.overview();
      expect(info.current.text, contains('项目甲'));
      expect(info.options.automatic, isFalse);
      expect(info.options.hours, 5);
      expect(info.options.limit, 500);
      await d.clear(6);
      expect((await d.overview()).prior, isNull);
      await d.editNote(7, '另起一段');
      expect(await d.readOpening(frozen), isEmpty);
      expect(jsonEncode((await d.overview()).logs), isNot(contains('项目甲')));
      await d.clearLogs();
      expect((await d.overview()).logs, isEmpty);
      expect((await d.overview()).current.text, contains('另起一段'));
    },
  );

  test(
    'failed and successful processing log only metrics and preserve preferences',
    () async {
      final d = service(['oops', 'oops', empty, draft, approve]);
      await put('x', '准备测试离线编译');
      await d.configure(0, automatic: false, limit: 600);
      await expectLater(d.update('c'), throwsA(anything));
      expect((await d.overview()).logs.single['error'], isNotNull);
      await d.update('c');
      final info = await d.overview();
      expect(info.options.automatic, isFalse);
      expect(info.logs.first['messages'], 1);
      expect(jsonEncode(info.logs), isNot(contains('离线编译')));
      await d.clear(info.current.revision);
      expect(await d.update('c'), isNull);
    },
  );

  test(
    'manual batches resume and restart without losing progress on failure',
    () async {
      for (var i = 0; i < 61; i++) {
        await put('id$i', '编译测试 $i');
      }
      final d = service([empty, draft, approve, empty, keep, approve]);
      final one = (await d.update('c'))!;
      expect(one.hasMore, isTrue);
      final first = await reader.progress('c', one.cursor('c'));
      expect(first.done, 60);
      expect(first.total, 61);
      final two = (await d.update('c'))!;
      expect(two.hasMore, isFalse);
      expect(two.cursor('c')!.count, 61);
      expect(await d.update('c'), isNull);
      await expectLater(
        service(['bad', 'bad']).update('c', restart: true),
        throwsA(DigestFailure.invalid),
      );
      expect((await d.load()).cursor('c')!.count, 61);
      final reloaded = (await service([
        empty,
        keep,
        approve,
      ]).update('c', restart: true))!;
      expect(reloaded.hasMore, isTrue);
      expect(reloaded.cursor('c')!.count, 60);
      expect(reloaded.text, two.text);
    },
  );

  test('an archived long-term source hides the derived point', () async {
    owner = owner.copyWith(enableMemory: true);
    await put('u', '上次想试什么');
    final prefs = BusinessPreferences(BusinessRepository(db));
    await prefs.load();
    final store = MemoryRepository(prefs);
    final m = await store.create(
      scope: MemoryScope.global,
      type: MemoryType.workflow,
      content: '准备测试离线编译',
      source: MemorySource.manual,
    );
    final lookup = jsonEncode({
      'calls': [
        {'tool': 'memory_read', 'id': m.id},
      ],
    });
    final note = await service([
      lookup,
      empty,
      draft.replaceAll('s0', 's1'),
      approve,
    ]).update('c');
    expect(note!.sourceIds, [m.id]);
    expect(packets.last['evidence']['s1']['role'], 'memory');
    await store.archive(m.id);
    expect((await service([]).load()).text, isEmpty);
  });

  test(
    'an explicit replacement retires an old plan; a new conversation shares the note but has its own cursor',
    () async {
      await put('old', '准备测试离线编译');
      await service([empty, draft, approve]).update('c');
      await repo.putConversation(
        Conversation(
          id: 'second',
          title: 'Next',
          assistantId: 'a',
          extras: chat.extras,
        ),
      );
      await repo.putMessage(
        ChatMessage(
          id: 'new',
          conversationId: 'second',
          role: 'user',
          content: '已经完成测试',
        ),
      );
      final note = await service([
        empty,
        '{"items":[{"text":"已完成离线编译测试","refs":["s0"]}],"drop":["p0"]}',
        approve,
      ]).update('second');
      expect(note!.sourceIds, ['new']);
      expect(note.cursor('c')!.count, 1);
      expect(note.cursor('second')!.count, 1);
      expect((await service([]).load()).text, '已完成离线编译测试');
    },
  );

  test(
    'review sees raw evidence when investigation misses a plan and can correct the draft',
    () async {
      await put('u', '我考虑周末测试离线编译，还没决定');
      final result = (await service([empty, draft, corrected]).update('c'))!;
      expect(prompts[1], contains('近况笔记'));
      expect(prompts[2], contains('独立校对'));
      expect(packets.last['evidence']['s0']['text'], contains('还没决定'));
      expect(packets.last['draft'], jsonDecode(draft));
      expect(result.sourceIds, ['u']);
      final loaded = await service([]).load();
      expect(loaded.text, '用户考虑周末测试离线编译');
      expect(loaded.cursor('c')!.count, 1);
      expect(await service([]).update('c'), isNull);
      expect(prompts, hasLength(3));
    },
  );
  test(
    'missing drop defaults to no deletions for draft and correction',
    () async {
      await put('u', '考虑周末测试离线编译');
      String omit(String s) => s.replaceFirst(',"drop":[]', '');
      final first = await service([
        empty,
        omit(draft),
        omit(corrected),
      ]).update('c');
      expect(first!.text, '用户考虑周末测试离线编译');
      expect(packets.last['draft'], jsonDecode(draft));
      expect(prompts, hasLength(3));
      await put('n', '其他照旧');
      final second = await service([
        empty,
        omit(corrected.replaceFirst('s0', 'p0')),
        approve,
      ]).update('c');
      expect(second!.text, first.text);
      expect(second.cursor('c')!.count, 2);
    },
  );

  test('missing drop cannot erase history or hide malformed fields', () async {
    await put('u', '准备测试离线编译');
    await service([empty, draft, approve]).update('c');
    await put('n', '待定');
    for (final bad in [
      '{"items":[]}',
      '{"drop":[]}',
      '{"items":[],"unexpected":[]}',
      keep.replaceFirst('"drop":[]', '"drop":null'),
      keep.replaceFirst('"drop":[]', '"drops":[]'),
      keep.replaceFirst('"drop":[]', '"drop":["p0"]'),
    ]) {
      await expectLater(
        service([empty, bad]).update('c'),
        throwsA(DigestFailure.invalid),
      );
      final original = await service([]).load();
      expect(original.text, '准备测试离线编译');
      expect(original.cursor('c')!.count, 1);
    }
  });

  test('a single fenced JSON reply is accepted in all three passes', () async {
    await put('u', '准备测试离线编译');
    String wrap(String json) => ' ```json\n$json\n``` ';
    for (final bad in [
      'prefix ${wrap(empty)}',
      '${wrap(empty)} extra',
      '${wrap(empty)}\n${wrap(empty)}',
    ]) {
      await expectLater(
        service([bad, bad]).update('c'),
        throwsA(DigestFailure.invalid),
      );
    }
    final result = await service([
      wrap(empty),
      wrap(draft),
      wrap(approve),
    ]).update('c');
    expect(result!.text, '准备测试离线编译');
  });

  test('old note copied exactly and appended data only on next pass', () async {
    await put('u', '准备测试离线编译 原文');
    await service([empty, draft, approve]).update('c');
    await put('n', '今天吃了饭');
    final v2 = (await service([
      empty,
      keep,
      approve,
    ], lang: MemoryPromptLang.en).update('c'))!;
    expect(prompts.last, contains('Independently'));
    expect(packets.last['previous']['p0'], v2.text);
    expect(jsonEncode(packets.last), isNot(contains('原文')));
    expect(v2.revision, 2);
    expect(v2.cursor('c')!.count, 2);
  });
  test(
    'rejected, broken and oversized drafts do not advance progress or lose older items',
    () async {
      await put('u', '准备测试离线编译');
      await service([empty, draft, approve]).update('c');
      await put('n', '有人说不能用');
      final tooLong = jsonEncode({
        'items': [
          {
            'text': '词' * 1001,
            'refs': ['s0'],
          },
        ],
        'drop': ['p0'],
      });
      for (final e in [
        ([empty, keep, '{"accept":false}'], DigestFailure.rejected),
        ([empty, keep, 'garbage'], DigestFailure.invalid),
        ([empty, draft], DigestFailure.invalid),
        ([empty, keep.replaceAll('p0', 's999')], DigestFailure.invalid),
        ([empty, keep.replaceFirst('准备', '已经')], DigestFailure.invalid),
        ([empty, tooLong], DigestFailure.limit),
      ]) {
        await expectLater(service(e.$1).update('c'), throwsA(e.$2));
        final original = await service([]).load();
        expect(original.text, '准备测试离线编译');
        expect(original.cursor('c')!.count, 1);
      }
    },
  );
  test(
    'review timeout, permission revocation and concurrent updates cannot publish stale results',
    () async {
      await put('u', '准备测试离线编译');
      DigestSynthesis challenge(Future<void> Function() hook) {
        final replies = [empty, draft, approve];
        return DigestSynthesis(
          DigestAgent(reader, (_, input, t) async {
            if (replies.length == 1) await hook();
            return replies.removeAt(0);
          }),
          language: MemoryPromptLang.zh,
        );
      }

      await expectLater(
        challenge(() async {
          throw TimeoutException('late');
        }).update('c'),
        throwsA(DigestFailure.timeout),
      );
      expect((await service([]).load()).revision, 0);
      await expectLater(
        challenge(() async {
          temporary = true;
        }).update('c'),
        throwsA(DigestFailure.stale),
      );
      temporary = false;
      await expectLater(
        challenge(() async {
          await service([empty, draft, corrected]).update('c');
        }).update('c'),
        throwsA(DigestFailure.stale),
      );
      expect((await service([]).load()).text, '用户考虑周末测试离线编译');
    },
  );
  test(
    'assistant and workspace isolation; excluded or deleted source disappears',
    () async {
      await put('u', '准备测试离线编译');
      await service([empty, draft, approve]).update('c');
      final other = DigestReader(
        repo,
        assistant: () => owner,
        workspaceId: null,
        isTemporary: (_) => false,
      );
      expect(
        (await DigestSynthesis(
          DigestAgent(other, (_, i, t) async => ''),
          language: MemoryPromptLang.en,
        ).load()).text,
        isEmpty,
      );
      final saved = owner;
      owner = Assistant(
        id: 'b',
        name: 'b',
        allowPastConversationRecall: true,
        generateConversationSummary: true,
      );
      expect((await service([]).load()).text, isEmpty);
      owner = saved;
      await repo.putConversation(
        chat.copyWith(
          extras: {...chat.extras, Conversation.excludeSummaryKey: true},
        ),
      );
      expect((await service([]).load()).text, isEmpty);
      await repo.putConversation(chat);
      await repo.deleteMessage('u');
      expect((await service([]).load()).text, isEmpty);
      final cleared = (await service([]).update('c'))!;
      expect(cleared.cursor('c')!.count, 0);
    },
  );
}
