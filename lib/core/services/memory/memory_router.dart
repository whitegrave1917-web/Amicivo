import 'dart:async';
import 'dart:convert';

import '../api/request_timeout.dart';
import 'memory_prompts.dart';
import 'memory_diagnostics.dart';

import '../../utils/token_estimator.dart';

enum MemoryRouteDecision { skip, light, search, uncertain }

enum MemoryRouteTarget {
  globalMemory('global_memory'),
  projectMemory('project_memory'),
  conversationHistory('conversation_history');

  const MemoryRouteTarget(this.wireName);
  final String wireName;
}

enum MemoryRouteScope { none, visible, project }

enum MemoryRouterFailure { unconfigured, timeout, invalidOutput, requestFailed }

enum RouterOutputIssue {
  empty,
  tooLong,
  invalidJson,
  notObject,
  missingField,
  extraField,
  decision,
  scope,
  confidence,
  targets,
  forbiddenTarget,
  queries,
  intent,
  reason,
  inconsistentPlan,
}

final class _RouteFormatException extends FormatException {
  _RouteFormatException(this.issue) : super(issue.name);
  final RouterOutputIssue issue;
}

typedef MemoryRouterMessage = ({String role, String text});
typedef MemoryRouterModel =
    Future<String> Function(
      String instructions,
      String input,
      Duration timeout,
    );

final class MemoryRoute {
  const MemoryRoute._({
    required this.decision,
    required this.confidence,
    required this.intent,
    required this.targets,
    required this.scope,
    required this.queries,
    required this.reason,
    this.failure,
    this.diagnostic,
    this.outputIssue,
    this.fast = false,
  });

  final MemoryRouteDecision decision;
  final double confidence;
  final String intent;
  final List<MemoryRouteTarget> targets;
  final MemoryRouteScope scope;
  final List<String> queries;
  final String reason;
  final MemoryRouterFailure? failure;
  final String? diagnostic;
  final RouterOutputIssue? outputIssue;

  final bool fast;
  factory MemoryRoute.quick(String query, {required bool chinese}) =>
      MemoryRoute._(
        fast: true,
        decision: MemoryRouteDecision.light,
        confidence: 1,
        intent: 'quick_recall',
        targets: const [MemoryRouteTarget.globalMemory],
        scope: MemoryRouteScope.visible,
        queries: [query],
        reason: chinese
            ? '直接匹配长期记忆，跳过路由模型。'
            : 'Direct long-term recall without a routing model.',
      );

  bool get shouldRetrieve => targets.isNotEmpty && queries.isNotEmpty;

  factory MemoryRoute.explicitSearch(String query, MemoryRouteTarget target) =>
      MemoryRoute._(
        decision: MemoryRouteDecision.search,
        confidence: 1,
        intent: 'tool_search',
        targets: [target],
        scope: MemoryRouteScope.visible,
        queries: [query.trim()],
        reason: 'explicit_tool_query',
      );

  factory MemoryRoute._fallback(
    MemoryRouterFailure failure, [
    RouterOutputIssue? issue,
    String? diagnostic,
  ]) => MemoryRoute._(
    diagnostic: diagnostic,
    outputIssue: issue,
    decision: MemoryRouteDecision.skip,
    confidence: 0,
    intent: '',
    targets: const [],
    scope: MemoryRouteScope.none,
    queries: const [],
    reason: failure.name,
    failure: failure,
  );

  static MemoryRoute parse(String response, Set<MemoryRouteTarget> allowed) {
    const fields = {
      'decision',
      'confidence',
      'intent',
      'targets',
      'scope',
      'queries',
      'reason',
    };
    Never invalid(RouterOutputIssue issue) =>
        throw _RouteFormatException(issue);
    if (response.length > 8192) invalid(RouterOutputIssue.tooLong);
    final text = response.trim();
    if (text.isEmpty) invalid(RouterOutputIssue.empty);
    // Only unwrap a single whole fenced document. Never extract JSON from prose.
    final fence = RegExp(
      r'^```(?:json)?\s*([\s\S]*?)\s*```$',
      caseSensitive: false,
    ).firstMatch(text);
    final Object? raw;
    try {
      raw = jsonDecode(fence?.group(1) ?? text);
    } on FormatException {
      invalid(RouterOutputIssue.invalidJson);
    }
    if (raw is! Map<String, dynamic>) invalid(RouterOutputIssue.notObject);
    if (!fields.every(raw.containsKey)) invalid(RouterOutputIssue.missingField);
    if (!raw.keys.every(fields.contains)) invalid(RouterOutputIssue.extraField);
    String readText(Object? value, int limit, RouterOutputIssue issue) {
      if (value is! String || value.trim().isEmpty || value.length > limit) {
        invalid(issue);
      }
      return value.trim();
    }

    String normalize(Object? value) =>
        value is String ? value.trim().toLowerCase() : '';
    final decisionName = normalize(raw['decision']);
    final decision = MemoryRouteDecision.values
        .where((v) => v.name == decisionName)
        .firstOrNull;
    if (decision == null) invalid(RouterOutputIssue.decision);
    final scopeName = normalize(raw['scope']);
    final scope = MemoryRouteScope.values
        .where((v) => v.name == scopeName)
        .firstOrNull;
    if (scope == null) invalid(RouterOutputIssue.scope);
    final value = raw['confidence'];
    final score = value is num
        ? value.toDouble()
        : value is String
        ? double.tryParse(value)
        : null;
    if (score == null || !score.isFinite || score < 0 || score > 1) {
      invalid(RouterOutputIssue.confidence);
    }
    final rawTargets = raw['targets'];
    if (rawTargets is! List ||
        rawTargets.length > MemoryRouteTarget.values.length) {
      invalid(RouterOutputIssue.targets);
    }
    final targets = <MemoryRouteTarget>{};
    for (final name in rawTargets) {
      final target = MemoryRouteTarget.values
          .where((v) => v.wireName == normalize(name))
          .firstOrNull;
      if (target == null || !targets.add(target)) {
        invalid(RouterOutputIssue.targets);
      }
      if (!allowed.contains(target)) invalid(RouterOutputIssue.forbiddenTarget);
    }
    final rawQueries = raw['queries'];
    if (rawQueries is! List || rawQueries.length > 4) {
      invalid(RouterOutputIssue.queries);
    }
    final queries = rawQueries
        .map((q) => readText(q, 240, RouterOutputIssue.queries))
        .toSet();
    final empty = targets.isEmpty && queries.isEmpty;
    if (empty != (scope == MemoryRouteScope.none) ||
        targets.isEmpty != queries.isEmpty ||
        (decision == MemoryRouteDecision.skip && !empty) ||
        ((decision == MemoryRouteDecision.light ||
                decision == MemoryRouteDecision.search) &&
            empty) ||
        (scope == MemoryRouteScope.project &&
            (targets.length != 1 ||
                !targets.contains(MemoryRouteTarget.projectMemory)))) {
      invalid(RouterOutputIssue.inconsistentPlan);
    }
    return MemoryRoute._(
      decision: decision,
      confidence: score,
      intent: readText(raw['intent'], 160, RouterOutputIssue.intent),
      targets: List.unmodifiable(targets),
      scope: scope,
      queries: List.unmodifiable(queries),
      reason: readText(raw['reason'], 240, RouterOutputIssue.reason),
    );
  }
}

/// Makes one model decision. The caller supplies already-authorized targets
/// and the recent, selected text history preceding the current user message.
final class MemoryRouter {
  const MemoryRouter({
    this.model,
    this.instructions = MemoryPrompts.routerEn,
    this.timeout = const Duration(seconds: 15),
  });

  final MemoryRouterModel? model;
  final Duration timeout;

  final String instructions;

  static const _outputFormat = '''
Return one JSON object with exactly these keys:
decision (SKIP, LIGHT, SEARCH, UNCERTAIN), confidence (number from 0 to 1),
intent (max 160 characters), targets (array drawn from allowedTargets),
scope (none, visible, project), queries (up to four distinct search strings,
max 240 characters each), reason (max 240 characters).
Use targeted queries retaining names, dates and constraints from the context.
Do not put database IDs or filter syntax into scope. Use project only when
project_memory is the sole target. SKIP requires scope none and empty targets
and queries. LIGHT and SEARCH require targets and queries. UNCERTAIN can
either have an empty plan with scope none or a limited lookup plan.
Output raw JSON only. No Markdown, commentary, nulls or extra keys.
Use nonempty intent and reason in the user's language. Use visible for
non-project searches. Examples of shape only; obey the actual allowedTargets:
{"decision":"SKIP","confidence":1,"intent":"Explain","targets":[],"scope":"none","queries":[],"reason":"General knowledge"}
{"decision":"LIGHT","confidence":0.8,"intent":"Personalize","targets":["global_memory"],"scope":"visible","queries":["food preferences"],"reason":"Optional preferences"}
{"decision":"SEARCH","confidence":0.95,"intent":"Recall","targets":["global_memory","conversation_history"],"scope":"visible","queries":["previous build fix"],"reason":"Missing prior decision"}
{"decision":"UNCERTAIN","confidence":0.3,"intent":"Resolve reference","targets":[],"scope":"none","queries":[],"reason":"Topic unclear"}
''';

  Future<MemoryRoute> route({
    required String currentMessage,
    required Set<MemoryRouteTarget> allowedTargets,
    List<MemoryRouterMessage> recentMessages = const [],
    String? taskContext,
    String? projectContext,
    String? injectedMemorySummary,
    bool completeInjectedMemory = false,
  }) async {
    if (currentMessage.trim().isEmpty || allowedTargets.isEmpty) {
      return const MemoryRoute._(
        decision: MemoryRouteDecision.skip,
        confidence: 1,
        intent: 'No searchable input or authorized targets',
        targets: [],
        scope: MemoryRouteScope.none,
        queries: [],
        reason: 'No lookup needed',
      );
    }
    final call = model;
    if (call == null) {
      return MemoryRoute._fallback(MemoryRouterFailure.unconfigured);
    }
    final targets = Set<MemoryRouteTarget>.of(allowedTargets);
    final input = jsonEncode({
      'currentMessage': _clip(currentMessage, 1200),
      'recentTurns': _recentTurns(recentMessages),
      if (taskContext != null) 'taskContext': _clip(taskContext, 240),
      if (projectContext != null) 'projectContext': _clip(projectContext, 240),
      if (injectedMemorySummary != null)
        'injectedMemorySummary': completeInjectedMemory
            ? injectedMemorySummary
            : _clip(injectedMemorySummary, 320),
      'allowedTargets': [for (final target in targets) target.wireName],
    });
    final String response;
    try {
      response = await call(
        '$instructions\n\n$_outputFormat',
        input,
        timeout,
      ).timeout(timeout + const Duration(seconds: 1));
    } on RequestTimeoutException {
      return MemoryRoute._fallback(
        MemoryRouterFailure.timeout,
        null,
        'Router · timeout (${timeout.inMilliseconds} ms)',
      );
    } on TimeoutException {
      return MemoryRoute._fallback(
        MemoryRouterFailure.timeout,
        null,
        'Router · timeout (${timeout.inMilliseconds} ms)',
      );
    } catch (error) {
      return MemoryRoute._fallback(
        MemoryRouterFailure.requestFailed,
        null,
        'Router · ${recallFailure(error)}',
      );
    }
    try {
      return MemoryRoute.parse(response, targets);
    } on _RouteFormatException catch (error) {
      return MemoryRoute._fallback(
        MemoryRouterFailure.invalidOutput,
        error.issue,
      );
    }
  }

  static List<List<Map<String, String>>> _recentTurns(
    List<MemoryRouterMessage> messages,
  ) {
    const budget = 1600;
    var left = budget;
    final reversedTurns = <List<Map<String, String>>>[];
    var pending = <Map<String, String>>[];
    for (final message in messages.reversed) {
      if (message.role != 'user' && message.role != 'assistant') continue;
      if (left <= 20 || reversedTurns.length == 8) break;
      final text = _clip(message.text, (left - 12).clamp(0, 360).toInt());
      if (text.isNotEmpty) {
        pending.add({'role': message.role, 'text': text});
        left -= estimateTokens(text) + 12;
      }
      if (message.role == 'user' && pending.isNotEmpty) {
        reversedTurns.add(pending.reversed.toList());
        pending = [];
      }
    }
    if (pending.isNotEmpty && reversedTurns.length < 8) {
      reversedTurns.add(pending.reversed.toList());
    }
    return reversedTurns.reversed.toList();
  }

  static String _clip(String value, int budget) {
    // Bound the amount of text tokenized, including unusually long turns.
    final text = String.fromCharCodes(value.runes.take(budget * 8)).trim();
    if (estimateTokens(text) <= budget) return text;
    final runes = text.runes.toList();
    var low = 0;
    var high = runes.length;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (estimateTokens(String.fromCharCodes(runes.take(mid))) <= budget) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return String.fromCharCodes(runes.take(low)).trimRight();
  }
}
