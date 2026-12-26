import 'dart:convert';
import 'package:Cuplivo/core/providers/settings_provider.dart';
import 'package:Cuplivo/core/utils/multimodal_input_utils.dart';

import 'package:Cuplivo/core/database/app_database.dart';
import 'package:Cuplivo/core/database/business_preferences.dart';
import 'package:Cuplivo/core/database/business_repository.dart';
import 'package:Cuplivo/core/database/chat_database_repository.dart';
import 'package:Cuplivo/core/models/assistant.dart';
import 'package:Cuplivo/core/services/api/request_history_context.dart';
import 'package:Cuplivo/core/services/api/request_image_context.dart';
import 'package:Cuplivo/features/home/services/chat_memory_recall.dart';
import 'package:Cuplivo/core/models/chat_message.dart';
import 'package:Cuplivo/core/models/conversation.dart';
import 'package:Cuplivo/core/models/memory_entry.dart';
import 'package:Cuplivo/core/services/api/embedding/embedding_api_service.dart';
import 'package:Cuplivo/core/services/memory/memory_repository.dart';
import 'package:Cuplivo/core/services/memory/memory_snapshot.dart';
import 'package:Cuplivo/core/services/memory/memory_context.dart';
import 'package:Cuplivo/core/services/logging/context_log_models.dart';
import 'package:Cuplivo/core/services/memory/memory_prompts.dart';
import 'package:Cuplivo/core/services/memory/memory_retriever.dart';
import 'package:Cuplivo/core/services/memory/memory_retriever_config.dart';
import 'package:Cuplivo/core/services/memory/memory_router.dart';
import 'package:Cuplivo/core/services/memory/memory_vector_index.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

const _targets = {MemoryRouteTarget.globalMemory};

MemoryRoute _route(String decision, List<String> queries) => MemoryRoute.parse(
  jsonEncode({
    'decision': decision,
    'confidence': 0.9,
    'intent': 'test recall',
    'targets': queries.isEmpty ? [] : ['global_memory'],
    'scope': queries.isEmpty ? 'none' : 'visible',
    'queries': queries,
    'reason': 'test route',
  }),
  _targets,
);

void main() {
  late AppDatabase db;
  late ChatDatabaseRepository chat;
  late MemoryRepository memories;
  late List<List<String>> documentCalls;
  late List<List<String>> queryCalls;
  var offline = false;
  var slowQuery = false;

  MemoryEmbeddingModel model([
    String version = '1',
    Map<String, Object?> requestIdentity = const {},
  ]) => MemoryEmbeddingModel(
    requestIdentity: requestIdentity,
    providerKey: 'fake',
    modelId: 'embed-test',
    version: version,
    dimensions: 2,
    documentText: (text) => 'document: $text',
    embed: (inputs, task, _) async {
      (task == EmbeddingTask.document ? documentCalls : queryCalls).add(inputs);
      if (offline) throw StateError('offline');
      if (slowQuery && task == EmbeddingTask.query) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      return [
        for (final text in inputs)
          text.contains('desert') ? [0.0, 1.0] : [1.0, 0.0],
      ];
    },
  );

  setUp(() async {
    db = AppDatabase(
      NativeDatabase.memory(setup: AppDatabase.installSearchFunctions),
    );
    chat = ChatDatabaseRepository(db);
    final preferences = BusinessPreferences(BusinessRepository(db));
    await preferences.load();
    memories = MemoryRepository(preferences);
    documentCalls = [];
    queryCalls = [];
    offline = false;
    slowQuery = false;
  });
  tearDown(() => db.close());

  Future<MemoryEntry> add(String text) => memories.create(
    scope: MemoryScope.global,
    type: MemoryType.workflow,
    content: text,
    source: MemorySource.manual,
  );

  test(
    'slow query falls back once and late results cannot change selection',
    () async {
      final item = await add('Flutter settings');
      await add('unrelated');
      final index = MemoryVectorIndex(db, model());
      await index.refresh();
      addTearDown(index.dispose);
      slowQuery = true;
      final result =
          await MemoryRetriever(
            chat,
            vectorIndex: index,
            config: const MemoryRetrieverConfig(
              fastTimeout: Duration(milliseconds: 50),
            ),
          ).retrieve(
            MemoryRoute.quick('Flutter', chinese: false),
            allowedTargets: _targets,
            allowPastConversationRecall: false,
          );
      expect(result.embeddingFailed, isTrue);
      expect(result.memories.single.id, item.id);
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(
        result.memories.single.channels,
        contains(MemorySearchChannel.keyword),
      );
      expect(queryCalls, hasLength(1));
    },
  );

  test(
    'quick recall bypasses Router, queries once and fails over only on error',
    () async {
      await add('Flutter build preference');
      await add('desert unrelated');
      final index = MemoryVectorIndex(db, model());
      await index.refresh();
      addTearDown(index.dispose);
      final user = ChatMessage(
        id: 'u',
        conversationId: 'chat',
        role: 'user',
        content: 'Flutter?',
      );
      final earlier = ChatMessage(
        id: 'old',
        conversationId: 'chat',
        role: 'user',
        content: 'build settings',
      );
      final who = Assistant(
        id: 'a1',
        name: 'Quick',
        enableMemory: true,
        allowPastConversationRecall: true,
      );
      ChatRecallDetails? details;
      Future<String> run({bool indexed = true, bool enabled = true}) =>
          recallChatMemory(
            fast: true,
            router: MemoryRouter(
              model: (_, _, _) async => fail('unexpected Router call'),
            ),
            retriever: () =>
                MemoryRetriever(chat, vectorIndex: indexed ? index : null),
            assistant: who.copyWith(autoRecallLongTermMemory: enabled),
            conversationId: 'chat',
            messages: [earlier, user],
            apiMessages: [
              {
                'role': 'user',
                imageContextOwnerKey: user.id,
                'content': user.content,
              },
            ],
            userId: user.id,
            chinese: false,
            onDetails: (d) => details = d,
          );
      expect(await run(enabled: false), isEmpty);
      expect(queryCalls, isEmpty);
      expect(await run(), contains('Flutter build preference'));
      expect(queryCalls.single.single, contains('build settings'));
      expect(
        details!.retrieval!.lookups.single.channel,
        MemoryLookupChannel.embedding,
      );
      expect(details!.route.fast, isTrue);
      offline = true;
      expect(await run(), contains('Flutter'));
      expect(details!.result!.embeddingFailed, isTrue);
      expect(
        details!.retrieval!.lookups.last.channel,
        MemoryLookupChannel.memoryKeyword,
      );
      expect(await run(indexed: false), contains('Flutter'));
      expect(queryCalls, hasLength(2));
      expect(
        details!.retrieval!.lookups.single.channel,
        MemoryLookupChannel.memoryKeyword,
      );
    },
  );

  test(
    'subthreshold vector success returns nothing even for an exact keyword',
    () async {
      await add('orchid');
      final controlled = MemoryEmbeddingModel(
        providerKey: 'fake',
        modelId: 'cosine',
        version: '1',
        dimensions: 2,
        requestIdentity: const {},
        documentText: (s) => s,
        embed: (inputs, task, _) async => [
          for (final _ in inputs)
            task == EmbeddingTask.query ? [1.0, 0.0] : [0.6, 0.8],
        ],
      );
      for (final threshold in [.8, .65, .6]) {
        final config = MemoryRetrieverConfig(quickThreshold: threshold);
        final index = MemoryVectorIndex(db, controlled, config: config);
        addTearDown(index.dispose);
        await index.refresh();
        MemoryRetrievalDetails? details;
        final result =
            await MemoryRetriever(
              chat,
              vectorIndex: index,
              config: config,
            ).retrieve(
              MemoryRoute.quick('orchid', chinese: false),
              allowedTargets: _targets,
              allowPastConversationRecall: false,
              onDetails: (d) => details = d,
            );
        expect(details!.lookups.single.channel, MemoryLookupChannel.embedding);
        expect(result.embeddingFailed, isFalse);
        expect(result.scans.single.threshold, threshold);
        expect(result.scans.single.scores.single.score, closeTo(.6, 1e-8));
        expect(result.memories.length, threshold <= .6 ? 1 : 0);
      }
    },
  );
  test(
    'quick recall does not bypass similarity threshold or include snapshot IDs',
    () async {
      final known = await add('Flutter build');
      final index = MemoryVectorIndex(db, model());
      await index.refresh();
      addTearDown(index.dispose);
      for (final query in ['desert Flutter', 'Flutter']) {
        final result = await MemoryRetriever(chat, vectorIndex: index).retrieve(
          MemoryRoute.quick(query, chinese: false),
          allowedTargets: _targets,
          excludedMemoryIds: query == 'Flutter' ? {known.id} : {},
          allowPastConversationRecall: true,
        );
        expect(result.memories, isEmpty);
        expect(result.historySnippets, isEmpty);
      }
      expect(queryCalls, hasLength(2));
    },
  );

  test(
    'core snapshot reaches Router intact and recall fills other slots',
    () async {
      final core = await add('Compiler fixed context');
      final scoped = await memories.create(
        scope: MemoryScope.assistant,
        assistantId: 'a1',
        type: MemoryType.workflow,
        content: 'Compiler private preference',
        source: MemorySource.manual,
      );
      final current = ChatMessage(
        id: 'user-id',
        conversationId: 'chat',
        role: 'user',
        content: 'Compiler?',
      );
      const profile = '<user_profile>Profile</user_profile>';
      final prefix = '$profile${' background' * 400}';
      final api = <String, dynamic>{
        'role': 'user',
        'content': '$prefix\n${current.content}',
        imageContextOwnerKey: current.id,
        memorySnapshotIdsKey: {core.id},
      };
      ContextSegmentTags.replaceWithSingle(
        api,
        source: ContextSource.memorySnapshot,
        length: prefix.length,
      );
      final assistant = Assistant(
        id: 'a1',
        name: 'Recall',
        enableMemory: true,
        injectCoreMemory: true,
      );
      var routerCalls = 0;
      final router = MemoryRouter(
        model: (_, input, _) async {
          routerCalls++;
          expect(jsonDecode(input)['injectedMemorySummary'], '$prefix\n');
          return jsonEncode({
            'decision': 'SEARCH',
            'confidence': 1,
            'intent': 'compiler',
            'targets': ['global_memory'],
            'scope': 'visible',
            'queries': ['compiler'],
            'reason': 'inspect memory',
          });
        },
      );
      Future<String> run(
        Assistant config, {
        List<Map<String, dynamic>>? request,
      }) => recallChatMemory(
        router: router,
        retriever: () => MemoryRetriever(chat),
        assistant: config,
        conversationId: 'chat',
        messages: [current],
        apiMessages: request ?? [api],
        userId: current.id,
        chinese: false,
      );
      final text = await run(assistant);
      expect(text, contains(scoped.content));
      expect(text, isNot(contains(core.content)));
      expect(
        await run(assistant.copyWith(autoRecallLongTermMemory: false)),
        isEmpty,
      );
      expect(routerCalls, 1);
      final pure = await recallChatMemory(
        router: MemoryRouter(
          model: (_, input, _) async {
            expect(jsonDecode(input)['injectedMemorySummary'], isNull);
            return jsonEncode({
              'decision': 'LIGHT',
              'confidence': 1,
              'intent': 'compiler',
              'targets': ['global_memory'],
              'scope': 'visible',
              'queries': ['compiler'],
              'reason': 'inspect memory',
            });
          },
        ),
        retriever: () => MemoryRetriever(chat),
        assistant: assistant.copyWith(
          injectCoreMemory: false,
          injectMemoryProfile: false,
        ),
        conversationId: 'chat',
        messages: [current],
        apiMessages: [
          {
            'role': 'user',
            'content': current.content,
            imageContextOwnerKey: current.id,
          },
        ],
        userId: current.id,
        chinese: false,
      );
      expect(pure, contains(scoped.content));
      expect(pure, contains(core.content));
    },
  );

  test('core settings round-trip without overwriting legacy settings', () {
    final old = Assistant.fromJson({'id': 'a1', 'name': 'Recall'});
    expect(old.coreMemoryLimit, isNull);
    final updated = old.copyWith(
      injectMemoryProfile: false,
      injectCoreMemory: true,
      autoRecallLongTermMemory: false,
      coreMemoryMaxItems: 0,
      coreMemoryTokenBudget: 430,
    );
    final loaded = Assistant.fromJson(updated.toJson());
    expect(loaded.injectMemoryProfile, isFalse);
    expect(loaded.injectCoreMemory, isTrue);
    expect(loaded.autoRecallLongTermMemory, isFalse);
    expect(loaded.coreMemoryLimit, 0);
    expect(loaded.coreMemoryTokenBudget, 430);
    expect(
      loaded.copyWith(useLegacyMemorySelection: true).coreMemoryLimit,
      isNull,
    );
  });

  test(
    'pins persist without changing fact date, bypass auto limits and respect scope',
    () async {
      final first = await add('Always include this');
      await add('More recent');
      final other = await memories.create(
        scope: MemoryScope.assistant,
        assistantId: 'a2',
        type: MemoryType.workflow,
        content: 'Private pin',
        source: MemorySource.manual,
      );
      expect(MemoryEntry.fromPayload(first.toPayload()).pinned, isFalse);
      for (final id in [first.id, other.id]) {
        expect(await memories.setPinned(id, true), isTrue);
      }
      final stored = (await chat.queryVisibleMemories(
        assistantId: 'a1',
      )).firstWhere((e) => e.id == first.id);
      expect(stored.pinned, isTrue);
      expect(stored.updatedAt.isAtSameMomentAs(first.updatedAt), isTrue);
      Future<MemorySnapshotState> read(int? limit) => readMemorySnapshot(
        repository: chat,
        assistantId: 'a1',
        lang: MemoryPromptLang.en,
        maxItems: 1,
        fullInjectionTypes: const {},
        includeProfile: false,
        coreLimit: limit,
        coreTokenBudget: 1,
      );
      for (final limit in [0, 1, null]) {
        final snap = await read(limit);
        expect(first.content.allMatches(snap.prefix), hasLength(1));
        expect(snap.prefix, isNot(contains(other.content)));
        expect(
          snap.context.blocks.where((b) => b.recordId == first.id),
          hasLength(1),
        );
      }
      await memories.archive(first.id);
      expect((await read(0)).isEmpty, isTrue);
      await memories.restore(first.id);
      expect((await read(0)).prefix, contains(first.content));
      await memories.setPinned(first.id, false);
      expect((await read(0)).isEmpty, isTrue);
    },
  );

  test(
    'core snapshot uses manual priority, visible scope and both budgets',
    () async {
      final global = await add('Important compiler workflow');
      final ordinary = await add('Recent picnic');
      final assistant = await memories.create(
        scope: MemoryScope.assistant,
        assistantId: 'a1',
        type: MemoryType.workflow,
        content: 'Current compiler project',
        source: MemorySource.manual,
        metadata: const MemoryMetadata(importance: MemoryImportance.high),
      );
      await memories.create(
        scope: MemoryScope.assistant,
        assistantId: 'a2',
        type: MemoryType.workflow,
        content: 'Private elsewhere',
        source: MemorySource.manual,
        metadata: const MemoryMetadata(importance: MemoryImportance.high),
      );
      await memories.updateManualImportance(global.id, MemoryImportance.high);
      await memories.applyClassifiedContent(
        global.id,
        global.content,
        classification: const MemoryMetadata(importance: MemoryImportance.low),
      );
      await memories.putProfileField(
        'preferred_name',
        'Taylor',
        MemorySource.manual,
      );

      Future<MemorySnapshotState> snapshot(
        int count,
        int tokens, {
        bool profile = true,
      }) => readMemorySnapshot(
        repository: chat,
        assistantId: 'a1',
        lang: MemoryPromptLang.en,
        maxItems: 10,
        fullInjectionTypes: const {MemoryType.workflow},
        includeProfile: profile,
        coreLimit: count,
        coreTokenBudget: tokens,
      );
      final core = await snapshot(6, 240);
      expect(core.prefix, contains('Taylor'));
      expect(
        core.context.blocks.map((block) => block.recordId),
        unorderedEquals(['preferred_name', global.id, assistant.id]),
      );
      expect(core.prefix, isNot(contains(ordinary.content)));
      expect(
        (await snapshot(1, 240, profile: false)).context.blocks,
        hasLength(1),
      );
      expect((await snapshot(6, 1, profile: false)).isEmpty, isTrue);
      expect(
        (await snapshot(0, 240)).context.blocks.single.recordId,
        'preferred_name',
      );
      await memories.updateManualImportance(global.id, null);
      expect((await snapshot(6, 240)).prefix, isNot(contains(global.content)));
    },
  );

  test(
    'history uses original selected messages and enforces assistant scope',
    () async {
      final now = DateTime.utc(2026);
      final conversations = [
        for (final (id, assistant) in [
          ('current', 'a1'),
          ('earlier', 'a1'),
          ('other', 'a2'),
          ('unassigned', null),
        ])
          Conversation(
            id: id,
            title: 'Earlier notes',
            createdAt: now,
            updatedAt: now,
            assistantId: assistant,
          ),
      ];
      await chat.putMigrationBatch(
        conversations: conversations,
        messages: [
          for (final conversation in conversations)
            (
              message: ChatMessage(
                id: 'message-${conversation.id}',
                role: 'user',
                content: 'Flutter compiler notes',
                timestamp: now,
                conversationId: conversation.id,
              ),
              messageOrder: 0,
            ),
        ],
        toolEventsByMessageId: const {},
        geminiSignaturesByMessageId: const {},
      );
      final matches = await chat.searchConversationMatches(
        tokens: const ['flutter'],
        assistantId: 'a1',
        excludeConversationId: 'current',
        includeUnassignedAssistant: false,
        limit: 10,
      );
      expect(matches.map((match) => match.conversationId), ['earlier']);
      const targets = {MemoryRouteTarget.conversationHistory};
      final route = MemoryRoute.parse(
        jsonEncode({
          'decision': 'SEARCH',
          'confidence': 0.9,
          'intent': 'Find compiler notes',
          'targets': ['conversation_history'],
          'scope': 'visible',
          'queries': ['Flutter', 'compiler'],
          'reason': 'Earlier conversation',
        }),
        targets,
      );
      final retriever = MemoryRetriever(chat);
      final result = await retriever.retrieve(
        route,
        allowedTargets: targets,
        allowPastConversationRecall: true,
        assistantId: 'a1',
        conversationId: 'current',
      );
      expect(result.memories, isEmpty);
      expect(result.historySnippets.single.source.conversationId, 'earlier');
      expect(result.historySnippets.single.id, 'message-earlier');
      expect(result.historySnippets.single.queries, ['Flutter', 'compiler']);
      final assistant = Assistant(
        id: 'a1',
        name: 'Recall',
        allowPastConversationRecall: true,
      );
      final current = ChatMessage(
        id: 'new-user',
        conversationId: 'current',
        role: 'user',
        content: 'Find my earlier compiler notes',
      );
      final apiMessages = <Map<String, dynamic>>[
        {
          'role': 'user',
          'content': current.content,
          imageContextOwnerKey: current.id,
        },
      ];
      var routeCalls = 0;
      ChatRecallDetails? diagnostics;
      final replay = RecallReplay();
      final text = await recallChatMemory(
        replay: replay,
        router: MemoryRouter(
          model: (_, input, _) async {
            routeCalls++;
            expect(jsonDecode(input)['currentMessage'], current.content);
            return jsonEncode({
              'decision': 'SEARCH',
              'confidence': 0.9,
              'intent': 'Find notes',
              'targets': ['conversation_history'],
              'scope': 'visible',
              'queries': ['Flutter compiler'],
              'reason': 'Asked for earlier notes',
            });
          },
        ),
        retriever: () => retriever,
        assistant: assistant,
        conversationId: 'current',
        messages: [current],
        apiMessages: apiMessages,
        userId: current.id,
        chinese: false,
        onDetails: (details) => diagnostics = details,
      );
      expect(routeCalls, 1);
      expect(diagnostics!.retrieval!.tier, MemoryRouteDecision.search);
      expect(
        diagnostics!.retrieval!.lookups.single.channel,
        MemoryLookupChannel.historyFts,
      );
      expect(diagnostics!.retrieval!.history.single.id, 'message-earlier');
      expect(
        diagnostics!.dispositions[(
          MemoryRouteTarget.conversationHistory,
          'message-earlier',
        )],
        'assembled',
      );
      expect(text, contains('Flutter compiler notes'));
      expect(text, contains('<past_message'));
      await chat.putMessage(current);
      final parent = conversations.first;
      await replay.save(chat, parent, assistant, current, false);
      var mode = MemoryRecallMode.smart;
      apiMessages.single[multimodalInternalRevisionIdKey] = current.id;
      Future<RecallReplay> reload(Assistant a) => RecallReplay.load(
        db: chat,
        conversation: parent,
        assistant: a,
        mode: mode,
        messages: [current],
        api: apiMessages,
      );
      final restored = await reload(assistant);
      expect(restored.blocks[current.id], text);
      expect(restored.historyIds, {'message-earlier'});
      final repeats = await retriever.retrieve(
        route,
        allowedTargets: targets,
        allowPastConversationRecall: true,
        assistantId: 'a1',
        conversationId: 'current',
        excludedHistoryIds: restored.historyIds,
      );
      expect(repeats.historySnippets, isEmpty);
      expect(
        (await reload(
          assistant.copyWith(allowPastConversationRecall: false),
        )).blocks,
        isEmpty,
      );
      mode = MemoryRecallMode.fast;
      expect((await reload(assistant)).blocks, isEmpty);

      applyChatMemoryRecall(
        apiMessages,
        userId: current.id,
        text: text,
        separateMessage: true,
        contentBlock: false,
      );
      expect(apiMessages.first[responsesMemoryItemKey], isTrue);
      expect(apiMessages.first['content'], text);
      expect(apiMessages.last['content'], current.content);
      expect(queryCalls, isEmpty);
      final denied = await retriever.retrieve(
        route,
        allowedTargets: targets,
        allowPastConversationRecall: true,
        conversationId: 'current',
      );
      expect(denied.historySnippets, isEmpty);
      expect(denied.unavailableTargets, targets);
    },
  );

  test('tool budget does not change global scope or ranking', () async {
    await add('Compiler preferences for Dart');
    await add('Compiler preferences');
    await memories.create(
      scope: MemoryScope.assistant,
      assistantId: 'a1',
      type: MemoryType.workflow,
      content: 'Compiler preferences for Dart and Flutter',
      source: MemorySource.manual,
    );
    final retriever = MemoryRetriever(chat);
    final route = MemoryRoute.explicitSearch(
      'compiler Dart',
      MemoryRouteTarget.globalMemory,
    );
    final automatic = await retriever.retrieve(
      route,
      allowedTargets: _targets,
      allowPastConversationRecall: false,
      assistantId: 'a1',
    );
    final active = await retriever.retrieve(
      route,
      allowedTargets: _targets,
      allowPastConversationRecall: false,
      assistantId: 'a1',
      explicitLimits: retriever.config.search,
    );
    expect(automatic.memories, hasLength(2));
    expect(
      active.memories.map((hit) => hit.id),
      automatic.memories.map((hit) => hit.id),
    );
    expect(retriever.config.toolLimits(30).maxResults, 20);
    expect(retriever.config.toolLimits(3).maxResults, 3);
  });

  test('explicit semantic search respects assistant and type', () async {
    Future<MemoryEntry> scoped(String owner, MemoryType type) =>
        memories.create(
          scope: MemoryScope.assistant,
          assistantId: owner,
          type: type,
          content: 'Compiler preferences for $owner and ${type.name}',
          source: MemorySource.manual,
        );

    final visible = await scoped('a1', MemoryType.workflow);
    await scoped('a2', MemoryType.workflow);
    await scoped('a1', MemoryType.identity);
    final index = MemoryVectorIndex(db, model());
    await index.refresh();
    final result = await MemoryRetriever(chat, vectorIndex: index).retrieve(
      MemoryRoute.explicitSearch('toolchain', MemoryRouteTarget.globalMemory),
      allowedTargets: _targets,
      allowPastConversationRecall: false,
      assistantId: 'a1',
      memoryType: MemoryType.workflow,
      includeAssistantMemories: true,
      explicitLimits: const MemorySearchLimits(
        maxQueries: 1,
        memoryCandidates: 8,
        historyCandidates: 0,
        maxResults: 4,
        tokenBudget: 600,
      ),
    );
    expect(result.memories.single.id, visible.id);
    expect(result.memories.single.channels, {MemorySearchChannel.semantic});
    expect(result.historySnippets, isEmpty);
    expect(queryCalls, [
      ['toolchain'],
    ]);
    expect(documentCalls, hasLength(1));
  });

  test(
    'persistent vectors survive index recreation and only changed text is embedded',
    () async {
      final first = await add('Flutter build');
      final second = await add('desert weather');
      final index = MemoryVectorIndex(db, model());
      expect(await index.refresh(), 2);
      expect(
        documentCalls.single,
        unorderedEquals([first.content, second.content]),
      );
      final row = await db
          .customSelect(
            "SELECT * FROM memory_embedding_cache WHERE memory_id = '${first.id}'",
          )
          .getSingle();
      expect(
        row.read<String>('content_hash'),
        model().contentHash(first.content),
      );
      expect(row.read<String>('task_type'), 'document');
      await index.dispose();
      final replacement = MemoryVectorIndex(db, model());
      await memories.updateType(first.id, MemoryType.identity);
      expect(await replacement.refresh(), 0);
      expect(
        (await replacement.searchGlobal('compiler', limit: 4)).single.id,
        first.id,
      );
      expect(queryCalls, [
        ['compiler'],
      ]);
      expect(documentCalls, hasLength(1));

      await memories.updateContent(first.id, 'desert build');
      expect(await replacement.searchGlobal('compiler', limit: 4), isEmpty);
      expect(await replacement.refresh(), 1);
      expect(documentCalls.last, ['desert build']);
      await memories.hardDelete(second.id);
      expect(
        await db
            .customSelect('SELECT memory_id FROM memory_embedding_cache')
            .get()
            .then(
              (rows) =>
                  rows.map((row) => row.read<String>('memory_id')).toList(),
            ),
        [first.id],
      );
    },
  );

  test(
    'version mismatch and failed refresh never return old vectors',
    () async {
      final item = await add('Flutter build');
      await MemoryVectorIndex(db, model()).refresh();
      final index = MemoryVectorIndex(
        db,
        model('2'),
        config: const MemoryRetrieverConfig(
          indexInterval: Duration(milliseconds: 5),
        ),
      );
      expect(await index.searchGlobal('compiler', limit: 3), isEmpty);
      expect(queryCalls, isEmpty);
      offline = true;
      expect(await index.refresh(), 0);
      final pending = await db
          .customSelect('SELECT * FROM memory_embedding_cache')
          .getSingle();
      expect(pending.read<String>('model_version'), '2');
      expect(pending.data['embedding'], isNull);
      await memories.updateContent(item.id, 'Flutter tooling');
      offline = false;
      expect(await index.refresh(), 1);
      expect(documentCalls.last, ['Flutter tooling']);
    },
  );

  test('fingerprints ignore map ordering and include request settings', () {
    final first = model('1', {
      'protocol': 'google',
      'body': {'a': 1, 'b': 2},
    });
    final reordered = model('1', {
      'body': {'b': 2, 'a': 1},
      'protocol': 'google',
    });
    final otherProtocol = model('1', {
      'protocol': 'openai',
      'body': {'a': 1, 'b': 2},
    });
    expect(first.fingerprint, hasLength(64));
    expect(first.fingerprint, reordered.fingerprint);
    expect(first.fingerprint, isNot(otherProtocol.fingerprint));
    expect(
      first.fingerprint,
      isNot(
        model('2', {
          'protocol': 'google',
          'body': {'a': 1, 'b': 2},
        }).fingerprint,
      ),
    );
  });

  test(
    'legacy vectors become pending before the bounded rebuild batch',
    () async {
      await add('Flutter build');
      await add('Flutter tooling');
      final old = MemoryVectorIndex(db, model());
      expect(await old.refresh(), 2);
      await db.customStatement(
        'ALTER TABLE memory_embedding_cache DROP COLUMN model_fingerprint',
      );
      final next = MemoryVectorIndex(
        db,
        model('1', {'protocol': 'new'}),
        config: const MemoryRetrieverConfig(embeddingBatchSize: 1),
      );
      expect(await next.searchGlobal('compiler', limit: 2), isEmpty);
      expect(queryCalls, isEmpty);
      expect(await next.refresh(), 1);
      final pending = await db
          .customSelect(
            'SELECT embedding, retry_after FROM memory_embedding_cache '
            'WHERE model_fingerprint IS NULL',
          )
          .getSingle();
      expect(pending.data['embedding'], isNull);
      expect(pending.data['retry_after'], isNull);
      expect(await next.refresh(), 1);
      expect(await next.searchGlobal('compiler', limit: 2), hasLength(2));
    },
  );

  test('background refresh discovers new entries and retries failures', () async {
    final item = await add('Flutter build');
    final index = MemoryVectorIndex(
      db,
      model(),
      config: const MemoryRetrieverConfig(
        indexInterval: Duration(milliseconds: 10),
      ),
    );
    final retry = model();
    offline = true;
    await index.refresh();
    final pending = await db
        .customSelect('SELECT * FROM memory_embedding_cache')
        .getSingle();
    expect(pending.read<int>('retry_after'), greaterThan(0));
    offline = false;
    final another = await add('Flutter tooling');
    index.start();
    try {
      for (var i = 0; i < 40; i++) {
        final ready = await db
            .customSelect(
              'SELECT memory_id FROM memory_embedding_cache WHERE embedding IS NOT NULL',
            )
            .get();
        if (ready.length == 2) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    } finally {
      await index.dispose();
    }
    final loaded = await MemoryVectorIndex(
      db,
      retry,
    ).searchGlobal('compiler', limit: 4);
    expect(loaded.map((hit) => hit.id), unorderedEquals([item.id, another.id]));
  });

  test(
    'backlog is read-only and counts changed and incompatible vectors',
    () async {
      final entry = await add('Flutter build');
      final index = MemoryVectorIndex(db, model());
      expect(await index.pendingCount(), 1);
      expect(
        await db
            .customSelect(
              "SELECT name FROM sqlite_master WHERE name = 'memory_embedding_cache'",
            )
            .get(),
        isEmpty,
      );
      expect(documentCalls, isEmpty);
      expect(await index.refresh(), 1);
      expect(await index.pendingCount(), 0);
      expect(await MemoryVectorIndex(db, model('new')).pendingCount(), 1);
      await memories.updateContent(entry.id, 'Flutter build tools');
      expect(await index.pendingCount(), 1);
      expect(documentCalls, hasLength(1));
      expect(queryCalls, isEmpty);
    },
  );

  test(
    'SKIP does no vector setup; hybrid lookup deduplicates and respects limits',
    () async {
      final entry = await add('Flutter build optimization');
      await add('desert unrelated');
      final index = MemoryVectorIndex(db, model());
      final retriever = MemoryRetriever(
        chat,
        vectorIndex: index,
        config: const MemoryRetrieverConfig(
          light: MemorySearchLimits(
            maxQueries: 1,
            memoryCandidates: 5,
            historyCandidates: 0,
            maxResults: 1,
            tokenBudget: 25,
          ),
        ),
      );
      MemoryRetrievalDetails? details;
      Future<MemorySearchResult> retrieve(
        String decision,
        List<String> queries,
      ) => retriever.retrieve(
        _route(decision, queries),
        allowedTargets: _targets,
        allowPastConversationRecall: false,
        onDetails: (value) => details = value,
      );
      expect((await retrieve('SKIP', [])).memories, isEmpty);
      expect(
        await db
            .customSelect(
              "SELECT name FROM sqlite_master WHERE name = 'memory_embedding_cache'",
            )
            .get(),
        isEmpty,
      );
      await index.refresh();
      final result = await retrieve('LIGHT', ['Flutter', 'desert']);
      expect(queryCalls, [
        ['Flutter'],
      ]);
      expect(result.memories.single.id, entry.id);
      expect(details!.lookups.map((entry) => entry.channel), [
        MemoryLookupChannel.memoryKeyword,
        MemoryLookupChannel.embedding,
      ]);
      expect(details!.rawHits, {
        MemoryLookupChannel.memoryKeyword: 1,
        MemoryLookupChannel.embedding: 1,
      });
      expect(details!.memories.single.id, entry.id);
      expect(
        result.memories.single.channels,
        MemorySearchChannel.values.toSet(),
      );
      expect(result.estimatedTokens, lessThanOrEqualTo(25));
      final semanticOnly = await retrieve('LIGHT', ['compiler']);
      expect(semanticOnly.memories.single.id, entry.id);
      expect(semanticOnly.memories.single.channels, {
        MemorySearchChannel.semantic,
      });

      offline = true;
      final fallback = await retrieve('LIGHT', ['Flutter']);
      expect(fallback.embeddingFailed, isTrue);
      expect(fallback.memories.single.channels, {MemorySearchChannel.keyword});
    },
  );
}
