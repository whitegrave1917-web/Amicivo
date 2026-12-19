import 'dart:io';

import 'package:Cuplivo/core/database/app_database.dart';
import 'package:Cuplivo/core/database/business_preferences.dart';
import 'package:Cuplivo/core/database/business_repository.dart';
import 'package:Cuplivo/core/models/memory_entry.dart';
import 'package:Cuplivo/core/services/memory/memory_lifecycle_logs.dart';
import 'package:Cuplivo/core/services/memory/memory_repository.dart';
import 'package:Cuplivo/core/services/memory/memory_trace.dart';
import 'package:Cuplivo/core/services/memory/memory_vector_index.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late MemoryLifecycleLogs logs;
  late AppDatabase database;
  late MemoryRepository repository;
  const privateText = 'private memory body';
  const privateError = 'Bearer private credential';

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('memory-lifecycle-test');
    logs = MemoryLifecycleLogs(directory: () async => directory);
    database = AppDatabase(NativeDatabase.memory());
    repository = MemoryRepository(
      BusinessPreferences(BusinessRepository(database)),
      lifecycleLogs: logs,
    );
  });

  tearDown(() async {
    await logs.read();
    await database.close();
    await directory.delete(recursive: true);
  });

  Future<MemoryEntry> create() => repository.create(
    scope: MemoryScope.global,
    type: MemoryType.workflow,
    content: privateText,
    source: MemorySource.manual,
  );

  MemoryEmbeddingModel model(String version, {bool fail = false}) =>
      MemoryEmbeddingModel(
        providerKey: 'test',
        modelId: 'embedding',
        version: version,
        dimensions: 2,
        documentText: (text) => 'document: $text',
        embed: (inputs, _, _) async {
          if (fail) throw StateError(privateError);
          return [
            for (final _ in inputs) [1.0, 0.0],
          ];
        },
      );

  test('reopens a correlated pipeline, write and index history', () async {
    final entry = await create();
    final recorder = MemoryTraceRecorder(true, logs);
    final handle = recorder.begin(
      trigger: MemoryTraceTrigger.manual,
      scope: MemoryTraceScope.global,
    )!;
    handle.beginStep(MemoryTraceStepKind.extract)!
      ..appendPrompt(privateText)
      ..appendResponse(privateText)
      ..setParsedJson({'text': privateText})
      ..finish(
        MemoryTraceStepStatus.failed,
        error: 'extract_request_failed:$privateError',
      );
    handle.beginStep(MemoryTraceStepKind.smartAdd)!
      ..addMutation(
        MemoryTraceMutation(
          kind: MemoryTraceMutationKind.memoryCreated,
          targetId: entry.id,
          after: privateText,
        ),
      )
      ..finish(MemoryTraceStepStatus.success);
    handle.commit();
    recorder.dispose();

    final index = MemoryVectorIndex(database, model('1'), lifecycleLogs: logs);
    expect(await index.refresh(), 1);
    await repository.updateContent(entry.id, 'changed $privateText');
    expect(await index.refresh(), 1);
    await logs.read(); // Wait for the writer before opening a new instance.

    final reopened = MemoryLifecycleLogs(directory: () async => directory);
    final rows = await reopened.read();
    expect(rows.map((row) => row['category']).toSet(), {
      'write',
      'pipeline',
      'embeddingIndex',
    });
    final trace = rows.singleWhere((row) => row['category'] == 'pipeline');
    expect(trace['traceId'], handle.trace.id);
    expect(trace['steps'][0]['errorCode'], 'extract_request_failed');
    expect(trace['steps'][1]['mutations'][0]['memoryId'], entry.id);
    final batches = rows
        .where((row) => row['event'] == 'batchFinished')
        .toList();
    expect(batches, hasLength(2));
    expect(batches.first['entries'][0]['reason'], 'contentChanged');
    expect(batches.first['entries'][0]['memoryId'], entry.id);
    expect(
      batches.first['entries'][0]['previousContentHash'],
      batches.last['entries'][0]['contentHash'],
    );
    expect(rows.toString(), isNot(contains(privateText)));
    expect(rows.toString(), isNot(contains(privateError)));
    await reopened.clear();
    expect(await reopened.read(), isEmpty);
  });

  test(
    'records replacement, failed retry, and cleanup without leaking errors',
    () async {
      final entry = await create();
      final original = MemoryVectorIndex(
        database,
        model('1'),
        lifecycleLogs: logs,
      );
      expect(await original.refresh(), 1);
      final replacement = MemoryVectorIndex(
        database,
        model('2', fail: true),
        lifecycleLogs: logs,
      );
      expect(await replacement.refresh(), 0);
      expect(await replacement.pendingCount(), 1);
      await repository.archive(entry.id);
      expect(await replacement.refresh(), 0);

      final rows = await logs.read();
      final invalidated = rows.singleWhere(
        (row) => row['event'] == 'fingerprintInvalidated',
      );
      expect(
        invalidated['entries'][0]['previousFingerprint'],
        original.model.fingerprint,
      );
      expect(invalidated['modelFingerprint'], replacement.model.fingerprint);
      final failed = rows.firstWhere((row) => row['event'] == 'batchFinished');
      expect(failed['entries'][0]['memoryId'], entry.id);
      expect(failed['entries'][0]['status'], 'retryScheduled');
      expect(failed['entries'][0]['errorCode'], 'requestFailed');
      expect(failed['entries'][0]['retryAfter'], isA<String>());
      expect(
        rows.singleWhere((row) => row['event'] == 'cachePruned')['memoryIds'],
        [entry.id],
      );
      expect(rows.toString(), isNot(contains(privateError)));
    },
  );

  test('log directory failure does not fail a durable memory write', () async {
    final broken = MemoryLifecycleLogs(
      directory: () async {
        throw StateError('log location unavailable');
      },
    );
    final isolated = MemoryRepository(
      repository.preferences,
      lifecycleLogs: broken,
    );
    final entry = await isolated.create(
      scope: MemoryScope.global,
      type: MemoryType.workflow,
      content: privateText,
      source: MemorySource.manual,
    );
    expect((await isolated.readAll()).single.id, entry.id);
    await expectLater(broken.read(), throwsStateError);
  });
}
