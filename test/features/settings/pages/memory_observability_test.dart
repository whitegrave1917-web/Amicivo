import 'package:Cuplivo/core/providers/settings_provider.dart';
import 'package:Cuplivo/core/services/memory/memory_lifecycle_logs.dart';
import 'package:Cuplivo/features/home/services/memory_recall_logs.dart';
import 'package:Cuplivo/features/settings/pages/memory_observability_data.dart';
import 'package:Cuplivo/features/settings/pages/memory_recall_dashboard_page.dart';
import 'package:Cuplivo/features/settings/pages/memory_timeline_page.dart';
import 'package:Cuplivo/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../../../support/business_test_harness.dart';

class _Lifecycle extends MemoryLifecycleLogs {
  _Lifecycle(this.rows);
  final List<RecallLogRow> rows;

  @override
  Future<List<RecallLogRow>> read() async => rows;
}

class _Recall extends MemoryRecallLogs {
  _Recall(this.rows);
  final List<RecallLogRow> rows;

  @override
  Future<List<RecallLogRow>> read() async => rows;
}

Widget _app(Widget home) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: home,
);

void main() {
  final now = DateTime.utc(2026, 12, 2, 12);
  String ago(int hours) =>
      now.subtract(Duration(hours: hours)).toIso8601String();

  final lifecycle = <RecallLogRow>[
    {
      'category': 'write',
      'event': 'created',
      'time': ago(18),
      'memoryId': 'm1',
    },
    {
      'category': 'pipeline',
      'event': 'runFinished',
      'time': ago(17),
      'traceId': 'trace-1',
      'durationMs': 200,
      'steps': [
        {'kind': 'gatekeeper', 'status': 'failed'},
        {
          'kind': 'smartAdd',
          'status': 'success',
          'mutations': [
            {'action': 'memoryCreated', 'memoryId': 'm1'},
            {'action': 'memoryCreated', 'memoryId': 'm2'},
          ],
        },
        {
          'kind': 'profileDistiller',
          'status': 'success',
          'mutations': [
            {'action': 'profileFieldWritten', 'profileKey': 'm1'},
          ],
        },
      ],
    },
    {
      'category': 'embeddingIndex',
      'event': 'batchFinished',
      'time': ago(13),
      'batchId': 'batch-1',
      'entries': [
        {'memoryId': 'm1', 'status': 'indexed'},
        {'memoryId': 'm2', 'status': 'retryScheduled'},
      ],
    },
    {
      'category': 'embeddingIndex',
      'event': 'cachePruned',
      'time': ago(12),
      'memoryIds': ['m1', 'm2'],
    },
    {
      'category': 'embeddingIndex',
      'event': 'fingerprintInvalidated',
      'time': ago(10),
      'entries': [
        {'memoryId': 'm1', 'previousFingerprint': 'old'},
      ],
    },
    {
      'category': 'write',
      'event': 'linked',
      'time': ago(9),
      'memoryId': 'm2',
      'relatedMemoryId': 'm1',
    },
    {
      'category': 'write',
      'event': 'deleted',
      'time': ago(48),
      'memoryId': 'm3',
    },
  ];
  final recall = <RecallLogRow>[
    {
      'time': ago(1),
      'replyId': 'reply-1',
      'sources': [
        {'target': 'global_memory', 'outcome': 'assembled', 'id': 'm1'},
        {'target': 'conversation_history', 'outcome': 'duplicate', 'id': 'm1'},
        {'target': 'global_memory', 'outcome': 'duplicate', 'id': 'm2'},
      ],
    },
  ];

  test('timeline combines only matching records in time order', () {
    final events = memoryTimeline(
      memoryId: 'm1',
      lifecycle: lifecycle,
      recall: recall,
    );
    expect(events.map((event) => event.action), [
      'assembled',
      'linked',
      'fingerprintInvalidated',
      'cachePruned',
      'indexed',
      'memoryCreated',
      'created',
    ]);
    expect(events.first.details['replyId'], 'reply-1');
    expect(events[4].details['batchId'], 'batch-1');
    expect(events[5].details['traceId'], 'trace-1');
  });

  test('dashboard uses event windows and counts vector entries per batch', () {
    final day = MemoryLifecycleStats.fromRows(
      [
        ...lifecycle,
        {'time': 'invalid'},
        {
          'time': now.add(const Duration(days: 1)).toIso8601String(),
          'category': 'write',
          'event': 'created',
        },
      ],
      now: now,
      window: const Duration(days: 1),
    );
    expect(day.pipelineRuns, 1);
    expect(day.pipelineFailures, 1);
    expect(day.averagePipelineMs, 200);
    expect(day.stages['smartAdd'], {'success': 1});
    expect(day.writes, {'created': 1, 'linked': 1});
    expect(day.index, {
      'batchFinished': 1,
      'indexed': 1,
      'retryScheduled': 1,
      'cachePruned': 2,
      'fingerprintInvalidated': 1,
    });
    final week = MemoryLifecycleStats.fromRows(
      lifecycle,
      now: now,
      window: const Duration(days: 7),
    );
    expect(week.writes['deleted'], 1);
  });

  testWidgets('timeline switches source filters and expands details', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        MemoryTimelinePage(
          memoryId: 'm1',
          lifecycle: _Lifecycle(lifecycle),
          recall: _Recall(recall),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Memory timeline'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Memory pipeline'));
    await tester.pumpAndSettle();
    expect(find.text('Created'), findsOneWidget);
    expect(find.text('Vectors saved'), findsNothing);
    await tester.tap(find.text('Created'));
    await tester.pumpAndSettle();
    expect(find.text('traceId · trace-1'), findsOneWidget);
  });

  testWidgets('dashboard shows independent empty, write and index sections', (
    tester,
  ) async {
    final harness = await createBusinessTestHarness();
    final settings = SettingsProvider(harness.preferences);
    addTearDown(settings.dispose);
    await settings.loaded;
    final recent = DateTime.now();
    final rows = <RecallLogRow>[
      for (final row in lifecycle)
        {
          ...row,
          'time': recent
              .subtract(
                row['event'] == 'deleted'
                    ? const Duration(days: 2)
                    : const Duration(hours: 1),
              )
              .toIso8601String(),
        },
    ];
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: _app(
          MemoryRecallDashboardPage(
            recall: _Recall([]),
            lifecycle: _Lifecycle(rows),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No data'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Memory pipeline'));
    await tester.pumpAndSettle();
    expect(find.text('Gatekeeper'), findsOneWidget);
    expect(find.text('Deleted'), findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, '7 days'));
    await tester.pumpAndSettle();
    expect(find.text('Deleted'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Vector index'));
    await tester.pumpAndSettle();
    expect(find.text('Disabled'), findsOneWidget);
    expect(find.text('Vectors saved'), findsOneWidget);
    expect(find.text('Vector retries scheduled'), findsOneWidget);
  });
}
