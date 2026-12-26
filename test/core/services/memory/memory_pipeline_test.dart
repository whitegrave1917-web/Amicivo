import 'dart:convert';
import 'package:Cuplivo/features/home/services/message_generation_service.dart';
import 'package:Cuplivo/core/database/generation_run.dart';
import 'package:Cuplivo/core/services/memory/digest_synthesis.dart';
import 'package:Cuplivo/core/services/memory/digest_agent.dart';
import 'package:Cuplivo/core/models/conversation.dart';
import 'package:Cuplivo/features/home/services/recent_chat_summaries.dart';
import 'package:Cuplivo/core/services/api/request_history_context.dart';
import 'package:Cuplivo/core/services/api/request_image_context.dart';
import 'package:Cuplivo/core/utils/multimodal_input_utils.dart';
import 'dart:io';

import 'package:Cuplivo/core/database/app_database.dart';
import 'package:Cuplivo/core/database/business_data.dart';
import 'package:Cuplivo/core/database/business_preferences.dart';
import 'package:Cuplivo/core/database/business_repository.dart';
import 'package:Cuplivo/core/database/chat_database_repository.dart';
import 'package:Cuplivo/core/models/assistant.dart';
import 'package:Cuplivo/core/models/reasoning_request.dart';
import 'package:Cuplivo/core/models/chat_message.dart';
import 'package:Cuplivo/core/models/message_part.dart';
import 'package:Cuplivo/core/models/memory_entry.dart';
import 'package:Cuplivo/core/providers/assistant_provider.dart';
import 'package:Cuplivo/core/providers/memory_provider_v2.dart';
import 'package:Cuplivo/core/providers/settings_provider.dart';
import 'package:Cuplivo/core/services/chat/chat_service.dart';
import 'package:Cuplivo/core/services/memory/memory_gatekeeper.dart';
import 'package:Cuplivo/core/services/memory/memory_lifecycle_logs.dart';
import 'package:Cuplivo/core/services/memory/memory_pipeline.dart';
import 'package:Cuplivo/core/services/memory/memory_prompts.dart';
import 'package:Cuplivo/core/services/memory/memory_repository.dart';
import 'package:Cuplivo/core/services/memory/memory_trace.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CountingTextRepository extends ChatDatabaseRepository {
  _CountingTextRepository(super.db);

  final textReads = <int>[];

  @override
  Future<List<ChatMessageText>> getMessageTexts(
    List<String> ids, {
    int? trimmedPrefixLength,
    int? previewLength,
  }) {
    textReads.add(ids.length);
    return super.getMessageTexts(
      ids,
      trimmedPrefixLength: trimmedPrefixLength,
      previewLength: previewLength,
    );
  }
}

class _FakePathProviderPlatform extends PathProviderPlatform {
  _FakePathProviderPlatform(this.path);

  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getApplicationCachePath() async => '$path/cache';

  @override
  Future<String?> getTemporaryPath() async => '$path/tmp';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase database;
  late BusinessPreferences preferences;
  late ChatDatabaseRepository chatRepository;
  late MemoryRepository memoryRepository;
  late ChatService chatService;
  late SettingsProvider settings;
  late AssistantProvider assistants;
  late List<String> modelPrompts;
  late MemoryPipelineService pipeline;
  late MemoryLifecycleLogs lifecycleLogs;
  late MemoryTraceRecorder traceRecorder;
  late Directory tempDir;
  late PathProviderPlatform previousPathProvider;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('kelivo_memory_pipeline_');
    previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProviderPlatform(tempDir.path);

    database = AppDatabase.open(file: File('${tempDir.path}/chat.sqlite'));
    final businessRepository = BusinessRepository(database);
    preferences = BusinessPreferences(businessRepository);
    chatRepository = ChatDatabaseRepository(database);
    lifecycleLogs = MemoryLifecycleLogs(
      directory: () async => Directory('${tempDir.path}/logs'),
    );
    traceRecorder = MemoryTraceRecorder(true, lifecycleLogs);
    memoryRepository = MemoryRepository(
      preferences,
      lifecycleLogs: lifecycleLogs,
    );
    await chatRepository.ensureReady();
    await preferences.load();

    chatService = ChatService(existingRepository: chatRepository);
    await chatService.init();

    settings = SettingsProvider(preferences);
    await settings.loaded;
    await settings.setMemoryModel('openai', 'gpt-test');
    await settings.setMemoryPromptLang('zh');

    // Seed a listed model so existence check passes.
    final cfg = settings.getProviderConfig('openai');
    await settings.setProviderConfig(
      'openai',
      cfg.copyWith(models: ['gpt-test']),
    );

    assistants = AssistantProvider(
      preferences: preferences,
      chatService: chatService,
    );
    await assistants.loaded;

    final memoryV2 = MemoryProviderV2(
      repository: memoryRepository,
      chatRepository: chatRepository,
    );

    modelPrompts = [];
    pipeline = MemoryPipelineService(
      traceRecorder: traceRecorder,
      chatService: chatService,
      repository: memoryRepository,
      chatRepository: chatRepository,
      settings: () => settings,
      assistants: () => assistants,
      memoryV2: () => memoryV2,
      generateText:
          ({
            required ProviderConfig config,
            required String modelId,
            required String prompt,
            String? conversationId,
            ReasoningRequest reasoning = ReasoningRequest.auto,
          }) async {
            modelPrompts.add(prompt);
            return '<gate><user_memory>false</user_memory></gate>';
          },
    );
  });

  tearDown(() async {
    PathProviderPlatform.instance = previousPathProvider;
    await chatService.close();
    await database.close();
    traceRecorder.dispose();
    await lifecycleLogs.read();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<void> seedAssistant(String id) async {
    final raw = preferences.getString(BusinessEntityKind.assistant.sourceKey);
    final list = <Map<String, dynamic>>[
      if (raw != null && raw.isNotEmpty)
        for (final item in jsonDecode(raw) as List)
          (item as Map).cast<String, dynamic>(),
    ];
    if (!list.any((item) => item['id'] == id)) {
      list.add({
        'id': id,
        'name': id,
        'enableMemory': true,
        'autoOrganizeMemory': true,
      });
    }
    await preferences.setString(
      BusinessEntityKind.assistant.sourceKey,
      jsonEncode(list),
    );
  }

  Assistant assistant({
    MemorySmartAddMode mode = MemorySmartAddMode.batched,
    MemoryWriteScope scope = MemoryWriteScope.alwaysGlobal,
  }) {
    return Assistant(
      id: 'a1',
      name: 'A1',
      enableMemory: true,
      autoOrganizeMemory: true,
      memorySmartAddMode: mode,
      memoryWriteScope: scope,
    );
  }

  List<({ChatMessage message, int order})> sampleWindow({
    required String conversationId,
    int endOrder = 3,
  }) {
    return [
      (
        message: ChatMessage(
          role: 'user',
          content: '我是大学生，学软件工程。',
          conversationId: conversationId,
        ),
        order: endOrder - 1,
      ),
      (
        message: ChatMessage(
          role: 'assistant',
          content: '了解了。',
          conversationId: conversationId,
        ),
        order: endOrder,
      ),
    ];
  }

  test(
    'continuity freezes the first opening, follows permissions and ignores recent summary count',
    () async {
      await seedAssistant('a1');
      final who = assistant().copyWith(
        allowPastConversationRecall: true,
        generateConversationSummary: true,
        recentSummaryLimit: 0,
      );
      final src = await chatService.createConversation(assistantId: 'a1');
      final target = await chatService.createConversation(assistantId: 'a1');
      Future<String> read(Conversation c, {bool persist = true}) =>
          RecentChatSummaries.resolve(
            chatService,
            c,
            who,
            legacy: false,
            persist: persist,
            chinese: true,
          );
      Future<void> publish(String point, {bool replace = false}) async {
        await chatRepository.putMessage(
          ChatMessage(role: 'user', content: point, conversationId: src.id),
        );
        final local = DigestSynthesis.local(chatService, who, src)!;
        final replies = [
          '{"findings":[]}',
          jsonEncode({
            'items': [
              {
                'text': point,
                'refs': ['s0'],
              },
            ],
            'drop': [if (replace) 'p0'],
          }),
          '{"accept":true}',
        ];
        await DigestSynthesis(
          DigestAgent(local.reader, (_, i, t) async => replies.removeAt(0)),
          language: MemoryPromptLang.zh,
        ).update(src.id);
      }

      final blank = await chatService.createConversation(assistantId: 'a1');
      expect(await read(blank), isEmpty);
      await publish('idea <A>');
      expect(await read(blank), isEmpty);

      final first = await read(target, persist: false);
      expect(first, contains('idea &lt;A&gt;'));
      expect(first, contains('<continuity_summary>'));
      expect(first, isNot(contains('<recent_chats>')));
      expect(
        chatService.getConversation(target.id)!.extras,
        isNot(contains(RecentChatSummaries.key)),
      );
      expect(await read(target), first);
      await publish('plan B', replace: true);
      expect(await read(target), first);
      final next = await chatService.createConversation(assistantId: 'a1');
      expect(await read(next), contains('plan B'));
      expect(await read(src), isEmpty);
      final other = await chatService.createConversation(
        assistantId: 'a1',
        extras: {'workspace.id': 'w'},
      );
      expect(await read(other), isEmpty);
      await chatService.saveSummarySettings(
        chatService.getConversation(src.id)!.copyWith(),
        summary: 'hidden',
        excluded: true,
        cursor: 2,
      );
      expect(await read(target), isEmpty);
    },
  );

  test(
    'opening snapshot is scoped, frozen, removable and previewed without writes',
    () async {
      await seedAssistant('a1');
      await seedAssistant('a2');
      final who = assistant().copyWith(
        allowPastConversationRecall: true,
        generateConversationSummary: true,
        recentSummaryLimit: 1,
      );
      final old = await chatService.createConversation(assistantId: 'a1');
      await chatService.updateConversationSummary(old.id, 'older', 2);
      final source = await chatService.createConversation(assistantId: 'a1');
      await chatService.updateConversationSummary(source.id, 'hello <end>', 2);
      for (final c in [
        await chatService.createConversation(assistantId: 'a2'),
        await chatService.createConversation(
          assistantId: 'a1',
          extras: {'workspace.id': 'elsewhere'},
        ),
      ]) {
        await chatService.updateConversationSummary(c.id, 'hidden', 1);
      }
      final current = await chatService.createConversation(
        assistantId: 'a1',
        extras: {'unrelated': 1},
      );
      await chatService.updateConversationSummary(current.id, 'self', 1);
      Future<String> read({bool persist = true, Assistant? override}) =>
          RecentChatSummaries.resolve(
            chatService,
            current,
            override ?? who,
            legacy: false,
            persist: persist,
            chinese: true,
          );
      final preview = await read(persist: false);
      expect(preview, contains('hello &lt;end&gt;'));
      expect(
        preview,
        matches(
          RegExp(
            r'<summary date="\d{4}-\d{2}-\d{2}T\d{2}:\d{2}[+-]\d{2}:\d{2}">',
          ),
        ),
      );
      for (final word in ['older', 'hidden', 'self']) {
        expect(preview, isNot(contains(word)));
      }
      expect(
        (await chatRepository.getConversation(current.id))!.extras,
        isNot(contains(RecentChatSummaries.key)),
      );
      expect(await read(), preview);
      final saved = (await chatRepository.getConversation(current.id))!.extras;
      expect(saved['unrelated'], 1);
      expect(saved, contains(RecentChatSummaries.key));
      final initial = chatService.getConversation(source.id)!.copyWith();
      await chatService.saveSummarySettings(
        initial,
        summary: 'manual',
        excluded: true,
        cursor: 2,
      );
      expect(await read(), isEmpty);
      final hidden = (await chatRepository.getConversation(source.id))!;
      expect(hidden.summaryExcluded, isTrue);
      expect(hidden.summary, 'manual');
      await expectLater(
        chatService.saveSummarySettings(
          initial,
          summary: 'stale',
          excluded: false,
          cursor: 2,
        ),
        throwsStateError,
      );
      await chatService.clearConversationSummary(current.id);
      final fresh = await chatService.createConversation(assistantId: 'a1');
      final next = await RecentChatSummaries.resolve(
        chatService,
        fresh,
        who,
        legacy: false,
        persist: false,
        chinese: true,
      );
      expect(next, contains('older'));
      expect(next, isNot(contains('manual')));
      await chatService.saveSummarySettings(
        hidden,
        summary: 'manual',
        excluded: false,
        cursor: 2,
      );
      expect(await read(), preview);
      expect(
        await RecentChatSummaries.resolve(
          chatService,
          fresh,
          who,
          legacy: false,
          persist: false,
          chinese: true,
        ),
        contains('manual'),
      );
      await chatService.updateConversationSummary(source.id, 'replacement', 4);
      expect(await read(), preview);
      expect(
        await read(override: who.copyWith(recentSummaryLimit: 0)),
        isEmpty,
      );
      expect(
        await read(override: who.copyWith(allowPastConversationRecall: false)),
        isEmpty,
      );
      await chatService.clearConversationSummary(source.id);
      expect(await read(), isEmpty);
    },
  );

  test(
    'both opening sections freeze together; completed chats never backfill',
    () async {
      await seedAssistant('a1');
      final who = assistant().copyWith(
        allowPastConversationRecall: true,
        generateConversationSummary: true,
        recentSummaryLimit: 1,
      );
      final source = await chatService.createConversation(assistantId: 'a1');
      await chatService.updateConversationSummary(source.id, 'old short', 2);
      final local = DigestSynthesis.local(chatService, who, source)!;
      await local.editNote(0, 'old long');
      Future<Conversation> seed({bool streaming = false}) async {
        final chat = await chatService.createConversation(assistantId: 'a1');
        await chatService.addMessage(
          conversationId: chat.id,
          role: 'user',
          content: 'hello',
        );
        await chatService.addMessage(
          conversationId: chat.id,
          role: 'assistant',
          content: streaming ? '' : 'done',
          isStreaming: streaming,
        );
        return chat;
      }

      Future<String> read(Conversation c, {bool persist = true}) =>
          RecentChatSummaries.resolve(
            chatService,
            c,
            who,
            legacy: false,
            persist: persist,
            chinese: true,
          );
      final older = await seed();
      expect(await read(older), isEmpty);
      await chatService.addMessage(
        conversationId: older.id,
        role: 'user',
        content: 'next',
      );
      expect(await read(older), isEmpty);
      final active = await seed(streaming: true);
      final first = await read(active);
      expect(first, contains('old short'));
      expect(first, contains('old long'));
      await chatService.updateConversationSummary(source.id, 'new short', 4);
      await local.editNote(1, 'new long');
      expect(await read(active, persist: false), first);
      expect(await read(active), first);
      final next = await read(await seed(streaming: true));
      expect(next, contains('new short'));
      expect(next, contains('new long'));
    },
  );

  test(
    'opening refresh waits for idle expiry, skips previews and keeps unchanged snapshots',
    () async {
      await seedAssistant('a1');
      final who = assistant().copyWith(
        allowPastConversationRecall: true,
        generateConversationSummary: true,
        recentSummaryLimit: 1,
      );
      final source = await chatService.createConversation(assistantId: 'a1');
      final target = await chatService.createConversation(assistantId: 'a1');
      final local = DigestSynthesis.local(chatService, who, source)!;
      Future<String> read({
        String? run,
        bool persist = true,
        int minutes = 5,
      }) => RecentChatSummaries.resolve(
        chatService,
        target,
        who,
        legacy: false,
        persist: persist,
        chinese: true,
        refreshRunId: run,
        cacheLifetime: Duration(minutes: minutes),
      );
      expect(await read(), isEmpty);
      await chatService.updateConversationSummary(source.id, 'first short', 2);
      await local.editNote(0, 'first long');
      var at = DateTime.utc(2026, 1, 1);
      Future<void> turn(String id, int gap) async {
        at = at.add(Duration(minutes: gap));
        final msg = await chatService.addMessage(
          conversationId: target.id,
          role: 'assistant',
          content: id,
        );
        final run = await chatRepository.createGenerationRun(
          id: id,
          conversationId: target.id,
          targetRevisionId: msg.id,
          createdAt: at,
        );
        at = at.add(const Duration(minutes: 3));
        await chatRepository.transitionGenerationRun(
          id: id,
          expectedState: run.state,
          expectedStateRevision: 0,
          nextState: GenerationRunState.interrupted,
          updatedAt: at,
        );
      }

      await turn('first', 0);
      expect(await read(run: 'first'), isEmpty);
      await turn('warm', 4);
      expect(await read(run: 'warm'), isEmpty);
      await turn('cold', 5);
      expect(await read(run: 'cold', persist: false), isEmpty);
      expect(await read(), isEmpty);
      final updated = await read(run: 'cold');
      expect(updated, contains('first short'));
      expect(updated, contains('first long'));
      await turn('unchanged', 10);
      final rev = chatService.contextRevision(target.id);
      expect(await read(run: 'unchanged'), updated);
      expect(chatService.contextRevision(target.id), rev);
      await local.editNote(1, 'second long');
      await chatService.updateConversationSummary(source.id, 'second short', 4);
      await turn('near', 59);
      expect(await read(run: 'near', minutes: 60), updated);
      await turn('expired', 60);
      final fresh = await read(run: 'expired', minutes: 60);
      expect(fresh, contains('second long'));
      expect(fresh, contains('second short'));
      expect(fresh, isNot(contains('first')));
      expect(await read(), fresh);
      expect('<recent_chats>'.allMatches(fresh), hasLength(1));
      expect('<continuity_summary>'.allMatches(fresh), hasLength(1));
    },
  );

  test('only enabled Claude cache control provides an idle window', () {
    final config = ProviderConfig(
      id: 'local',
      name: 'local',
      baseUrl: 'https://example.test',
      apiKey: 'test',
      models: const ['opaque'],
      enabled: true,
      providerType: ProviderKind.claude,
    );
    Duration? ttl(ProviderConfig c) =>
        MessageGenerationService.openingCacheLifetime(c, 'opaque');
    expect(ttl(config), isNull);
    final enabled = config.copyWith(claudePromptCachingEnabled: true);
    expect(ttl(enabled), const Duration(minutes: 5));
    expect(
      ttl(enabled.copyWith(claudePromptCachingTtl: '1h')),
      const Duration(hours: 1),
    );
    expect(ttl(enabled.copyWith(providerType: ProviderKind.google)), isNull);
    expect(ttl(enabled.copyWith(providerType: ProviderKind.openai)), isNull);
  });

  test('an empty opening is not backfilled in later rounds', () async {
    await seedAssistant('a1');
    final current = await chatService.createConversation(assistantId: 'a1');
    final who = assistant().copyWith(
      allowPastConversationRecall: true,
      generateConversationSummary: true,
    );
    Future<String> read() => RecentChatSummaries.resolve(
      chatService,
      current,
      who,
      legacy: false,
      persist: true,
      chinese: true,
    );
    expect(await read(), isEmpty);
    final later = await chatService.createConversation(assistantId: 'a1');
    await chatService.updateConversationSummary(later.id, 'later', 2);
    expect(await read(), isEmpty);
  });

  test('opening summaries share the profile slot exactly once per request', () {
    for (final separate in [true, false]) {
      final first = <String, dynamic>{
        'role': 'user',
        'content': 'original',
        multimodalInternalRevisionIdKey: 'u',
        imageContextOwnerKey: 'u',
        if (!separate) userMemoryTextKey: 'profile',
      };
      final messages = <Map<String, dynamic>>[
        {'role': 'system', 'content': 'rules'},
        if (separate)
          {
            'role': 'user',
            'content': 'profile',
            responsesMemoryItemKey: true,
            imageContextOwnerKey: 'u',
          },
        first,
        {'role': 'assistant', 'content': 'hi'},
        {
          'role': 'user',
          'content': 'later',
          multimodalInternalRevisionIdKey: 'v',
          imageContextOwnerKey: 'v',
        },
      ];
      final log = RecentChatSummaries.forLog(messages, 'opening');
      expect(log.length, messages.length + 1);
      RecentChatSummaries.attach(
        messages,
        'opening',
        separateMessage: separate,
        contentBlock: !separate,
      );
      expect(first['content'], 'original');
      expect(messages.last['content'], 'later');
      expect('opening'.allMatches(jsonEncode(messages)), hasLength(1));
      expect(
        separate ? messages[1]['content'] : first[userMemoryTextKey],
        contains('profile\nopening'),
      );
    }
  });

  group('§12.10 conversation summary double gate', () {
    test('requires both switches', () {
      expect(
        MemoryPipelineService.shouldGenerateConversationSummary(
          allowPastConversationRecall: true,
          generateConversationSummary: true,
        ),
        isTrue,
      );
      expect(
        MemoryPipelineService.shouldGenerateConversationSummary(
          allowPastConversationRecall: true,
          generateConversationSummary: false,
        ),
        isFalse,
      );
      expect(
        MemoryPipelineService.shouldGenerateConversationSummary(
          allowPastConversationRecall: false,
          generateConversationSummary: true,
        ),
        isFalse,
      );
    });
  });

  group('buildConversationText', () {
    test('retains the same suffix after applying both text limits', () {
      final messages = List.generate(
        30,
        (i) => ChatMessage(
          role: 'user',
          conversationId: 'c',
          content: '$i-${'x' * 2100}',
        ),
      );
      final full = messages
          .map((m) => 'User: ${m.content.substring(0, 999)}…${'x' * 1000}')
          .join('\n\n');
      expect(
        MemoryPipelineService.buildConversationText(
          messages,
          MemoryPromptLang.en,
        ),
        '…${full.substring(full.length - 12000)}',
      );
    });
    test('uses zh/en prefixes and TextPart text only', () {
      final msgs = [
        ChatMessage(
          role: 'user',
          conversationId: 'c',
          parts: const [
            TextPart('hello  world'),
            ImagePart(uri: '/tmp/a.png'),
          ],
        ),
        ChatMessage(role: 'assistant', content: 'hi', conversationId: 'c'),
        ChatMessage(role: 'tool', content: 'ignored', conversationId: 'c'),
      ];
      final zh = MemoryPipelineService.buildConversationText(
        msgs,
        MemoryPromptLang.zh,
      );
      expect(zh, contains('用户：'));
      expect(zh, contains('助手：'));
      expect(zh, contains('hello  world'));
      expect(zh, isNot(contains('/tmp/a.png')));
      expect(zh, isNot(contains('[image:')));
      expect(zh, isNot(contains('ignored')));

      final en = MemoryPipelineService.buildConversationText(
        msgs,
        MemoryPromptLang.en,
      );
      expect(en, contains('User: '));
      expect(en, contains('Assistant: '));
    });
  });

  group('memory organize window', () {
    test(
      'worker bounds trimmed text and keeps Unicode intact at the prompt limit',
      () async {
        final convo = await chatService.createConversation(title: 'long text');
        final prefix = 'a' * 1999;
        final message = await chatService.addMessage(
          conversationId: convo.id,
          role: 'user',
          parts: [
            TextPart('\u2003$prefix'),
            const ReasoningPart('private'),
            TextPart('😀 \u0000${'b' * 100000}  '),
          ],
        );
        final rows = await chatRepository.getMessageTexts([
          message.id,
        ], trimmedPrefixLength: 2000);
        expect(rows.single.text, '$prefix😀');
        final prompt = MemoryPipelineService.buildConversationText([
          message,
        ], MemoryPromptLang.en);
        expect(prompt, 'User: ${'a' * 999}…${'b' * 1000}');
        final parts = <String>[];
        await chatRepository.readMemoryOrganizeWindow(
          convo.id,
          watermark: -1,
          minAssistantTurns: 0,
          firstWindowLimit: 20,
          textPreviewLength: 2000,
          addText: (_, text) {
            parts.add(text);
            return true;
          },
        );
        expect('User: ${parts.single}', prompt);
        expect(
          await chatService.generateSummarySource(convo.id, start: 0, end: 1),
          allOf(
            startsWith('user: "aaa'),
            endsWith('bbb"'),
            isNot(contains('private')),
            isNot(contains('�')),
          ),
        );
      },
    );

    test(
      'manual organize advances the saved watermark and excludes prior text on the next run',
      () async {
        final id = await assistants.addAssistant(name: 'Memory');
        await assistants.updateAssistant(
          assistants.getById(id)!.copyWith(enableMemory: true),
        );
        final convo = await chatService.createConversation(
          title: 'manual',
          assistantId: id,
        );
        await chatService.addMessage(
          conversationId: convo.id,
          role: 'user',
          content: 'first question',
        );
        await chatService.addMessage(
          conversationId: convo.id,
          role: 'assistant',
          parts: const [
            ReasoningPart('hidden payload'),
            TextPart('first answer'),
          ],
        );
        final first = await pipeline.runNow(
          conversationId: convo.id,
          assistantId: id,
        );
        expect(first.advanced, isTrue);
        expect(first.windowSize, 2);
        expect(
          (await chatRepository.getConversation(
            convo.id,
          ))!.lastMemoryExtractedOrder,
          1,
        );
        expect(
          modelPrompts.single,
          contains('用户：first question\n\n助手：first answer'),
        );
        expect(modelPrompts.single, isNot(contains('hidden payload')));
        await chatService.addMessage(
          conversationId: convo.id,
          role: 'user',
          content: 'new question',
        );
        final next = await pipeline.runNow(
          conversationId: convo.id,
          assistantId: id,
        );
        expect(next.windowSize, 1);
        expect(
          (await chatRepository.getConversation(
            convo.id,
          ))!.lastMemoryExtractedOrder,
          2,
        );
        expect(modelPrompts.last, contains('用户：new question'));
        expect(modelPrompts.last, isNot(contains('first question')));
      },
    );

    test(
      '8,000 revisions read only eligible text and keep full window bounds',
      () async {
        final convo = await chatService.createConversation(
          title: 'long history',
        );
        await database.customStatement(
          '''
WITH RECURSIVE history(n) AS (
 SELECT 0 UNION ALL SELECT n + 1 FROM history WHERE n < 7999
)
INSERT INTO message_rows (id, conversation_id, role, timestamp, message_order)
SELECT 'm' || n, ?, CASE n % 2 WHEN 0 THEN 'user' ELSE 'assistant' END, n, n FROM history
''',
          [convo.id],
        );
        await database.customStatement(
          '''
INSERT INTO message_part_rows (conversation_id, revision_id, ordinal, kind, payload, created_at, updated_at)
SELECT conversation_id, id, 0, 'text', id, 0, 0 FROM message_rows WHERE conversation_id = ?
''',
          [convo.id],
        );
        final reader = _CountingTextRepository(database);
        final visited = <String>[];
        Future<({int startOrder, int endOrder, int length})?> read(
          int watermark,
          int turns, {
          int limit = 20,
        }) {
          visited.clear();
          return reader.readMemoryOrganizeWindow(
            convo.id,
            watermark: watermark,
            minAssistantTurns: turns,
            firstWindowLimit: 20,
            textPreviewLength: 2000,
            addText: (role, text) {
              visited.add(text);
              return visited.length < limit;
            },
          );
        }

        expect((await read(7998, 2))!.length, 0);
        expect(visited, isEmpty);
        expect(reader.textReads, isEmpty);
        expect(await read(7998, 1), (
          startOrder: 7999,
          endOrder: 7999,
          length: 1,
        ));
        expect(visited, ['m7999']);
        expect(reader.textReads, [1]);
        expect(await read(-1, 20), (
          startOrder: 7980,
          endOrder: 7999,
          length: 20,
        ));
        expect(visited, List.generate(20, (i) => 'm${7999 - i}'));
        expect(await read(9, 20, limit: 3), (
          startOrder: 10,
          endOrder: 7999,
          length: 7990,
        ));
        expect(visited, ['m7999', 'm7998', 'm7997']);
        expect(reader.textReads, [1, 20, 20]);
      },
    );

    test(
      'uses raw positions across gaps and only counts the selected revisions',
      () async {
        final convo = await chatService.createConversation(title: 'versions');
        Future<void> put(
          String id,
          String role,
          int order, {
          String? group,
          int version = 0,
          bool live = false,
          List<MessagePart>? parts,
        }) => chatRepository.putMessage(
          ChatMessage(
            id: id,
            conversationId: convo.id,
            role: role,
            content: id,
            parts: parts,
            groupId: group,
            version: version,
            isStreaming: live,
          ),
          messageOrder: order,
        );
        Future<List<String>?> window(
          int watermark,
          int minTurns, {
          int cap = 20,
        }) async {
          final contents = <String>[];
          final bounds = await chatRepository.readMemoryOrganizeWindow(
            convo.id,
            watermark: watermark,
            minAssistantTurns: minTurns,
            firstWindowLimit: cap,
            textPreviewLength: 2000,
            addText: (role, text) {
              contents.add(text);
              return true;
            },
          );
          return bounds == null ? null : contents.reversed.toList();
        }

        await put('u', 'user', 10);
        await put('a', 'assistant', 20);
        await put('b', 'assistant', 35);
        await put(
          'a1',
          'assistant',
          90,
          group: 'a',
          version: 1,
          parts: const [
            TextPart('a'),
            ReasoningPart('private reasoning'),
            ImagePart(uri: 'photo.png'),
            TextPart('1'),
          ],
        );
        await put('u2', 'user', 100);
        expect(await window(-1, 3), isEmpty);
        expect(await window(-1, 2, cap: 1), ['u2']);
        expect(await window(2, 1), ['a1', 'u2']);
        Future<String> source(int end) =>
            chatService.generateSummarySource(convo.id, start: 0, end: end);
        expect(
          await source(5),
          'user: "u"\nassistant: "a1"\nassistant: "b"\nuser: "u2"',
        );
        await chatService.setSelectedVersion(convo.id, 'a', 0);
        expect(
          await source(5),
          'user: "u"\nassistant: "a"\nassistant: "b"\nuser: "u2"',
        );
        expect(await window(2, 1), isEmpty);
        expect(await window(0, 2), ['a', 'b', 'u2']);
        expect(await window(2, 0), ['u2']);
        await put('pending', 'assistant', 200, live: true);
        expect(await source(6), isEmpty);
        expect(await window(0, 0), isNull);
      },
    );
  });

  group('temporary conversations', () {
    test('are never organized into long-term memory', () async {
      // A temporary chat is discarded when the user leaves it, so distilling
      // it would outlive the conversation they asked to be throwaway.
      await seedAssistant('a1');
      final temp = await chatService.createDraftConversation(
        title: 'temp',
        assistantId: 'a1',
        temporary: true,
      );
      expect(chatService.isTemporaryConversation(temp.id), isTrue);

      final result = await pipeline.runNow(
        conversationId: temp.id,
        assistantId: 'a1',
      );
      expect(result.advanced, isFalse);
      expect(result.error, 'temporary_conversation');

      // The auto path must be just as silent.
      pipeline.scheduleIfNeeded(conversationId: temp.id, assistantId: 'a1');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        await chatRepository.queryVisibleMemories(assistantId: 'a1'),
        isEmpty,
      );
    });
  });

  group('background refresh does not narrow the UI', () {
    test('reloadCurrentScope keeps a global listing intact', () async {
      // The global memory page loads every assistant. A background run knows
      // only the assistant it ran for, and passing that id would drop every
      // other assistant's entries from the open list.
      final memoryV2 = MemoryProviderV2(
        repository: memoryRepository,
        chatRepository: chatRepository,
      );
      await memoryRepository.create(
        scope: MemoryScope.assistant,
        assistantId: 'a1',
        type: MemoryType.identity,
        content: 'Belongs to a1.',
        source: MemorySource.manual,
      );
      await memoryRepository.create(
        scope: MemoryScope.assistant,
        assistantId: 'a2',
        type: MemoryType.identity,
        content: 'Belongs to a2.',
        source: MemorySource.manual,
      );

      await memoryV2.refreshAll();
      expect(memoryV2.entries, hasLength(2));

      await memoryV2.reloadCurrentScope();
      expect(
        memoryV2.entries,
        hasLength(2),
        reason: 'a background reload must not change the visible scope',
      );

      // Same contract as ToolHandlerService.onMutated: a write for one
      // assistant must not collapse an open global listing.
      await memoryRepository.create(
        scope: MemoryScope.assistant,
        assistantId: 'a1',
        type: MemoryType.identity,
        content: 'Another a1 fact.',
        source: MemorySource.tool,
      );
      await memoryV2.reloadCurrentScope();
      expect(memoryV2.entries, hasLength(3));
      expect(
        memoryV2.entries.any((e) => e.assistantId == 'a2'),
        isTrue,
        reason: 'a1 tool writes must leave a2 entries visible',
      );
    });
  });

  group('processWindow watermark + short-circuit', () {
    test('Gatekeeper false advances watermark and skips Extract', () async {
      await seedAssistant('a1');
      final convo = await chatService.createConversation(
        title: 't',
        assistantId: 'a1',
      );
      expect(convo.lastMemoryExtractedOrder, -1);

      var calls = 0;
      final result = await pipeline.processWindow(
        conversationId: convo.id,
        assistant: assistant(),
        settings: settings,
        watermark: -1,
        window: sampleWindow(conversationId: convo.id, endOrder: 5),
        llmCall: (prompt) async {
          calls++;
          expect(prompt, contains('分析以下对话'));
          return '<gate><user_memory>false</user_memory></gate>';
        },
      );
      expect(result.advanced, isTrue);
      expect(result.gate, MemoryGateParseResult.skip);
      expect(calls, 1); // no Extract
      expect(convo.lastMemoryExtractedOrder, 5);
    });

    test('Gatekeeper malformed does not advance', () async {
      await seedAssistant('a1');
      final convo = await chatService.createConversation(
        title: 't',
        assistantId: 'a1',
      );
      final result = await pipeline.processWindow(
        conversationId: convo.id,
        assistant: assistant(),
        settings: settings,
        watermark: -1,
        window: sampleWindow(conversationId: convo.id, endOrder: 2),
        llmCall: (_) async => '???',
      );
      expect(result.advanced, isFalse);
      expect(result.gate, MemoryGateParseResult.malformed);
      expect(convo.lastMemoryExtractedOrder, -1);
    });

    test('Extract malformed does not advance', () async {
      await seedAssistant('a1');
      final convo = await chatService.createConversation(
        title: 't',
        assistantId: 'a1',
      );
      var step = 0;
      final result = await pipeline.processWindow(
        conversationId: convo.id,
        assistant: assistant(),
        settings: settings,
        watermark: -1,
        window: sampleWindow(conversationId: convo.id, endOrder: 4),
        llmCall: (_) async {
          step++;
          if (step == 1) {
            return '<gate><user_memory>true</user_memory></gate>';
          }
          return 'no extracted tag';
        },
      );
      expect(result.advanced, isFalse);
      expect(result.error, 'extract_parse_failed');
      expect(convo.lastMemoryExtractedOrder, -1);
    });

    test('successful extract + smart add advances watermark', () async {
      await seedAssistant('a1');
      final convo = await chatService.createConversation(
        title: 't',
        assistantId: 'a1',
      );
      var step = 0;
      final result = await pipeline.processWindow(
        conversationId: convo.id,
        assistant: assistant(mode: MemorySmartAddMode.perItem),
        settings: settings,
        watermark: -1,
        window: sampleWindow(conversationId: convo.id, endOrder: 7),
        llmCall: (prompt) async {
          step++;
          if (step == 1) {
            return '<gate><user_memory>true</user_memory></gate>';
          }
          if (step == 2) {
            return '''
<extracted>
<item type="identity">用户是大学生，学习软件工程。</item>
</extracted>
''';
          }
          // Smart Add per-item
          return jsonEncode({
            'action': 'NEW',
            'targetId': null,
            'mergedContent': null,
            'relatedIds': <String>[],
          });
        },
      );
      expect(result.advanced, isTrue);
      expect(result.extractedCount, 1);
      expect(convo.lastMemoryExtractedOrder, 7);
      final entries = await chatRepository.queryVisibleMemories(
        assistantId: 'a1',
        type: MemoryType.identity,
      );
      expect(entries, isNotEmpty);
      expect(entries.first.source, MemorySource.extracted);
      expect(entries.first.metadata.sourceConversationId, convo.id);
      expect(entries.first.metadata.sourceMessageId, isNull);
    });

    test('user prompt override is used for Gatekeeper', () async {
      await seedAssistant('a1');
      await settings.setMemoryGatePromptZh('OVERRIDE-GATE {{conversation}}');
      final convo = await chatService.createConversation(
        title: 't',
        assistantId: 'a1',
      );
      String? seen;
      await pipeline.processWindow(
        conversationId: convo.id,
        assistant: assistant(),
        settings: settings,
        watermark: -1,
        window: sampleWindow(conversationId: convo.id),
        llmCall: (prompt) async {
          seen = prompt;
          return '<gate><user_memory>false</user_memory></gate>';
        },
      );
      expect(seen, startsWith('OVERRIDE-GATE '));
      expect(seen, isNot(contains(MemoryPrompts.gateZh.substring(0, 8))));
    });
  });

  test(
    'auto extraction deduplicates before classification and retries a broken decision',
    () async {
      await seedAssistant('a1');
      final convo = await chatService.createConversation(
        title: 'retry',
        assistantId: 'a1',
      );
      var calls = 0;
      Future<MemoryOrganizeResult> run() => pipeline.processWindow(
        conversationId: convo.id,
        assistant: assistant(mode: MemorySmartAddMode.perItem),
        settings: settings,
        watermark: -1,
        window: sampleWindow(conversationId: convo.id, endOrder: 7),
        llmCall: (_) async => switch (++calls) {
          1 || 4 => '<gate><user_memory>true</user_memory></gate>',
          2 || 5 =>
            '<extracted><item type="voice">Use short answers</item><item type="voice">use  short answers</item></extracted>',
          6 => '{"action":"NEW"}',
          _ => 'bad json',
        },
      );
      expect((await run()).advanced, isFalse);
      expect(await memoryRepository.readAll(), isEmpty);
      expect(calls, 3);
      expect((await run()).advanced, isTrue);
      expect(calls, 6);
      expect(
        (await memoryRepository.readAll()).single.content,
        'Use short answers',
      );
    },
  );

  test(
    'global profile excludes assistant facts and protects concurrent edits',
    () async {
      await seedAssistant('a1');
      await memoryRepository.create(
        scope: MemoryScope.assistant,
        assistantId: 'a1',
        type: MemoryType.identity,
        content: 'private fact',
        source: MemorySource.extracted,
      );
      await memoryRepository.create(
        scope: MemoryScope.global,
        type: MemoryType.identity,
        content: 'shared fact',
        source: MemorySource.extracted,
      );
      await memoryRepository.putProfileField(
        'location',
        'manual',
        MemorySource.manual,
      );
      await memoryRepository.putProfileField(
        'occupation',
        'old',
        MemorySource.distilled,
      );
      await memoryRepository.putProfileField(
        'timezone',
        'old',
        MemorySource.distilled,
      );
      final ok = await pipeline.distiller.run(
        lang: MemoryPromptLang.en,
        llmCall: (prompt) async {
          expect(prompt, contains('shared fact'));
          expect(prompt, isNot(contains('private fact')));
          await memoryRepository.putProfileField(
            'preferred_name',
            'chosen',
            MemorySource.manual,
          );
          await memoryRepository.removeProfileField('timezone');
          return jsonEncode({
            'fields': [
              for (final key in [
                'location',
                'preferred_name',
                'timezone',
                'occupation',
                'pronouns',
              ])
                {'key': key, 'value': 'new'},
            ],
          });
        },
      );
      expect(ok, isTrue);
      expect(
        {
          for (final field in await chatRepository.readProfileFields())
            field.key: field.value,
        },
        {
          'location': 'manual',
          'preferred_name': 'chosen',
          'occupation': 'new',
          'pronouns': 'new',
        },
      );
    },
  );

  group('Distiller parse malformed fails cleanly', () {
    test('bad distiller JSON does not throw and still advances', () async {
      await seedAssistant('a1');
      final convo = await chatService.createConversation(
        title: 't',
        assistantId: 'a1',
      );
      var step = 0;
      final result = await pipeline.processWindow(
        conversationId: convo.id,
        assistant: assistant(mode: MemorySmartAddMode.perItem),
        settings: settings,
        watermark: -1,
        window: sampleWindow(conversationId: convo.id, endOrder: 9),
        llmCall: (_) async {
          step++;
          if (step == 1) {
            return '<gate><user_memory>true</user_memory></gate>';
          }
          if (step == 2) {
            return '<extracted><item type="identity">用户希望被称为小明。</item></extracted>';
          }
          if (step == 3) {
            return jsonEncode({'action': 'NEW', 'relatedIds': <String>[]});
          }
          // Distiller
          return 'not-json';
        },
      );
      expect(result.advanced, isTrue);
      expect(convo.lastMemoryExtractedOrder, 9);
    });
  });
}
