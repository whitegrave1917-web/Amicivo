import 'package:flutter/material.dart';

import '../../../core/services/memory/memory_lifecycle_logs.dart';
import '../../../l10n/app_localizations.dart';
import '../../home/services/memory_recall_logs.dart';
import 'memory_observability_data.dart';

Future<void> openMemoryTimeline(BuildContext context, String memoryId) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => MemoryTimelinePage(memoryId: memoryId)),
    );

class MemoryTimelinePage extends StatefulWidget {
  const MemoryTimelinePage({
    super.key,
    required this.memoryId,
    this.lifecycle,
    this.recall,
  });

  final String memoryId;
  final MemoryLifecycleLogs? lifecycle;
  final MemoryRecallLogs? recall;

  @override
  State<MemoryTimelinePage> createState() => _MemoryTimelinePageState();
}

class _MemoryTimelinePageState extends State<MemoryTimelinePage> {
  late var _events = _load();
  MemoryLogArea? _area;

  Future<({List<MemoryTimelineEvent> events, bool incomplete})> _load() async {
    Future<List<RecallLogRow>?> read(Future<List<RecallLogRow>> rows) async {
      try {
        return await rows;
      } catch (_) {
        return null;
      }
    }

    final [lifecycle, recall] = await Future.wait([
      read((widget.lifecycle ?? MemoryLifecycleLogs.instance).read()),
      read((widget.recall ?? MemoryRecallLogs.instance).read()),
    ]);
    return (
      events: memoryTimeline(
        memoryId: widget.memoryId,
        lifecycle: lifecycle ?? const [],
        recall: recall ?? const [],
      ),
      incomplete: lifecycle == null || recall == null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.memoryTimelineTitle),
        actions: [
          IconButton(
            tooltip: l10n.memoryRecallRefresh,
            icon: const Icon(Icons.refresh),
            onPressed: () => setState(() => _events = _load()),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            child: SelectableText(
              widget.memoryId,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final area in [null, ...MemoryLogArea.values])
                  ChoiceChip(
                    label: Text(
                      area == null
                          ? l10n.memoryRecallAll
                          : memoryAreaLabel(l10n, area),
                    ),
                    selected: _area == area,
                    onSelected: (_) => setState(() => _area = area),
                  ),
              ],
            ),
          ),
          const Divider(),
          Expanded(
            child: FutureBuilder(
              future: _events,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                final data = snapshot.data;
                if (data == null) {
                  return Center(child: Text(l10n.memoryLifecycleLogError));
                }
                final events = data.events
                    .where((event) => _area == null || event.area == _area)
                    .toList();
                return Column(
                  children: [
                    if (data.incomplete)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(l10n.memoryLifecycleLogError),
                      ),
                    Expanded(
                      child: events.isEmpty
                          ? Center(child: Text(l10n.memoryRecallNoData))
                          : ListView.separated(
                              padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                              itemCount: events.length,
                              separatorBuilder: (_, _) =>
                                  const Divider(height: 1),
                              itemBuilder: (context, index) =>
                                  _TimelineTile(event: events[index]),
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _TimelineTile extends StatelessWidget {
  const _TimelineTile({required this.event});
  final MemoryTimelineEvent event;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final time = event.time.toLocal();
    final format = MaterialLocalizations.of(context);
    final date =
        '${format.formatShortDate(time)} '
        '${format.formatTimeOfDay(TimeOfDay.fromDateTime(time))}';
    final detail = event.details;
    return ExpansionTile(
      leading: Icon(switch (event.area) {
        MemoryLogArea.recall => Icons.search,
        MemoryLogArea.pipeline => Icons.account_tree_outlined,
        MemoryLogArea.write => Icons.edit_note,
        MemoryLogArea.embeddingIndex => Icons.storage_outlined,
      }),
      title: Text(memoryEventLabel(l10n, event.action)),
      subtitle: Text(
        [
          memoryAreaLabel(l10n, event.area),
          if (detail['step'] case final String step)
            memoryStageLabel(l10n, step),
          date,
        ].join(' · '),
      ),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final MapEntry(:key, :value) in detail.entries)
          if (value != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: SelectableText('$key · $value'),
            ),
      ],
    );
  }
}

String memoryAreaLabel(AppLocalizations l10n, MemoryLogArea area) =>
    switch (area) {
      MemoryLogArea.recall => l10n.memoryRecallCard,
      MemoryLogArea.pipeline => l10n.memoryLifecyclePipeline,
      MemoryLogArea.write => l10n.memoryLifecycleWrites,
      MemoryLogArea.embeddingIndex => l10n.memoryLifecycleIndex,
    };

String memoryStageLabel(AppLocalizations l10n, String stage) => switch (stage) {
  'gatekeeper' => l10n.memoryTraceStepGatekeeper,
  'extract' => l10n.memoryTraceStepExtract,
  'smartAdd' => l10n.memoryTraceStepSmartAdd,
  'profileDistiller' => l10n.memoryTraceStepDistiller,
  'conversationSummary' => l10n.memoryTraceStepSummary,
  'chatSearch' => l10n.memoryTraceStepChatSearch,
  'memoryTool' => l10n.memoryTraceStepTool,
  _ => stage,
};

String memoryEventLabel(AppLocalizations l10n, String event) => switch (event) {
  'created' || 'memoryCreated' => l10n.memoryTraceMutationCreated,
  'memoryMerged' => l10n.memoryTraceMutationMerged,
  'contentUpdated' || 'memoryEdited' => l10n.memoryTraceMutationEdited,
  'archived' || 'memoryArchived' => l10n.memoryTraceMutationArchived,
  'linked' || 'memoryLinked' => l10n.memoryTraceMutationLinked,
  'profileWritten' => l10n.memoryTraceMutationProfileWritten,
  'profileCleared' => l10n.memoryTraceMutationProfileCleared,
  'importanceChanged' => l10n.memoryLifecycleImportanceChanged,
  'typeUpdated' => l10n.memoryLifecycleTypeChanged,
  'scopeUpdated' => l10n.memoryEntryActionSwitchScope,
  'restored' => l10n.memoryLifecycleRestored,
  'deleted' || 'orphanDeleted' => l10n.memoryLifecycleDeleted,
  'assembled' => l10n.memoryRecallAssembled,
  'notApplied' => l10n.memoryRecallNotApplied,
  'duplicate' => l10n.memoryRecallDuplicate,
  'snapshot' => l10n.memoryRecallSnapshot,
  'outsideBudget' => l10n.memoryRecallBudget,
  'batchFinished' => l10n.memoryLifecycleBatches,
  'indexed' => l10n.memoryLifecycleIndexed,
  'retryScheduled' => l10n.memoryLifecycleRetry,
  'staleResult' => l10n.memoryLifecycleStale,
  'cacheRejected' => l10n.memoryLifecycleCacheRejected,
  'fingerprintInvalidated' => l10n.memoryLifecycleInvalidated,
  'cachePruned' => l10n.memoryLifecyclePruned,
  'dimensionMismatch' => l10n.memoryEmbeddingMismatch,
  'indexPaused' => l10n.memoryLifecycleIndexPaused,
  'probeSucceeded' => l10n.memoryLifecycleProbeSucceeded,
  'probeRetryScheduled' => l10n.memoryEmbeddingProbeFailed,
  'refreshFailed' => l10n.memoryLifecycleRefreshFailed,
  _ => event,
};
