part of 'digest_synthesis.dart';

class DigestOptions {
  const DigestOptions({
    this.inject = true,
    this.automatic = true,
    this.hours = 2,
    this.limit = 1000,
  });
  final bool inject, automatic;
  final int hours, limit;
  factory DigestOptions._read(_Json state) => DigestOptions(
    inject: state['inject'] != false,
    automatic: state['automatic'] != false,
    hours: (state['hours'] as int? ?? 2).clamp(1, 24),
    limit: (state['limit'] as int? ?? 1000).clamp(200, 1000),
  );
}

typedef DigestOverview = ({
  DigestOptions options,
  DigestSnapshot current,
  DigestSnapshot? prior,
  DateTime? saved,
  List<Map<String, dynamic>> logs,
});

extension DigestControls on DigestSynthesis {
  Future<DigestOverview> overview() async {
    final state = _decode(await reader.db.readDigestState(_scope));
    final prior = state['prior'];
    final logs = await reader.db.readDigestState('events.$_scope');
    return (
      options: DigestOptions._read(state),
      current: await _snapshot(state),
      prior: prior is _Json ? await _snapshot(prior) : null,
      saved: DateTime.tryParse(state['savedAt'] ?? '')?.toLocal(),
      logs: logs == null
          ? <Map<String, dynamic>>[]
          : (jsonDecode(logs) as List).cast<Map<String, dynamic>>(),
    );
  }

  Future<void> _event(
    String action, {
    int? elapsed,
    int? count,
    String? error,
    DigestResearch? research,
  }) async {
    try {
      final key = 'events.$_scope';
      final raw = await reader.db.readDigestState(key);
      final rows = raw == null ? [] : jsonDecode(raw) as List;
      final event = {
        'action': action,
        'time': DateTime.now().toUtc().toIso8601String(),
        if (elapsed != null) 'ms': elapsed,
        if (error != null) 'error': error,
        if (count != null) 'count': count,
        if (research != null) ...{
          'messages': research.batch.lines.length,
          'tools': research.tools.length,
          'rounds': research.rounds,
          'findings': research.findings.length,
        },
      };
      await reader.db.publishDigestState(
        key,
        expected: raw,
        value: jsonEncode([event, ...rows.take(49)]),
        validate: () async {},
      );
    } catch (_) {
      /* Observability never decides whether the note succeeded. */
    }
  }

  Future<void> clearLogs() async {
    final key = 'events.$_scope';
    final raw = await reader.db.readDigestState(key);
    if (!await reader.db.publishDigestState(
      key,
      expected: raw,
      value: '[]',
      validate: () async {},
    )) {
      throw DigestFailure.stale;
    }
  }

  Future<void> _change(
    int expected,
    String action,
    Future<void> Function(_Json) transform,
  ) async {
    _authorized();
    final raw = await reader.db.readDigestState(_scope);
    final state = _decode(raw);
    if (state['revision'] != expected) throw DigestFailure.stale;
    await transform(state);
    state['revision'] = expected + 1;
    if (action != 'settings') {
      state['savedAt'] = DateTime.now().toUtc().toIso8601String();
    }
    final ok = await reader.db.publishDigestState(
      _scope,
      expected: raw,
      value: jsonEncode(state),
      validate: () async {
        _authorized();
      },
    );
    if (!ok) throw DigestFailure.stale;
    if (action != 'settings') {
      await _event(action, count: (state['items'] as List).length);
    }
  }

  Future<void> configure(
    int revision, {
    bool? automatic,
    bool? inject,
    int? hours,
    int? limit,
  }) => _change(revision, 'settings', (state) async {
    if (automatic != null) state['automatic'] = automatic;
    if (inject != null) state['inject'] = inject;
    if (hours != null) state['hours'] = hours.clamp(1, 24);
    if (limit != null) state['limit'] = limit.clamp(200, 1000);
  });

  static _Json _prior(_Json state) => {
    for (final k in ['items', 'positions', 'revision', 'savedAt']) k: state[k],
  };

  Future<void> editNote(int revision, String value) =>
      _change(revision, 'edit', (state) async {
        final old = await _snapshot(state);
        final lines = value
            .split('\n')
            .map((s) => s.trim().replaceFirst(RegExp(r'^[-•*]\s+'), ''))
            .where((s) => s.isNotEmpty)
            .toSet();
        if (lines.isEmpty || lines.length > 16) throw DigestFailure.invalid;
        final items = <_Json>[
          for (final line in lines)
            old._items.where((e) => e['text'] == line).firstOrNull ??
                {
                  'text': line,
                  'sources': [
                    {'role': 'manual', 'id': _hash(line)},
                  ],
                },
        ];
        if (DigestSnapshot._render(items).runes.length > 1000) {
          throw DigestFailure.limit;
        }
        state['prior'] = _prior(state);
        state['items'] = items;
      });

  Future<void> restore(int revision) =>
      _change(revision, 'restore', (state) async {
        final prior = state['prior'];
        if (prior is! _Json) throw DigestFailure.invalid;
        final safe = await _snapshot(prior);
        state['prior'] = _prior(state);
        state['items'] = safe._items;
        state['positions'] = safe._positions;
      });

  Future<void> clear(int revision) => _change(revision, 'clear', (state) async {
    state.remove('prior');
    state['items'] = [];
    // Keep consumed positions so idle processing cannot resurrect the note.
    state['epoch'] = (state['epoch'] ?? 0) + 1;
  });
}
