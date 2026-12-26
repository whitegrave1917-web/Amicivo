import 'dart:convert';
import 'dart:io';
import 'package:Cuplivo/core/providers/settings_provider.dart';
import 'package:Cuplivo/core/models/reasoning_request.dart';
import 'package:Cuplivo/core/database/app_database.dart';
import 'package:Cuplivo/core/database/chat_database_repository.dart';
import 'package:Cuplivo/core/models/assistant.dart';
import 'package:Cuplivo/core/models/chat_message.dart';
import 'package:Cuplivo/core/models/conversation.dart';
import 'package:Cuplivo/core/models/message_part.dart';
import 'package:Cuplivo/core/models/workspace_binding.dart';
import 'package:Cuplivo/core/services/memory/digest_reader.dart';
import 'package:Cuplivo/core/services/memory/digest_agent.dart';
import 'package:Cuplivo/core/services/memory/memory_repository.dart';
import 'package:Cuplivo/core/models/memory_entry.dart';
import 'package:Cuplivo/core/database/business_preferences.dart';
import 'package:Cuplivo/core/database/business_repository.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _Settings implements SettingsProvider {
  _Settings(this.config);
  final ProviderConfig config;
  @override
  String? get summaryModelProvider => config.id;
  @override
  String? summaryModelId = 'digest-test';
  @override
  bool get legacyMemoryMode => false;
  @override
  Map<String, ProviderConfig> get providerConfigs => {config.id: config};
  @override
  ReasoningRequest summaryGenerationReasoningFor(Assistant? assistant) =>
      ReasoningRequest.auto;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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
      enableMemory: true,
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

  Future<void> seed() async => put('new', '还是上次那个方案吧。');
  const done = '{"findings":[]}';
  const search =
      '{"calls":[{"tool":"chat_search","chat":"c0","query":"compiler"}]}';
  DigestAgent scripted(List<String> steps) =>
      DigestAgent(reader, (_, input, t) async => steps.removeAt(0));
  test(
    'configured summary transport uses only local read actions and never silently falls back',
    () async {
      await put('new', 'compiler notes');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <Map<String, dynamic>>[];
      server.listen((request) async {
        requests.add(jsonDecode(await utf8.decoder.bind(request).join()));
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': requests.length == 1 ? search : done,
                },
              },
            ],
          }),
        );
        await request.response.close();
      });
      final settings = _Settings(
        ProviderConfig(
          id: 'local-test',
          name: 'Local',
          enabled: true,
          apiKey: 'not-a-real-key',
          baseUrl: 'http://127.0.0.1:${server.port}/v1',
          providerType: ProviderKind.openai,
          models: const ['digest-test'],
        ),
      );
      final agent = DigestAgent(
        reader,
        DigestAgent.configuredModel(settings, reader),
      );
      final result = await agent.investigate('c');
      expect(result!.rounds, 2);
      expect(requests, hasLength(2));
      for (final request in requests) {
        expect(request['model'], 'digest-test');
        expect(request['tools'], isNull);
      }
      final second = jsonDecode(requests.last['messages'].last['content']);
      expect(second['results'].single['rows'].single['text'], 'compiler notes');
      settings.summaryModelId = null;
      await expectLater(
        agent.investigate('c'),
        throwsA(DigestFailure.unavailable),
      );
      expect(requests, hasLength(2));
    },
  );

  test(
    'follow a reference to another chat and verify adjacent original evidence',
    () async {
      await seed();
      final earlier = Conversation(
        id: 'old',
        title: '开发',
        assistantId: 'a',
        extras: chat.extras,
      );
      await repo.putConversation(earlier);
      for (final msg in [('old1', 'compiler options'), ('old2', '选第二个，离线编译')]) {
        await repo.putMessage(
          ChatMessage(
            id: msg.$1,
            conversationId: 'old',
            role: 'user',
            content: msg.$2,
          ),
        );
      }
      final inputs = <String>[];
      final agent = DigestAgent(reader, (_, input, t) async {
        inputs.add(input);
        final data = jsonDecode(input);
        if (inputs.length == 1) return search.replaceFirst('c0', 'c1');
        if (inputs.length == 2) {
          return '{"calls":[{"tool":"read_message_context","chat":"c1","id":"old1"}]}';
        }
        final ref = data['results'][1]['rows'][1]['ref'];
        return jsonEncode({
          'findings': [
            {
              'text': '准备离线编译',
              'refs': ['s0', ref],
            },
          ],
        });
      });
      final result = (await agent.investigate('c', recent: [earlier]))!;
      expect(inputs.first, isNot(contains('离线编译')));
      expect(inputs[1], contains('compiler options'));
      expect(inputs.last, contains('离线编译'));
      expect(result.tools, ['chat_search', 'read_message_context']);
      expect(result.findings.single.sources.last.id, 'old2');
      expect(result.findings.single.sources.last.conversationId, 'old');
      expect(result.rounds, 3);
      expect(await agent.investigate('c', after: result.batch.next), isNull);
      expect(inputs, hasLength(3));
    },
  );
  test(
    'mixed read calls preserve memory evidence, filter other assistants and detect archival',
    () async {
      await seed();
      final prefs = BusinessPreferences(BusinessRepository(db));
      await prefs.load();
      final store = MemoryRepository(prefs);
      final m = await store.create(
        scope: MemoryScope.global,
        type: MemoryType.workflow,
        content: 'compiler global',
        source: MemorySource.manual,
      );
      final other = await store.create(
        scope: MemoryScope.assistant,
        assistantId: 'other',
        type: MemoryType.workflow,
        content: 'compiler hidden',
        source: MemorySource.manual,
      );
      final inputs = <String>[];
      final agent = DigestAgent(reader, (_, input, t) async {
        inputs.add(input);
        if (inputs.length == 1) {
          return jsonEncode({
            'calls': [
              {'tool': 'memory_search_profile', 'query': 'compiler'},
              {'tool': 'memory_read', 'id': other.id},
              {'tool': 'memory_read', 'id': m.id},
            ],
          });
        }
        await store.archive(m.id);
        return done;
      });
      await expectLater(agent.investigate('c'), throwsA(DigestFailure.stale));
      expect(inputs.last, isNot(contains('compiler hidden')));
      expect(
        jsonDecode(inputs.last)['results'][0]['rows'][0]['text'],
        'compiler global',
      );
      expect(
        jsonDecode(inputs.last)['results'][2]['rows'][0]['text'],
        'compiler global',
      );
    },
  );
  test(
    'excluded threads never appear in the catalog and fabricated handles fail closed',
    () async {
      await seed();
      final other = Conversation(
        id: 'other',
        title: 'private',
        assistantId: 'a',
        extras: {...chat.extras, Conversation.excludeSummaryKey: true},
      );
      await repo.putConversation(other);
      String? sent;
      final agent = DigestAgent(reader, (_, input, t) async {
        sent = input;
        return search.replaceFirst('c0', 'c1');
      });
      await expectLater(
        agent.investigate('c', recent: [other]),
        throwsA(DigestFailure.denied),
      );
      expect(sent, isNot(contains('private')));
    },
  );
  for (final example in [
    (
      'write',
      '{"calls":[{"tool":"memory_delete","id":"new"}]}',
      DigestFailure.denied,
    ),
    (
      'unsupported fields',
      '{"calls":[{"tool":"chat_search","query":"x","chat":"c0","extra":1}]}',
      DigestFailure.invalid,
    ),
    (
      'missing evidence',
      '{"findings":[{"text":"false","refs":["s999"]}]}',
      DigestFailure.invalid,
    ),
    ('malformed json', 'not json', DigestFailure.invalid),
  ]) {
    test('reject ${example.$1} and preserve retry', () async {
      await seed();
      await expectLater(
        scripted([example.$2, example.$2]).investigate('c'),
        throwsA(example.$3),
      );
      expect(
        (await scripted([done]).investigate('c'))!.batch.lines.single,
        contains('上次'),
      );
    });
  }
  test('one non-JSON response can recover without rerunning a read', () async {
    await seed();
    final result = await scripted([
      search,
      'unrelated words',
      done,
    ]).investigate('c');
    expect(result!.rounds, 3);
    expect(result.tools, hasLength(1));
    await expectLater(
      scripted(['bad', 'bad', done]).investigate('c'),
      throwsA(DigestFailure.invalid),
    );
    await expectLater(
      DigestAgent(
        reader,
        (_, i, t) async => 'bad',
        maxRounds: 1,
      ).investigate('c'),
      throwsA(DigestFailure.invalid),
    );
  });
  test('stop on repeated reads and enforce round and call limits', () async {
    await seed();
    await expectLater(
      scripted([search, search]).investigate('c'),
      throwsA(DigestFailure.repeated),
    );
    await expectLater(
      DigestAgent(
        reader,
        (_, i, t) async => search,
        maxRounds: 1,
      ).investigate('c'),
      throwsA(DigestFailure.limit),
    );
    await expectLater(
      DigestAgent(
        reader,
        (_, i, t) async => search,
        maxCalls: 0,
      ).investigate('c'),
      throwsA(DigestFailure.limit),
    );
  });
  test(
    'disabled memory and permission revocation reject outstanding actions',
    () async {
      await seed();
      owner = owner.copyWith(enableMemory: false);
      await expectLater(
        scripted([
          '{"calls":[{"tool":"memory_read","id":"x"}]}',
        ]).investigate('c'),
        throwsA(DigestFailure.denied),
      );
      await expectLater(
        DigestAgent(reader, (_, i, t) async {
          temporary = true;
          return done;
        }).investigate('c'),
        throwsA(DigestFailure.stale),
      );
    },
  );
  test('model timeout and transport failures preserve progress', () async {
    await seed();
    await expectLater(
      DigestAgent(
        reader,
        (_, i, t) async => throw StateError('error'),
      ).investigate('c'),
      throwsA(DigestFailure.unavailable),
    );
    await expectLater(
      DigestAgent(
        reader,
        (_, i, t) =>
            Future.delayed(const Duration(milliseconds: 300), () => done),
        timeout: const Duration(milliseconds: 100),
      ).investigate('c'),
      throwsA(DigestFailure.timeout),
    );
    expect(
      (await scripted([done]).investigate('c'))!.batch.lines.single,
      contains('上次'),
    );
  });
}
