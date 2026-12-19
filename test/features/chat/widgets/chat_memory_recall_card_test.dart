import 'package:Cuplivo/core/services/memory/memory_router.dart';
import 'package:Cuplivo/features/chat/widgets/chat_memory_recall_card.dart';
import 'package:Cuplivo/features/home/services/chat_memory_recall.dart';
import 'package:Cuplivo/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('recall card is private to its reply revision and expands', (
    tester,
  ) async {
    final route = await const MemoryRouter().route(
      currentMessage: 'Find my notes',
      allowedTargets: const {MemoryRouteTarget.conversationHistory},
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ListView(
            children: const [
              ChatMemoryRecallCard(conversationId: 'chat', replyId: 'reply-v1'),
              ChatMemoryRecallCard(conversationId: 'chat', replyId: 'reply-v2'),
            ],
          ),
        ),
      ),
    );
    expect(find.byType(ExpansionTile), findsNothing);

    ChatRecallTraces.instance.record('chat', 'reply-v2', (
      details: (
        route: route,
        routerTime: const Duration(milliseconds: 120),
        retrievalTime: null,
        retrieval: null,
        result: null,
        dispositions: const <(MemoryRouteTarget, String), String>{},
        retrievalError: false,
      ),
      assembledText: '',
      generationRunId: 'test-run',
    ));
    await tester.pump();
    expect(find.byType(ExpansionTile), findsOneWidget);
    final card = find.textContaining('Memory recall · ERROR');
    expect(card, findsOneWidget);
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(find.textContaining('unconfigured'), findsWidgets);
    expect(find.textContaining('Assembled for this request'), findsOneWidget);
  });
}
