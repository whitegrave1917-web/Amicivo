import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/providers/settings_provider.dart';
import '../../../core/services/memory/memory_embedding_index_owner.dart';
import '../../../core/services/memory/memory_lifecycle_logs.dart';
import '../../../core/services/memory/memory_retriever.dart';
import '../../../l10n/app_localizations.dart';
import '../../home/services/memory_recall_logs.dart';
import '../../home/services/memory_recall_stats.dart';
import 'memory_observability_data.dart';
import 'memory_timeline_page.dart';

class MemoryRecallDashboardPage extends StatefulWidget {
  const MemoryRecallDashboardPage({super.key, this.recall, this.lifecycle});

  final MemoryRecallLogs? recall;
  final MemoryLifecycleLogs? lifecycle;

  @override
  State<MemoryRecallDashboardPage> createState() =>
      _MemoryRecallDashboardPageState();
}

class _MemoryRecallDashboardPageState extends State<MemoryRecallDashboardPage> {
  Duration _window = const Duration(hours: 24);
  MemoryLogArea _area = MemoryLogArea.recall;
  Future<List<RecallLogRow>>? _rows;
  Future<List<RecallLogRow>>? _lifecycle;
  Future<int?>? _pending;
  DateTime _asOf = DateTime.now();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pending ??= _readPending();
  }

  Future<int?> _readPending() async {
    try {
      final owner = context.read<MemoryEmbeddingIndexOwner?>();
      return await owner?.index?.pendingCount();
    } catch (_) {
      return null;
    }
  }

  void _refresh() => setState(() {
    _asOf = DateTime.now();
    _rows = null;
    _lifecycle = null;
    _pending = _readPending();
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final enabled = context.select(
      (SettingsProvider settings) => settings.memoryEmbedding?.enabled == true,
    );
    final windows = {
      const Duration(hours: 24): l10n.memoryRecallWindowDay,
      const Duration(days: 7): l10n.memoryRecallWindowWeek,
      const Duration(days: 30): l10n.memoryRecallWindowMonth,
    };
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.memoryRecallDashboard),
        actions: [
          IconButton(
            tooltip: l10n.memoryRecallRefresh,
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final entry in windows.entries)
                ChoiceChip(
                  label: Text(entry.value),
                  selected: entry.key == _window,
                  onSelected: (_) => setState(() => _window = entry.key),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final area in [
                MemoryLogArea.recall,
                MemoryLogArea.pipeline,
                MemoryLogArea.embeddingIndex,
              ])
                ChoiceChip(
                  label: Text(memoryAreaLabel(l10n, area)),
                  selected: _area == area,
                  onSelected: (_) => setState(() => _area = area),
                ),
            ],
          ),
          const Divider(),
          if (_area == MemoryLogArea.embeddingIndex)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.memoryRecallPending),
              trailing: !enabled
                  ? Text(l10n.memoryRecallIndexOff)
                  : FutureBuilder<int?>(
                      future: _pending,
                      builder: (context, snapshot) =>
                          snapshot.connectionState == ConnectionState.waiting
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(
                              snapshot.data?.toString() ??
                                  l10n.memoryRecallNoData,
                            ),
                    ),
            ),
          FutureBuilder<List<RecallLogRow>>(
            future: _area == MemoryLogArea.recall
                ? _rows ??= (widget.recall ?? MemoryRecallLogs.instance).read()
                : _lifecycle ??=
                      (widget.lifecycle ?? MemoryLifecycleLogs.instance).read(),
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              final rows = snapshot.data;
              if (rows == null) {
                return Text(
                  _area == MemoryLogArea.recall
                      ? l10n.memoryRecallLogError
                      : l10n.memoryLifecycleLogError,
                );
              }
              if (_area == MemoryLogArea.recall) {
                final stats = MemoryRecallStats.fromRows(
                  rows,
                  now: _asOf,
                  window: _window,
                );
                return stats.total == 0
                    ? Text(l10n.memoryRecallNoData)
                    : _RecallStatsContent(stats: stats);
              }
              return _LifecycleStatsContent(
                area: _area,
                stats: MemoryLifecycleStats.fromRows(
                  rows,
                  now: _asOf,
                  window: _window,
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _LifecycleStatsContent extends StatelessWidget {
  const _LifecycleStatsContent({required this.area, required this.stats});
  final MemoryLogArea area;
  final MemoryLifecycleStats stats;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final heading = Theme.of(context).textTheme.titleMedium;
    if (area == MemoryLogArea.embeddingIndex) {
      if (stats.indexEvents == 0) return Text(l10n.memoryRecallNoData);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final MapEntry(:key, :value) in stats.index.entries)
            _Metric(label: memoryEventLabel(l10n, key), value: '$value'),
        ],
      );
    }
    final stageLabels = {
      'success': l10n.memoryTraceStatusSuccess,
      'failed': l10n.memoryTraceStatusFailed,
      'skipped': l10n.memoryTraceStatusSkipped,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (stats.pipelineRuns == 0)
          Text(l10n.memoryRecallNoData)
        else ...[
          _Metric(
            label: l10n.memoryRecallExecutions,
            value: '${stats.pipelineRuns}',
          ),
          _Metric(
            label: l10n.memoryRecallFailed,
            value: '${stats.pipelineFailures}',
          ),
          if (stats.averagePipelineMs case final average?)
            _Metric(
              label: l10n.memoryLifecycleAveragePipeline,
              value: '${average.toStringAsFixed(1)} ms',
            ),
          for (final MapEntry(:key, :value) in stats.stages.entries)
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(memoryStageLabel(l10n, key)),
              subtitle: Text(
                [
                  for (final MapEntry(key: status, value: count)
                      in value.entries)
                    '${stageLabels[status] ?? status} $count',
                ].join(' · '),
              ),
            ),
        ],
        const Divider(),
        Text(l10n.memoryLifecycleWrites, style: heading),
        if (stats.writes.isEmpty) Text(l10n.memoryRecallNoData),
        for (final MapEntry(:key, :value) in stats.writes.entries)
          _Metric(label: memoryEventLabel(l10n, key), value: '$value'),
      ],
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => ListTile(
    dense: true,
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    trailing: Text(value),
  );
}

class _RecallStatsContent extends StatelessWidget {
  const _RecallStatsContent({required this.stats});
  final MemoryRecallStats stats;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final channels = {
      MemoryLookupChannel.memoryKeyword: 'LIKE',
      MemoryLookupChannel.historyFts: 'FTS5',
      MemoryLookupChannel.embedding: 'Embedding',
    };
    final metrics = {
      l10n.memoryRecallCandidates: '${stats.candidates}',
      '${l10n.memoryRecallSelected} · ${l10n.memoryRecallLongTerm}':
          '${stats.selectedMemories}',
      '${l10n.memoryRecallSelected} · ${l10n.memoryRecallHistory}':
          '${stats.selectedHistory}',
      l10n.memoryRecallAssembled: '${stats.assembled}',
      l10n.memoryRecallAverageRetrieve: stats.averageRetrievalMs == null
          ? l10n.memoryRecallNoData
          : '${stats.averageRetrievalMs!.toStringAsFixed(1)} ms',
      l10n.memoryRecallAverageTokens:
          stats.averageInjectedTokens?.toStringAsFixed(1) ??
          l10n.memoryRecallNoData,
      l10n.memoryRecallFailed: '${stats.failed}',
      l10n.memoryRecallFallbackCount: '${stats.degraded}',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.memoryRecallDecisions,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        for (final decision in ['skip', 'light', 'search', 'uncertain'])
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(decision.toUpperCase()),
            trailing: Text(
              '${stats.decisions[decision] ?? 0} · '
              '${((stats.decisions[decision] ?? 0) * 100 / stats.total).toStringAsFixed(1)}%',
            ),
          ),
        const Divider(),
        for (final entry in channels.entries)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(entry.value),
            subtitle: Text(switch (stats.channels[entry.key]) {
              final count? =>
                '${l10n.memoryRecallExecutions} ${count.executed} · '
                    '${l10n.memoryRecallRawHits} ${count.rawHits} · '
                    '${l10n.memoryRecallSelected} ${count.selected}',
              null => l10n.memoryRecallNoData,
            }),
          ),
        const Divider(),
        for (final entry in metrics.entries)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(entry.key),
            trailing: Text(entry.value),
          ),
      ],
    );
  }
}
