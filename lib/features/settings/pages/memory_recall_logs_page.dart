import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/providers/settings_provider.dart';
import '../../../core/services/chat/chat_service.dart';
import '../../../core/services/memory/memory_router.dart';
import '../../../l10n/app_localizations.dart';
import '../../chat/widgets/chat_memory_recall_card.dart';
import '../../home/services/chat_memory_recall.dart';
import '../../home/services/memory_recall_logs.dart';
import 'memory_timeline_page.dart';

class MemoryRecallLogsPage extends StatefulWidget {
  const MemoryRecallLogsPage({super.key});

  @override
  State<MemoryRecallLogsPage> createState() => _MemoryRecallLogsPageState();
}

class _MemoryRecallLogsPageState extends State<MemoryRecallLogsPage> {
  late Future<List<RecallLogRow>> _rows = MemoryRecallLogs.instance.read();
  String? _status;

  void _reload() => setState(() => _rows = MemoryRecallLogs.instance.read());

  Future<void> _clear() async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.memoryRecallClear),
        content: Text(l10n.memoryRecallClearConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.homePageCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.memoryRecallClear),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await MemoryRecallLogs.instance.clear();
      ChatRecallTraces.instance.clear();
      if (mounted) _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.memoryRecallLogError)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final detailed = context.select(
      (SettingsProvider settings) => settings.memoryRecallDetailed,
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.memoryRecallLogs),
        actions: [
          IconButton(
            tooltip: l10n.memoryRecallRefresh,
            onPressed: _reload,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: l10n.memoryRecallClear,
            onPressed: _clear,
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
      body: Column(
        children: [
          SwitchListTile(
            title: Text(l10n.memoryRecallDetailed),
            subtitle: Text(l10n.memoryRecallPrivacy),
            value: detailed,
            onChanged: (value) =>
                context.read<SettingsProvider>().setMemoryRecallDetailed(value),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              children: [
                for (final status in [null, 'SKIP', 'LIGHT', 'SEARCH', 'ERROR'])
                  ChoiceChip(
                    label: Text(status ?? l10n.memoryRecallAll),
                    selected: _status == status,
                    onSelected: (_) => setState(() => _status = status),
                  ),
              ],
            ),
          ),
          Expanded(
            child: FutureBuilder(
              future: _rows,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return Center(child: Text(l10n.memoryRecallLogError));
                }
                final rows = (snapshot.data ?? const <RecallLogRow>[])
                    .where((row) => _status == null || row['status'] == _status)
                    .toList();
                if (rows.isEmpty) {
                  return Center(child: Text(l10n.memoryRecallNoData));
                }
                return ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    final time = DateTime.parse(
                      row['time'] as String,
                    ).toLocal();
                    final format = MaterialLocalizations.of(context);
                    return ListTile(
                      title: Text(
                        '${row['status']} · ${format.formatShortDate(time)} ${format.formatTimeOfDay(TimeOfDay.fromDateTime(time))}',
                      ),
                      subtitle: Text(
                        '${row['decision']} · ${row['fast'] == true ? (l10n.localeName.startsWith('zh') ? '快速召回' : 'Quick') : 'Router ${row['routerMs']} ms'}'
                        '${row['retrievalMs'] == null ? '' : ' · ${l10n.memoryRecallQueries} ${row['retrievalMs']} ms'}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => _RecallLogDetail(row: row),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _RecallLogDetail extends StatelessWidget {
  const _RecallLogDetail({required this.row});
  final RecallLogRow row;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final chatId = row['conversationId'];
    final replyId = row['replyId'];
    final latest = chatId is String && replyId is String
        ? ChatRecallTraces.instance.lookup(chatId, replyId)
        : null;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.memoryRecallLogs)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '${row['status']} · ${row['fast'] == true ? (l10n.localeName.startsWith('zh') ? '快速召回' : 'Quick') : 'Router ${row['decision']} · ${row['routerMs']} ms'}',
          ),
          if (row['retrievalMs'] != null)
            Text('${l10n.memoryRecallQueries} · ${row['retrievalMs']} ms'),
          Text(
            '${l10n.memoryRecallAssembled} · ${row['injectedTokens']} tokens',
          ),
          Text(
            '${l10n.memoryRecallCandidates} ${row['uniqueCandidates'] ?? '—'} · '
            '${l10n.memoryRecallSelected} ${row['selectedMemories'] ?? '—'} / ${row['selectedHistory'] ?? '—'} · '
            '${l10n.memoryRecallAssembled} ${row['assembledCount'] ?? '—'}',
          ),
          if (row['counts'] case final Map counts)
            for (final (key, label) in [
              ('memoryKeyword', 'LIKE'),
              ('historyFts', 'FTS5'),
              ('embedding', 'Embedding'),
            ])
              if (counts[key] case final List values
                  when values.length == 3 && values.first != 0)
                Text(
                  '$label · ${l10n.memoryRecallExecutions} ${values[0]} · '
                  '${l10n.memoryRecallRawHits} ${values[1]} · '
                  '${l10n.memoryRecallSelected} ${values[2]}',
                ),
          for (final diagnostic
              in (row['diagnostics'] as List? ?? const []).whereType<String>())
            SelectableText(diagnostic),
          for (final scan
              in (row['vectorScans'] as List? ?? const [])
                  .whereType<RecallLogRow>())
            RecallSimilarityPanel(
              scan: scan,
              openSource: (id) =>
                  _openSource(context, {'id': id, 'target': 'global_memory'}),
            ),
          if (row['confidence'] != null)
            Text('${row['scope']} · ${row['confidence']} · ${row['targets']}'),
          if (RouterOutputIssue.values
                  .where((v) => v.name == row['routerIssue'])
                  .firstOrNull
              case final issue?)
            Text(routerIssueText(context, issue)),
          if ((row['errors'] as List?)?.isNotEmpty ?? false)
            Text(
              '${l10n.memoryRecallDegraded} · ${(row['errors'] as List).join(' · ')}',
            ),
          if (latest != null &&
              latest.generationRunId == row['runId'] &&
              chatId is String &&
              replyId is String)
            ChatMemoryRecallCard(conversationId: chatId, replyId: replyId),
          Text(
            l10n.memoryRecallCandidates,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          for (final source
              in (row['sources'] as List? ?? const [])
                  .whereType<RecallLogRow>())
            ListTile(
              title: Text(
                source['target'] == 'global_memory'
                    ? l10n.memoryRecallLongTerm
                    : l10n.memoryRecallHistory,
              ),
              subtitle: Text(
                [
                  source['id'],
                  if (source['conversationId'] != null)
                    source['conversationId'],
                  switch (source['outcome']) {
                    'assembled' => l10n.memoryRecallAssembled,
                    'notApplied' => l10n.memoryRecallNotApplied,
                    'duplicate' => l10n.memoryRecallDuplicate,
                    'snapshot' => l10n.memoryRecallSnapshot,
                    _ => l10n.memoryRecallBudget,
                  },
                  ...(source['channels'] as List? ?? const []),
                  if (source['keywordCoverage'] != null)
                    source['keywordCoverage'],
                  if (source['semanticScore'] case final num score)
                    'Embedding ${score.toStringAsFixed(3)}',
                ].join(' · '),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openSource(context, source),
            ),
        ],
      ),
    );
  }

  Future<void> _openSource(BuildContext context, RecallLogRow source) async {
    final l10n = AppLocalizations.of(context)!;
    final repository = context.read<ChatService>().chatRepositoryOrNull;
    String? text;
    try {
      if (repository != null) {
        text = await MemoryRecallLogs.currentSource(repository, source);
      }
    } catch (_) {
      // The source may be gone or the database unavailable.
    }
    if (!context.mounted) return;
    final showTimeline = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.memoryRecallCurrentSource),
        content: SingleChildScrollView(
          child: SelectableText(text ?? l10n.memoryRecallSourceUnavailable),
        ),
        actions: [
          if (source['target'] == 'global_memory' && source['id'] is String)
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.memoryTimelineTitle),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      ),
    );
    if (showTimeline == true && context.mounted) {
      await openMemoryTimeline(context, source['id'] as String);
    }
  }
}
