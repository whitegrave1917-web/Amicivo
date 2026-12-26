import 'dart:convert';
import 'dart:io';
import 'package:Cuplivo/core/services/memory/memory_diagnostics.dart';
import 'package:Cuplivo/core/services/memory/memory_retriever.dart';

import 'package:Cuplivo/core/database/app_database.dart';
import 'package:Cuplivo/core/database/chat_database_repository.dart';
import 'package:Cuplivo/core/models/chat_message.dart';
import 'package:Cuplivo/core/models/conversation.dart';
import 'package:Cuplivo/core/services/memory/memory_router.dart';
import 'package:Cuplivo/features/home/services/chat_memory_recall.dart';
import 'package:Cuplivo/features/home/services/memory_recall_logs.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

ChatRecallTrace _trace([MemoryRoute? override, MemorySearchResult? result]) {
  const targets = {MemoryRouteTarget.conversationHistory};
  final route = MemoryRoute.parse(
    jsonEncode({
      'decision': 'SEARCH',
      'confidence': 0.9,
      'intent': 'secret-intent',
      'targets': ['conversation_history'],
      'scope': 'visible',
      'queries': ['secret-query'],
      'reason': 'secret-reason',
    }),
    targets,
  );
  return (
    details: (
      route: override ?? route,
      routerTime: const Duration(milliseconds: 10),
      retrievalTime: const Duration(milliseconds: 20),
      retrieval: null,
      result: result,
      dispositions: const <(MemoryRouteTarget, String), String>{},
      retrievalError: true,
    ),
    assembledText: 'secret-prompt',
    generationRunId: 'run-1',
  );
}

void main() {
  test('scores survive filtering and error responses never leak secrets', () {
    final error = recallFailure(
      const HttpException('HTTP 429: secret-api-key'),
    );
    expect(error, 'HTTP 429');
    final trace = _trace(
      null,
      MemorySearchResult(
        diagnostics: [error],
        scans: const [
          VectorScan(.65, [(id: 'm1', score: .55), (id: 'm2', score: .25)], 10),
        ],
      ),
    );
    for (final detailed in [false, true]) {
      final row = MemoryRecallLogs.encode(
        'chat',
        'reply',
        trace,
        time: DateTime.now(),
        detailed: detailed,
      );
      final scan = row['vectorScans'].single;
      expect(scan['mean'], closeTo(.4, 1e-9));
      expect(scan['passed'], 0);
      expect(scan['max'], .55);
      expect(scan['scores'] != null, detailed);
      expect(jsonEncode(row), isNot(contains('secret')));
    }
  });
  test('only safe router diagnostics persist after reopening', () async {
    final dir = await Directory.systemTemp.createTemp('router-error');
    addTearDown(() => dir.delete(recursive: true));
    final route = await MemoryRouter(model: (_, _, _) async => 'secret-output')
        .route(
          currentMessage: 'private',
          allowedTargets: {MemoryRouteTarget.globalMemory},
        );
    final logs = MemoryRecallLogs(directory: () async => dir);
    logs.record('chat', 'reply', _trace(route), detailed: false);
    await logs.read();
    final rows = await MemoryRecallLogs(directory: () async => dir).read();
    expect(rows.single['routerIssue'], 'invalidJson');
    expect(jsonEncode(rows), isNot(contains('secret')));
  });

  test(
    'logs survive reopening, omit raw text, age out and clear selectively',
    () async {
      final directory = await Directory.systemTemp.createTemp('recall-logs');
      addTearDown(() => directory.delete(recursive: true));
      final existing = File('${directory.path}/logs.txt');
      await existing.writeAsString('keep');
      final expired = File(
        '${directory.path}/memory-recall-2000-01-01-0.jsonl',
      );
      await expired.writeAsString('{}');
      await expired.setLastModified(
        DateTime.now().subtract(const Duration(days: 40)),
      );
      final first = MemoryRecallLogs(directory: () async => directory);
      first.record('chat', 'reply', _trace(), detailed: false);
      first.record('chat', 'reply-2', _trace(), detailed: true);
      await first.read();
      final reopened = MemoryRecallLogs(directory: () async => directory);
      final rows = await reopened.read();
      expect(rows, hasLength(2));
      expect(rows.every((row) => row['status'] == 'ERROR'), isTrue);
      expect(
        rows.singleWhere((row) => row['replyId'] == 'reply')['confidence'],
        isNull,
      );
      expect(
        rows.singleWhere((row) => row['replyId'] == 'reply-2')['confidence'],
        0.9,
      );
      expect(jsonEncode(rows), isNot(contains('secret-')));
      expect(await expired.exists(), isFalse);
      await reopened.clear();
      expect(await reopened.read(), isEmpty);
      expect(await existing.readAsString(), 'keep');
    },
  );

  test(
    'historical source IDs resolve current content in the right conversation',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final repository = ChatDatabaseRepository(database);
      await repository.putMigrationBatch(
        conversations: [Conversation(id: 'history', title: 'History')],
        messages: [
          (
            message: ChatMessage(
              id: 'message',
              role: 'user',
              content: 'current version',
              conversationId: 'history',
            ),
            messageOrder: 0,
          ),
        ],
        toolEventsByMessageId: const {},
        geminiSignaturesByMessageId: const {},
      );
      final source = <String, dynamic>{
        'target': 'conversation_history',
        'id': 'message',
        'conversationId': 'history',
      };
      expect(
        await MemoryRecallLogs.currentSource(repository, source),
        'current version',
      );
      expect(
        await MemoryRecallLogs.currentSource(repository, {
          ...source,
          'conversationId': 'other',
        }),
        isNull,
      );
      expect(
        await MemoryRecallLogs.currentSource(repository, {
          ...source,
          'id': 'missing',
        }),
        isNull,
      );
    },
  );
}
