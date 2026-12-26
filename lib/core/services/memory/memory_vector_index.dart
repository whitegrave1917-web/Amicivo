import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';

import '../../database/app_database.dart';
import '../../models/memory_entry.dart';
import '../../providers/settings_provider.dart';
import '../api/chat_api_helpers.dart';
import '../api/embedding/embedding_api_service.dart';
import 'memory_lifecycle_logs.dart';
import 'memory_diagnostics.dart';
import 'memory_retriever_config.dart';

typedef EmbedMemoryText =
    Future<List<List<double>>> Function(
      List<String> inputs,
      EmbeddingTask task,
      Duration timeout,
    );

class NoMemoryVectors implements Exception {
  const NoMemoryVectors(this.stale, this.invalid);
  final int stale;
  final int invalid;
}

class MemoryEmbeddingDimensionMismatch implements Exception {
  const MemoryEmbeddingDimensionMismatch(this.expected, this.actual);

  final int expected;
  final int actual;
}

class MemoryEmbeddingModel {
  MemoryEmbeddingModel({
    required this.providerKey,
    required this.modelId,
    required this.version,
    required this.dimensions,
    required this.embed,
    required this.documentText,
    Map<String, Object?> requestIdentity = const {},
    bool nativeDimensions = false,
  }) {
    fingerprint = sha256
        .convert(
          utf8.encode(
            jsonEncode(
              _canonical({
                'format': 1,
                'provider': providerKey,
                'model': modelId,
                'version': version,
                'dimensions': dimensions,
                if (nativeDimensions) 'dimensionMode': 'native',
                'documentTask': EmbeddingTask.document.name,
                'queryTask': EmbeddingTask.query.name,
                'request': requestIdentity,
              }),
            ),
          ),
        )
        .toString();
    if ((!nativeDimensions && version.trim().isEmpty) || dimensions <= 0) {
      throw ArgumentError(
        'An embedding model version and dimension are required',
      );
    }
  }

  factory MemoryEmbeddingModel.provider({
    required ProviderConfig provider,
    required String modelId,
    required String version,
    required int dimensions,
    bool nativeDimensions = false,
    void Function(MemoryEmbeddingDimensionMismatch)? onDimensionMismatch,
  }) {
    if (!EmbeddingApiService.supportsPersistentIndex(provider, modelId)) {
      throw ArgumentError(
        'Embedding input overrides are incompatible with indexing',
      );
    }
    return MemoryEmbeddingModel(
      providerKey: provider.id,
      requestIdentity: EmbeddingApiService.indexIdentity(provider, modelId),
      modelId: apiModelId(provider, modelId),
      version: version,
      dimensions: dimensions,
      nativeDimensions: nativeDimensions,
      documentText: (text) =>
          EmbeddingApiService.documentInputText(provider, modelId, text),
      embed: (inputs, task, timeout) async {
        final vectors = await _requestVectors(
          provider,
          modelId,
          inputs,
          task,
          timeout,
          requestedDimensions: nativeDimensions ? null : dimensions,
        );
        for (final vector in vectors) {
          if (vector.length != dimensions) {
            final error = MemoryEmbeddingDimensionMismatch(
              dimensions,
              vector.length,
            );
            onDimensionMismatch?.call(error);
            throw error;
          }
        }
        return vectors;
      },
    );
  }

  static Future<int> detectDimensions(
    ProviderConfig provider,
    String modelId,
    Duration timeout,
  ) async {
    final vectors = await _requestVectors(
      provider,
      modelId,
      const ['Embedding dimension check'],
      EmbeddingTask.document,
      timeout,
    );
    final vector = vectors.single;
    if (vector.isEmpty ||
        !vector.every((value) => value.isFinite && value.abs() <= 1e100) ||
        !vector.any((value) => value != 0)) {
      throw const FormatException('Invalid embedding probe vector');
    }
    return vector.length;
  }

  static Future<List<List<double>>> _requestVectors(
    ProviderConfig provider,
    String modelId,
    List<String> inputs,
    EmbeddingTask task,
    Duration timeout, {
    int? requestedDimensions,
  }) async {
    final cancel = CancelToken();
    final timer = Timer(timeout, () => cancel.cancel('Embedding deadline'));
    try {
      return (await EmbeddingApiService.embed(
        config: provider,
        modelId: modelId,
        inputs: inputs,
        task: task,
        dimensions: requestedDimensions,
        cancelToken: cancel,
      ).timeout(timeout)).vectors;
    } finally {
      timer.cancel();
      if (!cancel.isCancelled) cancel.cancel();
    }
  }

  static Object? _canonical(Object? value) {
    if (value is Map<String, dynamic>) {
      final keys = value.keys.toList()..sort();
      return {for (final key in keys) key: _canonical(value[key])};
    }
    if (value is List) return value.map(_canonical).toList();
    return value;
  }

  late final String fingerprint;
  final String providerKey;
  final String modelId;
  final String version;
  final int dimensions;
  final EmbedMemoryText embed;
  final String Function(String) documentText;

  String contentHash(String text) =>
      sha256.convert(utf8.encode(documentText(text))).toString();

  bool validVector(List<double> vector) =>
      vector.length == dimensions &&
      vector.every((value) => value.isFinite && value.abs() <= 1e100) &&
      vector.any((value) => value != 0);
}

typedef MemoryVectorMatch = ({String id, String content, double score});

/// Derived local data. The lazy table can be dropped and rebuilt independently
/// of the versioned business schema, portable backups and sync.
class MemoryVectorIndex {
  MemoryVectorIndex(
    this.database,
    this.model, {
    this.config = const MemoryRetrieverConfig(),
    MemoryLifecycleLogs? lifecycleLogs,
  }) : _lifecycleLogs = lifecycleLogs ?? MemoryLifecycleLogs.instance;

  final AppDatabase database;
  final MemoryEmbeddingModel model;
  final MemoryRetrieverConfig config;
  final MemoryLifecycleLogs _lifecycleLogs;
  Future<void>? _ready;
  Timer? _timer;
  Future<int>? _pending;
  bool _disposed = false;

  Future<void> _ensureTable() async {
    final ready = _ready ??= database.transaction(() async {
      await database.customStatement('''
      CREATE TABLE IF NOT EXISTS memory_embedding_cache (
        memory_id TEXT PRIMARY KEY REFERENCES memory_entry_rows(id) ON DELETE CASCADE,
        content_hash TEXT NOT NULL,
        provider_key TEXT NOT NULL,
        model_id TEXT NOT NULL,
        model_version TEXT NOT NULL,
        dimensions INTEGER NOT NULL,
        task_type TEXT NOT NULL,
        embedding BLOB,
        retry_after INTEGER,
        model_fingerprint TEXT
      )
    ''');
      final columns = await database
          .customSelect('PRAGMA table_info(memory_embedding_cache)')
          .get();
      if (!columns.any(
        (column) => column.read<String>('name') == 'model_fingerprint',
      )) {
        await database.customStatement(
          'ALTER TABLE memory_embedding_cache ADD COLUMN model_fingerprint TEXT',
        );
      }
    });
    try {
      await ready;
    } catch (_) {
      if (identical(_ready, ready)) _ready = null;
      rethrow;
    }
  }

  /// Start once when a configured index is owned by the app. A periodic
  /// reconciliation handles writes from the UI, sync and imports alike.
  void start() {
    if (_disposed || _timer != null) return;
    void tick() {
      unawaited(
        refresh().then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {
            _recordIndexEvent('refreshFailed');
          },
        ),
      );
    }

    _timer = Timer.periodic(config.indexInterval, (_) => tick());
    tick();
  }

  Future<void> dispose() async {
    _disposed = true;
    _timer?.cancel();
    try {
      await _pending;
    } catch (_) {
      // Background failures must not prevent the owner from closing the DB.
    }
  }

  Future<int> refresh() async {
    if (_disposed) return 0;
    final pending = _pending;
    if (pending != null) return pending;
    final work = _refresh();
    _pending = work;
    try {
      return await work;
    } finally {
      _pending = null;
    }
  }

  bool _compatible(QueryRow row) =>
      row.readNullable<String>('model_fingerprint') == model.fingerprint;

  static const _indexedMemoryIds = '''
      SELECT id FROM memory_entry_rows WHERE status = 'active'
      ORDER BY entry_created_at, id LIMIT ?
    ''';

  /// Read-only backlog using the same capacity and identity checks as refresh.
  /// Legacy or absent cache tables mean that eligible rows need indexing.
  Future<int> pendingCount() => database.transaction(() async {
    final columns = await database
        .customSelect('PRAGMA table_info(memory_embedding_cache)')
        .get();
    final available = columns.any(
      (column) => column.read<String>('name') == 'model_fingerprint',
    );
    final rows = await database
        .customSelect(
          available
              ? '''
            SELECT m.content, v.content_hash, v.model_fingerprint,
              length(v.embedding) AS vector_bytes
            FROM memory_entry_rows m
            LEFT JOIN memory_embedding_cache v ON v.memory_id = m.id
            WHERE m.id IN ($_indexedMemoryIds)
          '''
              : 'SELECT content FROM memory_entry_rows WHERE id IN ($_indexedMemoryIds)',
          variables: [Variable<int>(config.vectorCapacity)],
        )
        .get();
    if (!available) return rows.length;
    return rows
        .where(
          (row) =>
              !_compatible(row) ||
              row.readNullable<String>('content_hash') !=
                  model.contentHash(row.read<String>('content')) ||
              row.readNullable<int>('vector_bytes') != model.dimensions * 8,
        )
        .length;
  });

  Future<int> _refresh() async {
    final batchId = DateTime.now().microsecondsSinceEpoch.toString();
    await _ensureTable();
    final removed = await database.customWriteReturning(
      'DELETE FROM memory_embedding_cache WHERE memory_id NOT IN ($_indexedMemoryIds) '
      'RETURNING memory_id',
      variables: [Variable<int>(config.vectorCapacity)],
    );
    if (removed.isNotEmpty) {
      _recordIndexEvent(
        'cachePruned',
        fields: {
          'batchId': batchId,
          'memoryIds': [
            for (final row in removed) row.read<String>('memory_id'),
          ],
        },
      );
    }
    final invalidated = await database.customWriteReturning(
      'UPDATE memory_embedding_cache SET embedding = NULL, retry_after = NULL '
      'WHERE (model_fingerprint IS NULL OR model_fingerprint <> ?) '
      'AND (embedding IS NOT NULL OR retry_after IS NOT NULL) '
      'RETURNING memory_id, model_fingerprint',
      variables: [Variable<String>(model.fingerprint)],
    );
    if (invalidated.isNotEmpty) {
      _recordIndexEvent(
        'fingerprintInvalidated',
        fields: {
          'batchId': batchId,
          'entries': [
            for (final row in invalidated)
              {
                'memoryId': row.read<String>('memory_id'),
                'previousFingerprint': row.readNullable<String>(
                  'model_fingerprint',
                ),
              },
          ],
        },
      );
    }
    final rows = await database
        .customSelect(
          '''
      SELECT m.id, m.content, v.content_hash,
        v.model_fingerprint, v.retry_after,
        length(v.embedding) AS vector_bytes
      FROM memory_entry_rows m
      LEFT JOIN memory_embedding_cache v ON v.memory_id = m.id
      WHERE m.id IN ($_indexedMemoryIds) ORDER BY m.entry_created_at, m.id
    ''',
          variables: [Variable<int>(config.vectorCapacity)],
        )
        .get();
    final now = DateTime.now().millisecondsSinceEpoch;
    final missing =
        <
          ({
            String id,
            String content,
            String hash,
            String? previousHash,
            String? previousFingerprint,
            bool retry,
          })
        >[];
    for (final row in rows) {
      final content = row.read<String>('content');
      final hash = model.contentHash(content);
      if (_compatible(row) &&
          row.readNullable<String>('content_hash') == hash) {
        if (row.readNullable<int>('vector_bytes') == model.dimensions * 8 ||
            (row.readNullable<int>('retry_after') ?? 0) > now) {
          continue;
        }
      }
      missing.add((
        id: row.read<String>('id'),
        content: content,
        hash: hash,
        previousHash: row.readNullable<String>('content_hash'),
        previousFingerprint: row.readNullable<String>('model_fingerprint'),
        retry:
            _compatible(row) &&
            row.readNullable<String>('content_hash') == hash &&
            row.readNullable<int>('retry_after') != null,
      ));
      if (missing.length >= config.embeddingBatchSize) break;
    }
    if (missing.isEmpty || _disposed) return 0;
    List<List<double>> vectors;
    String? failure;
    final started = Stopwatch()..start();
    try {
      vectors = await model
          .embed(
            [for (final item in missing) item.content],
            EmbeddingTask.document,
            config.embeddingTimeout,
          )
          .timeout(config.embeddingTimeout);
      if (vectors.length != missing.length) {
        vectors = const [];
        failure = 'vectorCountMismatch';
      }
    } on MemoryEmbeddingDimensionMismatch catch (error) {
      _recordIndexEvent(
        'dimensionMismatch',
        fields: {
          'batchId': batchId,
          'expected': error.expected,
          'actual': error.actual,
          'memoryIds': [for (final item in missing) item.id],
        },
      );
      return 0;
    } on TimeoutException {
      failure = 'timeout';
      vectors = const [];
    } catch (_) {
      failure = 'requestFailed';
      vectors = const [];
    }
    if (_disposed) return 0;
    var indexedCount = 0;
    final outcomes = <Map<String, Object?>>[];
    final retryAfter = DateTime.now()
        .add(config.indexInterval)
        .millisecondsSinceEpoch;
    await database.transaction(() async {
      for (final (i, item) in missing.indexed) {
        final vector = i < vectors.length && model.validVector(vectors[i])
            ? vectors[i]
            : null;
        // Ignore stale network results if a writer edited or deleted the row.
        final written = await database.customWriteReturning(
          '''
          INSERT INTO memory_embedding_cache
            (memory_id, content_hash, provider_key, model_id, model_version,
             dimensions, task_type, model_fingerprint, embedding, retry_after)
          SELECT id, ?, ?, ?, ?, ?, ?, ?, ?, ? FROM memory_entry_rows
          WHERE id = ? AND content = ? AND status = 'active'
          ON CONFLICT(memory_id) DO UPDATE SET
            content_hash=excluded.content_hash, provider_key=excluded.provider_key,
            model_id=excluded.model_id, model_version=excluded.model_version,
            dimensions=excluded.dimensions, task_type=excluded.task_type,
            model_fingerprint=excluded.model_fingerprint,
            embedding=excluded.embedding, retry_after=excluded.retry_after
          RETURNING memory_id
        ''',
          variables: [
            Variable<String>(item.hash),
            Variable<String>(model.providerKey),
            Variable<String>(model.modelId),
            Variable<String>(model.version),
            Variable<int>(model.dimensions),
            Variable<String>(EmbeddingTask.document.name),
            Variable<String>(model.fingerprint),
            Variable<Uint8List>(vector == null ? null : _encode(vector)),
            Variable<int>(vector == null ? retryAfter : null),
            Variable<String>(item.id),
            Variable<String>(item.content),
          ],
        );
        if (written.isNotEmpty && vector != null) indexedCount++;
        outcomes.add({
          'memoryId': item.id,
          'contentHash': item.hash,
          if (item.previousHash != null && item.previousHash != item.hash)
            'previousContentHash': item.previousHash,
          'reason': item.previousHash == null
              ? 'missing'
              : item.previousFingerprint != model.fingerprint
              ? 'fingerprintChanged'
              : item.previousHash != item.hash
              ? 'contentChanged'
              : item.retry
              ? 'retry'
              : 'invalidVector',
          'status': written.isEmpty
              ? 'staleResult'
              : vector == null
              ? 'retryScheduled'
              : 'indexed',
          if (written.isNotEmpty && vector == null) ...{
            'errorCode': failure ?? 'invalidVector',
            'retryAfter': DateTime.fromMillisecondsSinceEpoch(
              retryAfter,
              isUtc: true,
            ).toIso8601String(),
          },
        });
      }
    });
    _recordIndexEvent(
      'batchFinished',
      fields: {
        'batchId': batchId,
        'durationMs': started.elapsedMilliseconds,
        'indexedCount': indexedCount,
        'eligibleCount': rows.length,
        'entries': outcomes,
      },
    );
    return indexedCount;
  }

  void _recordIndexEvent(
    String event, {
    Map<String, Object?> fields = const {},
  }) => _lifecycleLogs.record(
    'embeddingIndex',
    event,
    fields: {
      'modelFingerprint': model.fingerprint,
      'dimensions': model.dimensions,
      ...fields,
    },
  );

  Future<List<MemoryVectorMatch>> searchGlobal(
    String query, {
    required int limit,
  }) => searchVisible(query, limit: limit);

  Future<List<MemoryVectorMatch>> searchVisible(
    String query, {
    required int limit,
    String? assistantId,
    MemoryType? type,
    Duration? queryTimeout,
    double? threshold,
    void Function(VectorScan)? onScan,
  }) async {
    if (_disposed || limit <= 0) return [];
    await _ensureTable();
    final rows = await database
        .customSelect(
          '''
      SELECT m.id, m.content, v.* FROM memory_embedding_cache v
      JOIN memory_entry_rows m ON m.id = v.memory_id
      WHERE (m.scope = 'global' OR (m.scope = 'assistant' AND m.assistant_id = ?))
        AND (? IS NULL OR m.type = ?) AND m.status = 'active'
        AND v.model_fingerprint = ? AND v.embedding IS NOT NULL
      ORDER BY m.entry_created_at, m.id LIMIT ?
    ''',
          variables: [
            Variable<String>(assistantId),
            Variable<String>(type?.name),
            Variable<String>(type?.name),
            Variable<String>(model.fingerprint),
            Variable<int>(config.vectorCapacity),
          ],
        )
        .get();
    final valid = <({String id, String content, List<double> vector})>[];
    var staleContent = 0;
    var invalidVector = 0;
    for (final row in rows) {
      final content = row.read<String>('content');
      if (row.read<String>('content_hash') != model.contentHash(content)) {
        staleContent++;
        continue;
      }
      final vector = _decode(row);
      if (vector == null) {
        invalidVector++;
        continue;
      }
      valid.add((id: row.read<String>('id'), content: content, vector: vector));
    }
    if (staleContent > 0 || invalidVector > 0) {
      _recordIndexEvent(
        'cacheRejected',
        fields: {
          'validCount': valid.length,
          'staleContentCount': staleContent,
          'invalidVectorCount': invalidVector,
        },
      );
    }
    if (valid.isEmpty) {
      if (queryTimeout != null) {
        throw NoMemoryVectors(staleContent, invalidVector);
      }
      return [];
    }
    final timeout = queryTimeout ?? config.embeddingTimeout;
    final vectors = await model
        .embed([query], EmbeddingTask.query, timeout)
        .timeout(timeout);
    if (_disposed ||
        vectors.length != 1 ||
        !model.validVector(vectors.single)) {
      if (queryTimeout != null) {
        throw const FormatException('Invalid query vector');
      }
      return [];
    }
    final cutoff = threshold ?? config.embeddingThreshold;
    final scores = onScan == null ? null : <VectorScore>[];
    final matches = <MemoryVectorMatch>[];
    for (final row in valid) {
      final score = cosineSimilarity(row.vector, vectors.single);
      if (!score.isFinite) continue;
      scores?.add((id: row.id, score: score));
      if (score >= cutoff) {
        matches.add((id: row.id, content: row.content, score: score));
      }
    }
    if (scores != null) {
      scores.sort(
        (a, b) => a.score == b.score
            ? a.id.compareTo(b.id)
            : b.score.compareTo(a.score),
      );
      onScan!(VectorScan(cutoff, scores, limit));
    }
    matches.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore == 0 ? a.id.compareTo(b.id) : byScore;
    });
    return matches.take(limit).toList(growable: false);
  }

  List<double>? _decode(QueryRow row) {
    final bytes = row.readNullable<Uint8List>('embedding');
    if (bytes == null || bytes.length != model.dimensions * 8) return null;
    final data = ByteData.sublistView(bytes);
    final vector = [
      for (var i = 0; i < model.dimensions; i++)
        data.getFloat64(i * 8, Endian.little),
    ];
    return model.validVector(vector) ? vector : null;
  }

  static Uint8List _encode(List<double> vector) {
    final data = ByteData(vector.length * 8);
    for (var i = 0; i < vector.length; i++) {
      data.setFloat64(i * 8, vector[i], Endian.little);
    }
    return data.buffer.asUint8List();
  }

  static double cosineSimilarity(List<double> a, List<double> b) {
    var dot = 0.0, aNorm = 0.0, bNorm = 0.0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      aNorm += a[i] * a[i];
      bNorm += b[i] * b[i];
    }
    return dot / (sqrt(aNorm) * sqrt(bNorm));
  }
}
