import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:Cuplivo/core/services/memory/conversation_summary_update.dart';
import 'package:Cuplivo/core/utils/token_estimator.dart' show estimateTokens;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';

import '../../../support/business_test_harness.dart';
import 'package:Cuplivo/core/database/chat_database_repository.dart';
import 'package:Cuplivo/core/providers/assistant_provider.dart';
import 'package:Cuplivo/core/providers/mcp_provider.dart';
import 'package:Cuplivo/core/providers/settings_provider.dart';
import 'package:Cuplivo/core/services/chat/chat_service.dart';
import 'package:Cuplivo/core/services/mcp/mcp_tool_service.dart';
import 'package:Cuplivo/features/home/controllers/home_page_controller.dart';
import 'package:Cuplivo/features/home/controllers/scroll_controller.dart';
import 'package:Cuplivo/features/home/widgets/chat_input_bar.dart';
import 'package:Cuplivo/l10n/app_localizations.dart';
import '../../../support/temp_directory_cleanup.dart';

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
  test('incremental updates preserve old facts and never cut a revision', () {
    const update = ConversationSummaryUpdate('[ADD]', '原计划');
    expect(update.apply('新增'), '原计划\n新增');
    expect(update.apply('[ADD] 原计划'), '原计划');
    expect(update.apply('[REVISE] 改为明天'), '改为明天');
    expect(() => update.apply('[REVISE]'), throwsFormatException);
    expect(() => update.apply('[ADD] ${'狗' * 500}'), throwsFormatException);
    expect(update.render('新对话'), contains('原计划'));
    expect(update.render('新对话'), contains('新对话'));
    expect(
      const ConversationSummaryUpdate('custom', 'old').apply('new'),
      'new',
    );
  });

  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory directory;
  late PathProviderPlatform previousPathProvider;
  late ChatDatabaseRepository repository;
  late ChatService chatService;
  late HttpServer server;
  late SettingsProvider settings;
  late AssistantProvider assistantProvider;
  var generateTextRequestCount = 0;
  late String output;
  late String payload;
  Future<void> Function()? beforeResponse;

  Future<void> handleApiRequest(HttpRequest request) async {
    final body =
        jsonDecode(await utf8.decoder.bind(request).join())
            as Map<String, dynamic>;
    if (body['stream'] != true) {
      generateTextRequestCount++;
      payload = jsonEncode(body);
      await beforeResponse?.call();
    }
    request.response.statusCode = HttpStatus.ok;
    request.response.headers.contentType = ContentType.json;
    request.response.write(
      jsonEncode({
        'choices': [
          {
            'message': {'content': output},
          },
        ],
      }),
    );
    await request.response.close();
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('kelivo_summary_');
    previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProviderPlatform(directory.path);
    HttpOverrides.global = null;
    repository = ChatDatabaseRepository.open(
      file: File('${directory.path}/kelivo.db'),
    );
    await repository.ensureReady();
    chatService = ChatService(existingRepository: repository);
    await chatService.init();
    generateTextRequestCount = 0;
    output = 'User prefers dark mode.';
    beforeResponse = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(handleApiRequest);
  });

  tearDown(() async {
    PathProviderPlatform.instance = previousPathProvider;
    try {
      await server.close(force: true);
    } catch (_) {}
    try {
      await chatService.close().timeout(const Duration(seconds: 10));
    } catch (_) {}
    try {
      await repository.close().timeout(const Duration(seconds: 10));
    } catch (_) {}
    await deleteDirectoryWhenReleased(directory, keepLockedLeftovers: true);
  });

  Future<HomePageController> pumpHarness(WidgetTester tester) async {
    HomePageController? controller;
    final baseUrl = 'http://${server.address.address}:${server.port}/v1';
    await tester.runAsync(() async {
      final settingsPrefs = createBusinessTestPreferences();
      await settingsPrefs.load();
      settings = SettingsProvider(settingsPrefs);
      await settings.loaded;
      await settings.setProviderConfig(
        'SiliconFlow',
        ProviderConfig(
          id: 'SiliconFlow',
          enabled: true,
          name: 'SiliconFlow',
          apiKey: 'summary-test-key',
          baseUrl: baseUrl,
          providerType: ProviderKind.openai,
        ),
      );
      await settings.setCurrentModel('SiliconFlow', 'test-model');
      await settings.setSummaryModel('SiliconFlow', 'test-model');

      final assistantPrefs = createBusinessTestPreferences();
      await assistantPrefs.load();
      assistantProvider = AssistantProvider(preferences: assistantPrefs);
      await assistantProvider.loaded;
      final assistantId = await assistantProvider.addAssistant(
        name: 'Summary Assistant',
      );
      await assistantProvider.setCurrentAssistant(assistantId);
      final assistant = assistantProvider.currentAssistant!;
      await assistantProvider.updateAssistant(
        assistant.copyWith(
          allowPastConversationRecall: true,
          generateConversationSummary: true,
          recentChatsSummaryMessageCount: 1,
        ),
      );
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          ChangeNotifierProvider<ChatService>.value(value: chatService),
          ChangeNotifierProvider<AssistantProvider>.value(
            value: assistantProvider,
          ),
          ChangeNotifierProvider<McpProvider>(
            create: (_) =>
                McpProvider(preferences: createBusinessTestPreferences()),
          ),
          ChangeNotifierProvider<McpToolService>(
            create: (_) => McpToolService(),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: _ControllerHarness(onCreated: (value) => controller = value),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    return controller!;
  }

  Future<void> seedTwoTurnConversation(String conversationId) async {
    await chatService.addMessage(
      conversationId: conversationId,
      role: 'user',
      content: 'Remember that I prefer dark mode.',
    );
    await chatService.addMessage(
      conversationId: conversationId,
      role: 'assistant',
      content: 'Got it.',
    );
    expect(
      chatService.getMessageCount(conversationId),
      greaterThanOrEqualTo(1),
    );
  }

  testWidgets(
    'temporary conversation skips summary generation and makes no model call',
    (tester) async {
      final controller = await pumpHarness(tester);
      await tester.runAsync(() async {
        final temp = await chatService.createDraftConversation(
          title: 'Temporary Chat',
          assistantId: assistantProvider.currentAssistantId,
          temporary: true,
        );
        expect(chatService.isTemporaryConversation(temp.id), isTrue);
        await seedTwoTurnConversation(temp.id);

        await controller.debugViewModel.debugMaybeGenerateSummaryFor(temp.id);

        expect(
          generateTextRequestCount,
          0,
          reason: 'temporary chats must not spend an LLM call on a summary',
        );
        final after = chatService.getConversation(temp.id)!;
        expect(after.summary, anyOf(isNull, isEmpty));
        expect(after.lastSummarizedMessageCount, 0);
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('leave respects the threshold and respects custom prompts', (
    tester,
  ) async {
    final controller = await pumpHarness(tester);
    await tester.runAsync(() async {
      await settings.setMemoryPromptLang('zh');
      expect(settings.summaryPrompt, contains('共同玩笑'));
      await settings.setSummaryPrompt(
        'custom {previous_summary} {user_messages}',
      );
      await settings.setMemoryPromptLang('en');
      await assistantProvider.updateAssistant(
        assistantProvider.currentAssistant!.copyWith(
          recentChatsSummaryMessageCount: 3,
        ),
      );
      final convo = await chatService.createConversation(
        title: 'short',
        assistantId: assistantProvider.currentAssistantId,
      );
      final run = controller.debugViewModel.debugMaybeGenerateSummaryFor;
      await chatService.addMessage(
        conversationId: convo.id,
        role: 'user',
        content: 'Short chat',
      );
      await run(convo.id);
      await chatService.addMessage(
        conversationId: convo.id,
        role: 'assistant',
        content: 'Reply',
      );
      await run(convo.id);
      expect(generateTextRequestCount, 0);
      final vm = controller.debugViewModel;
      final next = await chatService.createConversation(
        title: 'next',
        assistantId: assistantProvider.currentAssistantId,
      );
      await vm.switchConversation(convo.id);
      await vm.switchConversation(next.id);
      await run(convo.id);
      expect(generateTextRequestCount, 0);
      await vm.switchConversation(convo.id);
      await seedTwoTurnConversation(convo.id);
      final requested = Completer<void>();
      final release = Completer<void>();
      beforeResponse = () async {
        requested.complete();
        await release.future;
      };
      output = '🐶' * 550;
      try {
        await vm
            .switchConversation(next.id)
            .timeout(const Duration(seconds: 5));
        expect(vm.currentConversation?.id, next.id);
        await requested.future.timeout(const Duration(seconds: 5));
      } finally {
        release.complete();
      }
      await Future.wait([run(convo.id), run(convo.id)]);
      await run(convo.id);
      expect(generateTextRequestCount, 1);
      expect(payload, contains('custom'));
      expect(payload, contains('Short chat'));
      expect(payload, contains('Reply'));
      expect(chatService.getConversation(convo.id)!.summary, '🐶' * 500);
      await settings.resetSummaryPrompt();
      expect(settings.summaryPrompt, contains('shared jokes'));
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'empty and stale responses never replace the saved note or cursor',
    (tester) async {
      final controller = await pumpHarness(tester);
      await tester.runAsync(() async {
        final convo = await chatService.createConversation(
          title: 'stale',
          assistantId: assistantProvider.currentAssistantId,
        );
        await seedTwoTurnConversation(convo.id);
        await chatService.updateConversationSummary(
          convo.id,
          'old {messages}',
          2,
        );
        await seedTwoTurnConversation(convo.id);
        final run = controller.debugViewModel.debugMaybeGenerateSummaryFor;
        final failures = <Object>[];
        controller.debugViewModel.onBackgroundTaskError = (_, error) =>
            failures.add(error);
        output = ' ';
        await run(convo.id);
        expect(failures, ['empty_response']);
        expect(payload, contains('old {messages}'));
        expect(
          chatService.getConversation(convo.id)!.summary,
          'old {messages}',
        );
        expect(
          chatService.getConversation(convo.id)!.lastSummarizedMessageCount,
          2,
        );
        beforeResponse = () =>
            chatService.updateConversationSummary(convo.id, 'manual', 2);
        output = 'stale';
        await run(convo.id);
        expect(chatService.getConversation(convo.id)!.summary, 'manual');
        expect(
          chatService.getConversation(convo.id)!.lastSummarizedMessageCount,
          2,
        );
        expect(generateTextRequestCount, 2);
      });
      expect(tester.takeException(), isNull);
    },
  );

  test('long dialogue keeps both ends of each turn within budget', () async {
    final convo = await chatService.createConversation(title: 'budget');
    for (var i = 0; i < 8; i++) {
      await chatService.addMessage(
        conversationId: convo.id,
        role: i.isEven ? 'user' : 'assistant',
        content: 'start$i${'测试🐶' * 1800}end$i',
      );
    }
    final source = await chatService.generateSummarySource(
      convo.id,
      start: 0,
      end: 8,
      requireComplete: true,
    );
    expect(estimateTokens(source), lessThanOrEqualTo(4000));
    for (var i = 0; i < 8; i++) {
      expect(source, contains('start$i'));
      expect(source, contains('end$i'));
    }
  });

  testWidgets(
    '30-message interval survives idle, switching and background replies',
    (tester) async {
      final vm = (await pumpHarness(tester)).debugViewModel;
      late String id;
      await tester.runAsync(() async {
        await assistantProvider.updateAssistant(
          assistantProvider.currentAssistant!.copyWith(
            recentChatsSummaryMessageCount: 30,
          ),
        );
        id = (await chatService.createConversation(
          title: 'idle',
          assistantId: assistantProvider.currentAssistantId,
        )).id;
        await vm.switchConversation(id);
        await seedTwoTurnConversation(id);
      });
      await vm.debugMaybeGenerateSummaryFor(id);
      await tester.pump(const Duration(minutes: 3));
      await tester.runAsync(() async {
        final next = await chatService.createConversation(
          title: 'next',
          assistantId: assistantProvider.currentAssistantId,
        );
        await vm.switchConversation(next.id);
        for (var i = 1; i < 14; i++) {
          await seedTwoTurnConversation(id);
        }
        await vm.debugMaybeGenerateSummaryFor(id);
        expect(generateTextRequestCount, 0);
        await seedTwoTurnConversation(id);
        await vm.debugMaybeGenerateSummaryFor(id);
        expect(generateTextRequestCount, 1);
        expect(chatService.getConversation(id)!.lastSummarizedMessageCount, 30);
        await seedTwoTurnConversation(id);
        await vm.debugMaybeGenerateSummaryFor(id);
        expect(generateTextRequestCount, 1);
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('excluded chat skips automatic generation and can be restored', (
    tester,
  ) async {
    final controller = await pumpHarness(tester);
    await tester.runAsync(() async {
      final convo = await chatService.createConversation(
        title: 'manual',
        assistantId: assistantProvider.currentAssistantId,
        extras: {'keep': 1},
      );
      await seedTwoTurnConversation(convo.id);
      await chatService.saveSummarySettings(
        convo,
        summary: null,
        excluded: true,
        cursor: 0,
      );
      final run = controller.debugViewModel.debugMaybeGenerateSummaryFor;
      await run(convo.id);
      expect(generateTextRequestCount, 0);
      final hidden = chatService.getConversation(convo.id)!;
      expect(hidden.extras['keep'], 1);
      await chatService.saveSummarySettings(
        hidden,
        summary: null,
        excluded: false,
        cursor: 0,
      );
      await run(convo.id);
      expect(generateTextRequestCount, 1);
      expect(
        chatService.getConversation(convo.id)!.summary,
        'User prefers dark mode.',
      );
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'keep advances the cursor without rewriting, then append and revise',
    (tester) async {
      final controller = await pumpHarness(tester);
      await tester.runAsync(() async {
        final convo = await chatService.createConversation(
          title: 'ongoing',
          assistantId: assistantProvider.currentAssistantId,
        );
        final run = controller.debugViewModel.debugMaybeGenerateSummaryFor;
        Future<void> turn(String user, String response) async {
          await chatService.addMessage(
            conversationId: convo.id,
            role: 'user',
            content: user,
          );
          await chatService.addMessage(
            conversationId: convo.id,
            role: 'assistant',
            content: '收到',
          );
          output = response;
          await run(convo.id);
        }

        await turn('你好', '[KEEP]');
        expect(chatService.getConversation(convo.id)!.summary, isNull);
        await turn('周末试唱', '[ADD] 周末试唱');
        await turn('击掌', '[KEEP]');
        expect(payload, contains('周末试唱'));
        expect(payload, contains('击掌'));
        expect(chatService.getConversation(convo.id)!.summary, '周末试唱');
        expect(
          chatService.getConversation(convo.id)!.lastSummarizedMessageCount,
          6,
        );
        await run(convo.id);
        expect(generateTextRequestCount, 3);
        await turn('还有画稿', '[ADD] 画稿待交');
        expect(payload, isNot(contains('击掌')));
        expect(chatService.getConversation(convo.id)!.summary, '周末试唱\n画稿待交');
        await turn('试唱改到下周', '[REVISE] 下周试唱，画稿待交');
        expect(chatService.getConversation(convo.id)!.summary, '下周试唱，画稿待交');
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('ordinary conversation still generates a summary via the model', (
    tester,
  ) async {
    final controller = await pumpHarness(tester);
    await tester.runAsync(() async {
      final convo = await chatService.createConversation(
        title: 'Ordinary Chat',
        assistantId: assistantProvider.currentAssistantId,
      );
      await seedTwoTurnConversation(convo.id);

      final run = controller.debugViewModel.debugMaybeGenerateSummaryFor;
      await Future.wait([run(convo.id), run(convo.id)]);

      expect(generateTextRequestCount, 1);
      final after = chatService.getConversation(convo.id)!;
      expect(after.summary, 'User prefers dark mode.');
      expect(after.lastSummarizedMessageCount, greaterThan(0));
      // Unmount before the temp directory goes away: the controller closes its
      // database asynchronously in dispose, and Windows refuses to unlink it
      // until then.
      await tester.pumpWidget(const SizedBox());
    });
    expect(tester.takeException(), isNull);
  });

  test('summary includes both speakers within the raw cursor range', () async {
    final convo = await chatService.createConversation(
      title: 'incremental summary',
    );
    for (final (role, content) in [
      ('user', 'already summarized'),
      ('assistant', 'previous answer'),
      ('user', '   '),
      ('user', '  first  '),
      ('assistant', 'assistant text'),
      ('user', 'x' * 2100),
      ('user', 'after snapshot'),
    ]) {
      await chatService.addMessage(
        conversationId: convo.id,
        role: role,
        content: content,
      );
    }
    expect(
      await chatService.generateSummarySource(convo.id, start: 2, end: 6),
      'user: "first"\nassistant: "assistant text"\nuser: "${'x' * 2100}"',
    );
    expect(
      await chatService.generateSummarySource(convo.id, start: 2, end: 5),
      'user: "first"\nassistant: "assistant text"',
    );
  });

  testWidgets(
    'legacy mode generates summary when only allowPastConversationRecall is on',
    (tester) async {
      final controller = await pumpHarness(tester);
      await tester.runAsync(() async {
        await settings.setLegacyMemoryMode(true);
        await assistantProvider.updateAssistant(
          assistantProvider.currentAssistant!.copyWith(
            allowPastConversationRecall: true,
            generateConversationSummary: false,
            recentChatsSummaryMessageCount: 1,
          ),
        );
        final convo = await chatService.createConversation(
          title: 'Ordinary Chat',
          assistantId: assistantProvider.currentAssistantId,
        );
        await seedTwoTurnConversation(convo.id);

        await controller.debugViewModel.debugMaybeGenerateSummaryFor(convo.id);

        expect(generateTextRequestCount, 1);
        final after = chatService.getConversation(convo.id)!;
        expect(after.summary, 'User prefers dark mode.');
        expect(after.lastSummarizedMessageCount, greaterThan(0));
      });
      expect(tester.takeException(), isNull);
    },
  );
}

class _ControllerHarness extends StatefulWidget {
  const _ControllerHarness({required this.onCreated});

  final ValueChanged<HomePageController> onCreated;

  @override
  State<_ControllerHarness> createState() => _ControllerHarnessState();
}

class _ControllerHarnessState extends State<_ControllerHarness>
    with TickerProviderStateMixin {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _inputBarKey = GlobalKey();
  final _inputFocus = FocusNode();
  final _inputController = TextEditingController();
  final _mediaController = ChatInputBarController();
  final _scrollController = ChatAutoFollowScrollController();
  late final HomePageController _controller;

  @override
  void initState() {
    super.initState();
    _controller = HomePageController(
      context: context,
      vsync: this,
      scaffoldKey: _scaffoldKey,
      inputBarKey: _inputBarKey,
      inputFocus: _inputFocus,
      inputController: _inputController,
      mediaController: _mediaController,
      scrollController: _scrollController,
    );
    widget.onCreated(_controller);
  }

  @override
  void dispose() {
    _controller.dispose();
    _inputFocus.dispose();
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(key: _scaffoldKey);
}
