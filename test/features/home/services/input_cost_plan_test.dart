import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:Cuplivo/core/providers/settings_provider.dart';
import 'package:Cuplivo/core/services/api/request_history_context.dart';
import 'package:Cuplivo/core/services/logging/context_log_models.dart';
import 'package:Cuplivo/core/utils/token_estimator.dart';
import 'package:Cuplivo/features/home/services/input_cost_plan.dart';
import 'package:Cuplivo/features/home/services/message_builder_service.dart';

void main() {
  test(
    'world book roles and separate memory never count as chat history',
    () async {
      final messages = [
        for (final role in ['user', 'system', 'assistant'])
          <String, dynamic>{
            'role': role,
            'content': 'book',
            kelivoContextSegmentsKey: [
              ContextSegmentTags.item(
                source: ContextSource.worldBook,
                length: 4,
              ),
            ],
          },
        <String, dynamic>{
          'role': 'user',
          'content': 'summary',
          responsesMemoryItemKey: true,
        },
      ];
      final plan = InputCostPlan(messages, {}, []);
      for (final m in messages) {
        m.remove(kelivoContextSegmentsKey);
      }
      final result = await plan.estimate(
        messages,
        [],
        ProviderKind.openai,
        null,
      );
      expect(
        result!.parts.keys,
        unorderedEquals(['bookUser', 'bookSystem', 'bookAssistant', 'memory']),
      );
    },
  );

  test(
    'first request separates tagged sources without touching transmitted text',
    () async {
      final input = <String, dynamic>{
        'role': 'user',
        'content': 'hello',
        MessageBuilderService.internalRevisionIdKey: 'q',
        userMemoryTextKey: 'private memory',
      };
      final system = <String, dynamic>{
        'role': 'system',
        'content': 'role\nprivate rules',
      };
      ContextSegmentTags.write(system, [
        ContextSegmentTags.item(source: ContextSource.systemPrompt, length: 5),
        ContextSegmentTags.item(source: ContextSource.memoryRules, length: 13),
      ]);
      final messages = [system, input];
      final plan = InputCostPlan(messages, {'remote'}, []);
      system.remove(kelivoContextSegmentsKey);
      input.remove(MessageBuilderService.internalRevisionIdKey);
      messages.insert(0, {'role': 'system', 'content': 'late setting'});
      final tools = [
        for (final name in ['time', 'remote'])
          <String, dynamic>{
            'type': 'function',
            'function': {
              'name': name,
              'description': 'private tool instructions',
            },
          },
      ];
      final before = jsonEncode(messages);
      final result = await plan.estimate(
        messages,
        tools,
        ProviderKind.claude,
        null,
      );
      expect(result, isNotNull);
      expect(
        result!.parts.keys,
        containsAll(['system', 'memory', 'rules', 'user', 'tools', 'mcp']),
      );
      expect(result.parts['user'], estimateTokens('hello'));
      expect(result.tools.keys, containsAll(['time', 'remote']));
      expect(result.parts['tools'], estimateToolsTokens([tools.first]));
      expect(jsonEncode(result.toJson()), isNot(contains('private')));
      expect(jsonEncode(messages), before);
    },
  );
}
