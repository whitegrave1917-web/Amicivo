import 'dart:async';
import 'dart:convert';

import '../api/request_timeout.dart';
import 'memory_prompts.dart';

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
  });

  final MemoryRouteDecision decision;
  final double confidence;
  final String intent;
  final List<MemoryRouteTarget> targets;
  final MemoryRouteScope scope;
  final List<String> queries;
  final String reason;
  final MemoryRouterFailure? failure;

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

  factory MemoryRoute._fallback(MemoryRouterFailure failure) => MemoryRoute._(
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
    Never invalid() => throw const FormatException('Invalid memory route');
    if (response.length > 8192) invalid();
    final raw = jsonDecode(response);
    if (raw is! Map<String, dynamic> ||
        raw.length != fields.length ||
        !raw.keys.every(fields.contains)) {
      invalid();
    }
    String readText(Object? value, int maxLength) {
      if (value is! String ||
          value.trim().isEmpty ||
          value.length > maxLength) {
        invalid();
      }
      return value.trim();
    }

    final decision = MemoryRouteDecision.values
        .where((value) => value.name.toUpperCase() == raw['decision'])
        .firstOrNull;
    final scope = MemoryRouteScope.values
        .where((value) => value.name == raw['scope'])
        .firstOrNull;
    final score = raw['confidence'];
    final rawTargets = raw['targets'];
    final rawQueries = raw['queries'];
    if (decision == null ||
        scope == null ||
        score is! num ||
        !score.isFinite ||
        score < 0 ||
        score > 1 ||
        rawTargets is! List ||
        rawTargets.length > MemoryRouteTarget.values.length ||
        rawQueries is! List ||
        rawQueries.length > 4) {
      invalid();
    }
    final targets = <MemoryRouteTarget>{};
    for (final name in rawTargets) {
      final target = allowed
          .where((value) => value.wireName == name)
          .firstOrNull;
      if (target == null || !targets.add(target)) invalid();
    }
    final queries = rawQueries.map((value) => readText(value, 240)).toList();
    if (queries.toSet().length != queries.length) invalid();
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
      invalid();
    }
    return MemoryRoute._(
      decision: decision,
      confidence: score.toDouble(),
      intent: readText(raw['intent'], 160),
      targets: List.unmodifiable(targets),
      scope: scope,
      queries: List.unmodifiable(queries),
      reason: readText(raw['reason'], 240),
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
      return MemoryRoute._fallback(MemoryRouterFailure.timeout);
    } on TimeoutException {
      return MemoryRoute._fallback(MemoryRouterFailure.timeout);
    } catch (_) {
      return MemoryRoute._fallback(MemoryRouterFailure.requestFailed);
    }
    try {
      return MemoryRoute.parse(response, targets);
    } on FormatException {
      return MemoryRoute._fallback(MemoryRouterFailure.invalidOutput);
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
