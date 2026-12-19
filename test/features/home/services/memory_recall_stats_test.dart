import 'package:Cuplivo/core/services/memory/memory_retriever.dart';
import 'package:Cuplivo/features/home/services/memory_recall_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'window metrics separate channel hits from unique and assembled counts',
    () {
      final now = DateTime.utc(2026, 12, 1, 12);
      Map<String, dynamic> row(
        int hours, {
        String status = 'SEARCH',
        bool degraded = false,
      }) => {
        'time': now.subtract(Duration(hours: hours)).toIso8601String(),
        'decision': status == 'SKIP' ? 'skip' : 'search',
        'status': status,
        'degraded': degraded,
        if (status != 'SKIP') ...{
          'retrievalMs': 20,
          'injectedTokens': 16,
          'uniqueCandidates': 2,
          'selectedMemories': 1,
          'selectedHistory': 1,
          'assembledCount': 1,
          'counts': {
            'memoryKeyword': [1, 2, 1],
            'embedding': [1, 1, 1],
            'historyFts': [1, 1, 1],
          },
        },
      };
      final rows = [
        row(1),
        row(12, status: 'SKIP'),
        row(100, status: 'ERROR', degraded: true),
        row(400, status: 'ERROR'),
        row(900),
        row(-1),
      ];
      final day = MemoryRecallStats.fromRows(
        rows,
        now: now,
        window: const Duration(hours: 24),
      );
      expect(day.total, 2);
      expect(day.candidates, 2);
      expect(
        day.channels.values.fold(
          0,
          (total, channel) => total + channel.rawHits,
        ),
        4,
      );
      expect(day.channels[MemoryLookupChannel.embedding], (
        executed: 1,
        rawHits: 1,
        selected: 1,
      ));
      expect(day.selectedMemories, 1);
      expect(day.selectedHistory, 1);
      expect(day.assembled, 1);
      expect(day.averageRetrievalMs, 20);
      expect(day.averageInjectedTokens, 8);
      expect(day.decisions, {'search': 1, 'skip': 1});
      final week = MemoryRecallStats.fromRows(
        rows,
        now: now,
        window: const Duration(days: 7),
      );
      expect(week.total, 3);
      expect(week.degraded, 1);
      final month = MemoryRecallStats.fromRows(
        rows,
        now: now,
        window: const Duration(days: 30),
      );
      expect(month.total, 4);
      expect(month.failed, 1);
    },
  );

  test('no recorded data leaves averages and channels absent', () {
    final empty = MemoryRecallStats.fromRows(
      [],
      now: DateTime.utc(2026, 12, 1),
      window: const Duration(hours: 24),
    );
    expect(empty.total, 0);
    expect(empty.averageInjectedTokens, isNull);
    expect(empty.averageRetrievalMs, isNull);
    expect(empty.channels, isEmpty);
  });
}
