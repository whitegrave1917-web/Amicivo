import 'dart:async';
import 'dart:convert';

import 'package:Cuplivo/core/services/api/request_timeout.dart';
import 'package:Cuplivo/core/services/memory/memory_router.dart';
import 'package:flutter_test/flutter_test.dart';

const _allowed = {
  MemoryRouteTarget.globalMemory,
  MemoryRouteTarget.conversationHistory,
};

const _search = {
  'decision': 'SEARCH',
  'confidence': 0.9,
  'intent': 'Find prior build fix',
  'targets': ['conversation_history'],
  'scope': 'visible',
  'queries': ['Cuplivo Windows atlstr.h'],
  'reason': 'User refers to a prior conversation',
};

void main() {
  test('passes configured deadline and classifies API cancellation', () async {
    const deadline = Duration(seconds: 23);
    expect(const MemoryRouter().timeout, const Duration(seconds: 15));
    final route =
        await MemoryRouter(
          timeout: deadline,
          model: (_, _, timeout) async {
            expect(timeout, deadline);
            throw RequestTimeoutException(timeout);
          },
        ).route(
          currentMessage: 'Find my earlier build fix',
          allowedTargets: _allowed,
        );
    expect(route.failure, MemoryRouterFailure.timeout);
    expect(route.shouldRetrieve, isFalse);
  });

  test(
    'passes recent turns and supplied context through exactly one call',
    () async {
      var calls = 0;
      final router = MemoryRouter(
        instructions: 'Custom retrieval policy',
        model: (instructions, input, timeout) async {
          calls++;
          expect(instructions, startsWith('Custom retrieval policy'));
          expect(instructions, contains('Return one JSON object'));
          final data = jsonDecode(input) as Map;
          expect(
            data['currentMessage'],
            'What did we do about that last time?',
          );
          expect(data['taskContext'], 'Investigate Windows build');
          expect(data['projectContext'], 'Cuplivo');
          expect(data['injectedMemorySummary'], 'Uses Flutter');
          expect(data['allowedTargets'], [
            'global_memory',
            'conversation_history',
          ]);
          final turns = data['recentTurns'] as List;
          expect(turns, hasLength(8));
          expect(turns.first.first['text'], 'Question 2');
          expect(turns.last.last['text'], 'Compiler says atlstr.h is missing');
          expect(input, isNot(contains('private tool output')));
          return jsonEncode(_search);
        },
      );
      final route = await router.route(
        currentMessage: 'What did we do about that last time?',
        recentMessages: [
          for (var i = 0; i < 10; i++) ...[
            (role: 'user', text: 'Question $i'),
            (role: 'assistant', text: 'Compiler says atlstr.h is missing'),
          ],
          (role: 'tool', text: 'private tool output'),
        ],
        taskContext: 'Investigate Windows build',
        projectContext: 'Cuplivo',
        injectedMemorySummary: 'Uses Flutter',
        allowedTargets: _allowed,
      );
      expect(calls, 1);
      expect(route.decision, MemoryRouteDecision.search);
      expect(route.queries, ['Cuplivo Windows atlstr.h']);
    },
  );

  test(
    'clips long history and current input within an estimated budget',
    () async {
      final longText = List.filled(30000, '汉').join();
      final router = MemoryRouter(
        model: (_, input, _) async {
          final data = jsonDecode(input) as Map;
          expect((data['currentMessage'] as String).length, lessThan(2000));
          expect((data['recentTurns'] as List).length, lessThan(8));
          return jsonEncode(_search);
        },
      );
      expect(
        (await router.route(
          currentMessage: longText,
          recentMessages: [
            for (var i = 0; i < 12; i++) (role: 'user', text: longText),
          ],
          allowedTargets: _allowed,
        )).shouldRetrieve,
        isTrue,
      );
    },
  );

  test('SKIP and empty UNCERTAIN bypass the simulated retriever', () async {
    for (final decision in ['SKIP', 'UNCERTAIN', 'LIGHT', 'SEARCH']) {
      var lookups = 0;
      final retrieve = decision == 'LIGHT' || decision == 'SEARCH';
      final route = await MemoryRouter(
        model: (_, _, _) async => jsonEncode({
          ..._search,
          'decision': decision,
          if (!retrieve) ...{'targets': [], 'queries': [], 'scope': 'none'},
        }),
      ).route(currentMessage: 'Carry on', allowedTargets: _allowed);
      if (route.shouldRetrieve) lookups++;
      expect(route.failure, isNull);
      expect(lookups, retrieve ? 1 : 0);
    }
  });

  test(
    'normalizes only a single wrapped object and verifies prompt examples',
    () async {
      var calls = 0;
      final route = await MemoryRouter(
        model: (prompt, _, _) async {
          calls++;
          final examples = prompt
              .split('\n')
              .where((s) => s.startsWith('{'))
              .map((s) => MemoryRoute.parse(s, _allowed).decision);
          expect(examples.toSet(), MemoryRouteDecision.values.toSet());
          final body = jsonEncode({
            ..._search,
            'confidence': '0.9',
            'decision': ' search ',
            'scope': 'VISIBLE',
            'targets': ['CONVERSATION_HISTORY'],
            'queries': ['abc', ' abc ', 'xyz'],
          });
          return '```JSON\n$body\n```';
        },
      ).route(currentMessage: 'test', allowedTargets: _allowed);
      expect(calls, 1);
      expect(route.queries, ['abc', 'xyz']);
      expect(route.confidence, 0.9);
      expect(route.decision, MemoryRouteDecision.search);
    },
  );

  test(
    'safe failure codes distinguish syntax, fields and permissions',
    () async {
      for (final (body, code) in [
        (' ', 'empty'),
        ('secret', 'invalidJson'),
        ('{}', 'missingField'),
        ('[]', 'notObject'),
        (jsonEncode({..._search, 'scope': 'global'}), 'scope'),
        (
          jsonEncode({
            ..._search,
            'targets': ['PROJECT_MEMORY'],
          }),
          'forbiddenTarget',
        ),
        (jsonEncode({..._search, 'decision': 'skip'}), 'inconsistentPlan'),
        (jsonEncode({..._search, 'reason': ''}), 'reason'),
        (jsonEncode({..._search, 'confidence': '1.2'}), 'confidence'),
        (jsonEncode({..._search, 'secret': true}), 'extraField'),
      ]) {
        final route = await MemoryRouter(
          model: (_, _, _) async => body,
        ).route(currentMessage: 'test', allowedTargets: _allowed);
        expect(route.outputIssue?.name, code);
        expect(route.shouldRetrieve, false);
      }
    },
  );

  for (final invalid in [
    'Here is JSON: ${jsonEncode(_search)}',
    jsonEncode({..._search, 'confidence': '90%'}),
    jsonEncode({..._search, 'confidence': 1.1}),
    jsonEncode({
      ..._search,
      'targets': ['project_memory'],
    }),
    jsonEncode({
      ..._search,
      'targets': ['conversation_history', 'conversation_history'],
    }),
    jsonEncode({..._search, 'scope': 'project'}),
    jsonEncode({..._search, 'decision': 'SKIP'}),
    jsonEncode({..._search, 'queries': []}),
    jsonEncode({
      ..._search,
      'queries': ['  '],
    }),
    jsonEncode({..._search, 'queries': List.filled(5, 'name')}),
    jsonEncode({..._search, 'conversationId': 'invented'}),
  ]) {
    test('invalid response falls back without retrieval: $invalid', () async {
      final route = await MemoryRouter(
        model: (_, _, _) async => invalid,
      ).route(currentMessage: 'Look it up', allowedTargets: _allowed);
      expect(route.failure, MemoryRouterFailure.invalidOutput);
      expect(route.shouldRetrieve, isFalse);
    });
  }

  test(
    'missing model, request failure and timeout fail open for chat',
    () async {
      final cases = [
        (const MemoryRouter(), MemoryRouterFailure.unconfigured),
        (
          MemoryRouter(model: (_, _, _) async => throw StateError('auth')),
          MemoryRouterFailure.requestFailed,
        ),
        (
          MemoryRouter(
            model: (_, _, _) => Completer<String>().future,
            timeout: const Duration(milliseconds: 1),
          ),
          MemoryRouterFailure.timeout,
        ),
      ];
      for (final (router, failure) in cases) {
        final route = await router.route(
          currentMessage: 'Find the earlier design',
          allowedTargets: _allowed,
        );
        expect(route.failure, failure);
        expect(route.decision, MemoryRouteDecision.skip);
        expect(route.shouldRetrieve, isFalse);
      }
    },
  );

  test('empty input or unavailable targets never call a model', () async {
    final router = MemoryRouter(
      model: (_, _, _) async => fail('unexpected call'),
    );
    final empty = await router.route(
      currentMessage: ' ',
      allowedTargets: _allowed,
    );
    final denied = await router.route(
      currentMessage: 'Look it up',
      allowedTargets: {},
    );
    for (final route in [empty, denied]) {
      expect(route.failure, isNull);
      expect(route.shouldRetrieve, isFalse);
    }
  });
}
