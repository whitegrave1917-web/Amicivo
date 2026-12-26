import 'dart:convert';
import 'package:Cuplivo/core/database/app_database.dart';
import 'package:Cuplivo/core/database/chat_database_repository.dart';
import 'package:Cuplivo/core/models/assistant.dart';
import 'package:Cuplivo/core/models/chat_message.dart';
import 'package:Cuplivo/core/models/conversation.dart';
import 'package:Cuplivo/core/models/message_part.dart';
import 'package:Cuplivo/core/models/workspace_binding.dart';
import 'package:Cuplivo/core/services/memory/digest_reader.dart';
import 'package:Cuplivo/core/utils/token_estimator.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late ChatDatabaseRepository repo;
  late DigestReader reader;
  late Assistant owner;
  late Conversation chat;
  var temporary = false;
  Future<void> put(
    String id,
    String content, {
    String role = 'user',
    String? group,
    int version = 0,
    bool streaming = false,
    List<MessagePart>? parts,
  }) => repo.putMessage(
    ChatMessage(
      id: id,
      conversationId: 'c',
      role: role,
      content: content,
      parts: parts,
      groupId: group,
      version: version,
      isStreaming: streaming,
    ),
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
  test(
    'search hits locate selected dialogue and cannot bypass exclusions',
    () async {
      await put('a', 'first plan');
      await put('b', 'Flutter compiler', role: 'assistant');
      await put('d', 'second plan');
      final hit = (await reader.search('c', 'compiler')).single;
      expect(hit.messageId, 'b');
      final lines = await reader.context('c', hit.messageId, radius: 1);
      expect(lines.map((s) => jsonDecode(s)['id']), ['a', 'b', 'd']);
      expect(await reader.context('c', 'absent'), isEmpty);
      await repo.putConversation(
        chat.copyWith(
          extras: {...chat.extras, Conversation.excludeSummaryKey: true},
        ),
      );
      expect(await reader.search('c', 'compiler'), isEmpty);
      expect(await reader.context('c', 'b'), isEmpty);
    },
  );

  test(
    'raw selected text only, even when the earlier summary missed it',
    () async {
      await put('u', 'plan');
      await put('a', 'old', role: 'assistant');
      await put(
        'b',
        'new',
        role: 'assistant',
        group: 'a',
        version: 1,
        parts: const [
          TextPart('new'),
          ReasoningPart('private'),
          ImagePart(uri: 'hidden.png'),
          TextPart(' plan'),
        ],
      );
      final batch = (await reader.read('c'))!;
      expect(batch.lines.map((s) => jsonDecode(s)['text']), [
        'plan',
        'new plan',
      ]);
      expect(batch.lines.map((s) => jsonDecode(s)['role']), [
        'user',
        'assistant',
      ]);
      expect(jsonEncode(batch.next.toJson()), isNot(contains('plan')));
      await repo.setSelectedVersion(
        conversationId: 'c',
        groupId: 'a',
        version: 0,
      );
      expect(await reader.isCurrent('c', batch.next), isFalse);
      final changed = (await reader.read('c', after: batch.next))!;
      expect(changed.restarted, isTrue);
      expect(jsonDecode(changed.lines.last)['text'], 'old');
    },
  );
  test(
    'a failed pass can retry without advancing, then resume after restart',
    () async {
      for (var i = 0; i < 65; i++) {
        await put('m$i', 'plan $i');
      }
      final first = (await reader.read('c'))!;
      expect(first.lines, hasLength(60));
      expect(first.hasMore, isTrue);
      expect((await reader.read('c'))!.lines, first.lines);
      final cursor = DigestCursor.parse(
        jsonDecode(jsonEncode(first.next.toJson())),
      )!;
      final last = (await reader.read('c', after: cursor))!;
      expect(last.lines, hasLength(5));
      expect(jsonDecode(last.lines.first)['id'], 'm60');
      expect(await reader.read('c', after: last.next), isNull);
      await put('extra', 'next');
      expect(await reader.isCurrent('c', last.next), isTrue);
      expect(
        jsonDecode(
          (await reader.read('c', after: last.next))!.lines.single,
        )['text'],
        'next',
      );
    },
  );
  test(
    'oversized messages resume at Unicode boundaries with no lost middle',
    () async {
      final original = '计划🐺 "quoted"\n' * 200;
      await put('u', original);
      DigestCursor? cursor;
      final parts = <String>[];
      for (var i = 0; i < 100; i++) {
        final next = await reader.read('c', after: cursor, budget: 160);
        if (next == null) break;
        final line = next.lines.single;
        expect(estimateTokens(line) + 1, lessThanOrEqualTo(160));
        parts.add(jsonDecode(line)['text'] as String);
        cursor = next.next;
      }
      expect(parts.length, greaterThan(1));
      expect(parts.join(), original);
    },
  );
  test(
    'exclusions and scope changes invalidate material before publication',
    () async {
      await put('u', 'plan');
      final batch = (await reader.read('c'))!;
      temporary = true;
      expect(await reader.read('c'), isNull);
      temporary = false;
      final enabled = owner;
      owner = owner.copyWith(allowPastConversationRecall: false);
      expect(await reader.isCurrent('c', batch.next), isFalse);
      owner = enabled.copyWith(generateConversationSummary: false);
      expect(await reader.read('c'), isNull);
      owner = enabled;
      for (final other in [
        chat.copyWith(assistantId: 'b'),
        chat.copyWith(extras: {WorkspaceBinding.keyId: 'different'}),
        chat.copyWith(
          extras: {...chat.extras, Conversation.excludeSummaryKey: true},
        ),
        chat.copyWith(
          extras: {...chat.extras, Conversation.groupChatIdKey: 'group'},
        ),
      ]) {
        await repo.putConversation(other);
        expect(await reader.read('c'), isNull);
        expect(await reader.isCurrent('c', batch.next), isFalse);
      }
    },
  );
  test('deleted source forces replacement even if nothing remains', () async {
    await put('u', 'forget me');
    final cursor = (await reader.read('c'))!.next;
    await repo.deleteMessage('u');
    final cleared = (await reader.read('c', after: cursor))!;
    expect(cleared.restarted, isTrue);
    expect(cleared.lines, isEmpty);
  });
  test('a streaming reply defers the batch', () async {
    await put('u', 'question');
    await put('a', 'partial', role: 'assistant', streaming: true);
    expect(await reader.read('c'), isNull);
  });
}
