import 'package:Cuplivo/core/database/chat_database_repository.dart';
import 'package:Cuplivo/core/models/assistant.dart';
import 'package:Cuplivo/core/services/memory/digest_reader.dart';
import 'package:Cuplivo/core/services/memory/digest_agent.dart';
import 'package:Cuplivo/core/services/memory/digest_synthesis.dart';
import 'package:Cuplivo/core/services/memory/memory_prompts.dart';
import 'package:Cuplivo/features/settings/pages/memory_digest_page.dart';
import 'package:Cuplivo/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FirstBatch extends Fake implements DigestSnapshot {
  @override
  bool get hasMore => true;
  @override
  Null cursor(String id) => null;
}

class _Notes extends Fake implements ChatDatabaseRepository {
  @override
  Future<List<({String id, int clock, bool streaming})>> digestRevisions(
    String conversationId,
  ) async => [(id: 'm1', clock: 1, streaming: false)];
  final rows = <String, String>{};
  @override
  Future<String?> readDigestState(String scope) async => rows[scope];
  @override
  Future<bool> publishDigestState(
    String scope, {
    required String? expected,
    required String value,
    required Future<void> Function() validate,
  }) async {
    if (rows[scope] != expected) return false;
    await validate();
    rows[scope] = value;
    return true;
  }
}

void main() {
  testWidgets('Chinese notes fit a phone and persist edits', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final owner = Assistant(
      id: 'a',
      name: 'a',
      allowPastConversationRecall: true,
      generateConversationSummary: true,
    );
    final reader = DigestReader(
      _Notes(),
      assistant: () => owner,
      workspaceId: null,
      isTemporary: (_) => false,
    );
    final calls = <bool>[];
    final d = DigestSynthesis(
      DigestAgent(
        reader,
        (_, i, t) async => throw StateError('unexpected call'),
      ),
      language: MemoryPromptLang.zh,
    );
    await d.editNote(0, '【编曲】副歌降调，尚未试唱\n【阅读】想再读一遍小说结尾');
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: RepaintBoundary(
          key: const Key('view'),
          child: Scaffold(
            appBar: AppBar(title: const Text('重点记忆摘要')),
            body: DigestPanel(
              service: d,
              chatId: "c",
              chatTitle: 'Claude · 周末的安排',
              ids: const {'c'},
              model: 'Local / Summary',
              choose: () {},
              chooseModel: () {},
              run: (restart) async {
                calls.add(restart);
                if (calls.length == 1 || restart) return _FirstBatch();
                return null;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
    expect(find.text('开场注入'), findsOneWidget);
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
    await tester.enterText(find.byType(TextFormField), '改成周六试唱');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
    expect((await d.overview()).current.text, contains('周六'));
    await tester.tap(find.text('恢复上一版'));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
    expect((await d.overview()).current.text, contains('副歌'));
    expect(find.text('所选聊天 · 已整理 0 / 1 条'), findsOneWidget);
    await tester.ensureVisible(find.text('整理至最新'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('整理至最新'));
    await tester.pumpAndSettle();
    expect(calls, [false, false]);
    await tester.tap(find.text('重新整理'));
    await tester.pumpAndSettle();
    expect(calls, [false, false]);
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(calls, [false, false, true, false]);
  }, timeout: const Timeout(Duration(seconds: 35)));
}
