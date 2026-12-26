import 'dart:isolate';
import '../../../core/models/input_cost.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/services/api/request_history_context.dart';
import '../../../core/services/api/request_image_context.dart';
import '../../../core/services/logging/context_log_models.dart';
import '../../../core/utils/token_estimator.dart';
import 'context_assembly.dart';
import 'message_builder_service.dart';

/// Keep source labels off the wire. Identity survives late insertions and
/// prevents a new message from inheriting a previous message's labels.
class InputCostPlan {
  InputCostPlan(
    List<Map<String, dynamic>> messages,
    this.mcpNames,
    this.images,
  ) {
    for (final m in messages) {
      final labels = m[kelivoContextSegmentsKey];
      if (labels != null) _tags[m] = labels;
      if (m['role'] == 'user' &&
          m[MessageBuilderService.internalRevisionIdKey] != null) {
        _current = m;
      }
    }
  }
  final _tags = Map<Map<String, dynamic>, Object>.identity();
  Map<String, dynamic>? _current;
  final Set<String> mcpNames;
  final List<ContextImageRef> images;

  Future<InputCost?> estimate(
    List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> tools,
    ProviderKind kind,
    RequestImageContext? imageContext,
  ) async {
    try {
      final current = StringBuffer();
      final rules = StringBuffer();
      final books = <String, StringBuffer>{};
      final tagged = [
        for (final m in messages)
          <String, dynamic>{
            ...m,
            if (m[responsesMemoryItemKey] == true)
              kelivoContextSegmentsKey: [
                ContextSegmentTags.item(
                  source: ContextSource.memorySnapshot,
                  length: extractApiMessageText(m['content']).length,
                ),
              ]
            else if (_tags[m] case final tags?)
              kelivoContextSegmentsKey: tags,
          },
      ];
      final index = messages.indexWhere((m) => identical(m, _current));
      final preview = ContextAssemblyPreview.fromApiMessages(
        apiMessages: tagged,
        tools: tools,
        mcpToolNames: mcpNames,
        images: images,
        imageContext: imageContext,
        onSegment: (message, segment) {
          if (index >= 0 &&
              identical(message, tagged[index]) &&
              segment.source == ContextSource.chatHistory) {
            current.write(segment.text);
          }
          if (segment.source == ContextSource.memoryRules) {
            rules.write(segment.text);
          }
          if (segment.source == ContextSource.worldBook) {
            final key = switch (message['role']) {
              'user' => 'bookUser',
              'assistant' => 'bookAssistant',
              _ => 'bookSystem',
            };
            books.putIfAbsent(key, StringBuffer.new).write(segment.text);
          }
        },
      );
      final job = _CostJob(
        ContextEstimateJob(preview: preview, kind: kind),
        current.toString(),
        rules.toString(),
        books.map((k, v) => MapEntry(k, v.toString())),
      );
      return await Isolate.run(job.call);
    } catch (_) {
      // A diagnostic failure must never cancel a request.
      return null;
    }
  }
}

class _CostJob {
  const _CostJob(this.job, this.current, this.rules, this.books);
  final Map<String, String> books;
  final ContextEstimateJob job;
  final String current, rules;

  InputCost call() {
    final e = job.call();
    final user = estimateTokens(current).clamp(0, e.history);
    final instructions = estimateTokens(rules).clamp(0, e.memory);
    final parts = {
      'system': e.system,
      'injections': e.injections,
      'rules': instructions,
      'memory': e.memory - instructions,
      for (final b in books.entries) b.key: estimateTokens(b.value),
      'history': e.history - user,
      'user': user,
      'images': e.attachments,
      'skills': e.skills,
      'workspace': e.workspace,
      'search': e.search,
      'tools': e.tools,
      'mcp': e.mcpTools,
    }..removeWhere((_, v) => v == 0);
    final details = <String, int>{};
    for (final tool in [...job.tools, ...job.mcpTools]) {
      final fn = tool['function'];
      final name = fn is Map ? fn['name'] : tool['name'];
      final key = name is String && name.isNotEmpty ? name : '?';
      details[key] = (details[key] ?? 0) + estimateToolsTokens([tool]);
    }
    return InputCost(parts, details);
  }
}
