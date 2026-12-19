import '../../../core/services/memory/memory_retriever.dart';
import 'memory_recall_logs.dart';

typedef RecallChannelStats = ({int executed, int rawHits, int selected});

class MemoryRecallStats {
  MemoryRecallStats._();

  int total = 0;
  int failed = 0;
  int degraded = 0;
  int candidates = 0;
  int selectedMemories = 0;
  int selectedHistory = 0;
  int assembled = 0;
  int _retrievalTime = 0;
  int _timed = 0;
  int _tokens = 0;
  final decisions = <String, int>{};
  final channels = <MemoryLookupChannel, RecallChannelStats>{};

  double? get averageRetrievalMs =>
      _timed == 0 ? null : _retrievalTime / _timed;
  double? get averageInjectedTokens => total == 0 ? null : _tokens / total;

  factory MemoryRecallStats.fromRows(
    Iterable<RecallLogRow> rows, {
    required DateTime now,
    required Duration window,
  }) {
    final stats = MemoryRecallStats._();
    final cutoff = now.subtract(window);
    for (final row in rows) {
      final time = DateTime.tryParse(row['time']?.toString() ?? '');
      if (time == null || time.isBefore(cutoff) || time.isAfter(now)) continue;
      stats.total++;
      if (row['decision'] case final String decision) {
        stats.decisions.update(decision, (n) => n + 1, ifAbsent: () => 1);
      }
      if (row['degraded'] == true) {
        stats.degraded++;
      } else if (row['status'] == 'ERROR') {
        stats.failed++;
      }
      stats.candidates += _count(row['uniqueCandidates']);
      stats.selectedMemories += _count(row['selectedMemories']);
      stats.selectedHistory += _count(row['selectedHistory']);
      stats.assembled += _count(row['assembledCount']);
      stats._tokens += _count(row['injectedTokens']);
      final counts = row['counts'];
      var ran = false;
      if (counts is Map) {
        for (final channel in MemoryLookupChannel.values) {
          final values = counts[channel.name];
          if (values is! List || values.length != 3) continue;
          final executed = _count(values[0]);
          if (executed == 0) continue;
          ran = true;
          final accumulated = stats.channels[channel];
          stats.channels[channel] = (
            executed: (accumulated?.executed ?? 0) + executed,
            rawHits: (accumulated?.rawHits ?? 0) + _count(values[1]),
            selected: (accumulated?.selected ?? 0) + _count(values[2]),
          );
        }
      }
      if (row['retrievalMs'] case final int duration when ran) {
        stats._timed++;
        stats._retrievalTime += duration;
      }
    }
    return stats;
  }

  static int _count(Object? value) => value is int && value >= 0 ? value : 0;
}
