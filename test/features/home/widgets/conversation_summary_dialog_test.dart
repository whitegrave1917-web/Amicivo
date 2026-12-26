import 'package:Cuplivo/core/models/conversation.dart';
import 'package:Cuplivo/core/services/chat/chat_service.dart';
import 'package:Cuplivo/features/chat/widgets/conversation_summary_dialog.dart';
import 'package:Cuplivo/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Chat extends ChatService {
  Conversation conversation = Conversation(id: 'one', title: '冰淇淋口味讨论');
  @override
  Conversation? getCompleteConversation(String id) => conversation;
  @override
  Future<int> resolveMessageCount(String conversationId) async => 8;
  @override
  Future<void> saveSummarySettings(
    Conversation original, {
    required String? summary,
    required bool excluded,
    required int cursor,
  }) async {
    conversation = original.copyWith(
      summary: summary,
      clearSummary: summary == null,
      lastSummarizedMessageCount: cursor,
      extras: {Conversation.excludeSummaryKey: excluded},
    );
  }
}

void main() {
  testWidgets('edit, exclude, cancel and clear a conversation summary', (
    tester,
  ) async {
    final chat = _Chat();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showConversationSummaryDialog(context, chat, 'one'),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await tap('打开');
    const note = '讨论了蓝莓冰淇淋和水果塔，下次想试试自己做。';
    await tester.enterText(find.byType(TextField), note);
    await tap('排除此对话摘要');
    expect(find.textContaining('原文仍可搜索'), findsOneWidget);
    await tap('保存');
    expect(chat.conversation.summary, note);
    expect(chat.conversation.lastSummarizedMessageCount, 8);
    expect(chat.conversation.summaryExcluded, isTrue);
    await tap('打开');
    await tap('排除此对话摘要');
    await tap('取消');
    expect(chat.conversation.summaryExcluded, isTrue);
    await tap('打开');
    await tester.enterText(find.byType(TextField), '');
    await tap('排除此对话摘要');
    await tap('保存');
    expect(chat.conversation.summaryExcluded, isFalse);
    expect(chat.conversation.summary, isNull);
    expect(chat.conversation.lastSummarizedMessageCount, 0);
  });
}
