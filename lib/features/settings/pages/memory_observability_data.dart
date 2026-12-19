enum MemoryLogArea { recall, pipeline, write, embeddingIndex }

typedef MemoryTimelineEvent = ({
  DateTime time,
  MemoryLogArea area,
  String action,
  Map<String, dynamic> details,
});

Iterable<Map<String, dynamic>> _objects(Object? value) =>
    value is List ? value.whereType<Map<String, dynamic>>() : const [];

Iterable<MemoryTimelineEvent> _eventsFor(
  Map<String, dynamic> row,
  String memoryId,
  DateTime time,
) sync* {
  switch (row['category']) {
    case 'write'
        when row['memoryId'] == memoryId || row['relatedMemoryId'] == memoryId:
      if (row['event'] case final String action) {
        yield (
          time: time,
          area: MemoryLogArea.write,
          action: action,
          details: row,
        );
      }
    case 'pipeline':
      for (final step in _objects(row['steps'])) {
        for (final change in _objects(step['mutations'])) {
          if (change['memoryId'] != memoryId) continue;
          if (change['action'] case final String action) {
            yield (
              time: time,
              area: MemoryLogArea.pipeline,
              action: action,
              details: {
                'traceId': row['traceId'],
                'conversationId': row['conversationId'],
                'step': step['kind'],
                'status': step['status'],
                'durationMs': step['durationMs'],
                'trigger': row['trigger'],
                'errorCode': step['errorCode'],
              },
            );
          }
        }
      }
    case 'embeddingIndex':
      final action = row['event'];
      if (action is! String) return;
      final details = {
        'batchId': row['batchId'],
        'modelFingerprint': row['modelFingerprint'],
        'dimensions': row['dimensions'],
        'expected': row['expected'],
        'actual': row['actual'],
        'durationMs': row['durationMs'],
      };
      if (row['memoryIds'] case final List ids when ids.contains(memoryId)) {
        yield (
          time: time,
          area: MemoryLogArea.embeddingIndex,
          action: action,
          details: details,
        );
      }
      for (final entry in _objects(row['entries'])) {
        if (entry['memoryId'] == memoryId) {
          yield (
            time: time,
            area: MemoryLogArea.embeddingIndex,
            action: entry['status'] is String
                ? entry['status'] as String
                : action,
            details: {...details, ...entry},
          );
        }
      }
  }
}

List<MemoryTimelineEvent> memoryTimeline({
  required String memoryId,
  required Iterable<Map<String, dynamic>> lifecycle,
  required Iterable<Map<String, dynamic>> recall,
}) {
  final events = <MemoryTimelineEvent>[];
  for (final row in lifecycle) {
    final time = _time(row);
    if (time != null) events.addAll(_eventsFor(row, memoryId, time));
  }
  for (final row in recall) {
    final time = _time(row);
    if (time == null) continue;
    for (final source in _objects(row['sources'])) {
      if (source['target'] != 'global_memory' || source['id'] != memoryId) {
        continue;
      }
      if (source['outcome'] case final String action) {
        events.add((
          time: time,
          area: MemoryLogArea.recall,
          action: action,
          details: {
            'conversationId': row['conversationId'],
            'replyId': row['replyId'],
            'runId': row['runId'],
            'channels': source['channels'],
            'keywordCoverage': source['keywordCoverage'],
            'semanticScore': source['semanticScore'],
          },
        ));
      }
    }
  }
  return events..sort((a, b) => b.time.compareTo(a.time));
}

DateTime? _time(Map<String, dynamic> row) => switch (row['time']) {
  final String value => DateTime.tryParse(value),
  _ => null,
};

class MemoryLifecycleStats {
  MemoryLifecycleStats._();

  int pipelineRuns = 0;
  int pipelineFailures = 0;
  int indexEvents = 0;
  int _pipelineTime = 0;
  int _timedPipelineRuns = 0;
  final stages = <String, Map<String, int>>{};
  final writes = <String, int>{};
  final index = <String, int>{};

  double? get averagePipelineMs =>
      _timedPipelineRuns == 0 ? null : _pipelineTime / _timedPipelineRuns;

  factory MemoryLifecycleStats.fromRows(
    Iterable<Map<String, dynamic>> rows, {
    required DateTime now,
    required Duration window,
  }) {
    final stats = MemoryLifecycleStats._();
    final cutoff = now.subtract(window);
    for (final row in rows) {
      final time = _time(row);
      if (time == null || time.isBefore(cutoff) || time.isAfter(now)) continue;
      final event = row['event'];
      if (event is! String) continue;
      switch (row['category']) {
        case 'pipeline' when event == 'runFinished':
          stats.pipelineRuns++;
          if (row['durationMs'] case final int ms when ms >= 0) {
            stats._pipelineTime += ms;
            stats._timedPipelineRuns++;
          }
          var failed = row['failed'] == true;
          for (final step in _objects(row['steps'])) {
            final kind = step['kind'];
            final status = step['status'];
            if (kind is! String || status is! String) continue;
            failed |= status == 'failed';
            _add(stats.stages.putIfAbsent(kind, () => {}), status);
          }
          if (failed) stats.pipelineFailures++;
        case 'write':
          _add(stats.writes, event);
        case 'embeddingIndex':
          stats.indexEvents++;
          switch (event) {
            case 'batchFinished':
              _add(stats.index, event);
              for (final entry in _objects(row['entries'])) {
                if (entry['status'] case final String status) {
                  _add(stats.index, status);
                }
              }
            case 'fingerprintInvalidated':
              _add(stats.index, event, _objects(row['entries']).length);
            case 'cachePruned':
              if (row['memoryIds'] case final List ids) {
                _add(stats.index, event, ids.whereType<String>().length);
              }
            default:
              _add(stats.index, event);
          }
      }
    }
    return stats;
  }

  static void _add(Map<String, int> counts, String key, [int count = 1]) =>
      counts.update(key, (n) => n + count, ifAbsent: () => count);
}
