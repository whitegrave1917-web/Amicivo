import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../database/app_database.dart';
import '../../models/memory_embedding_settings.dart';
import '../../providers/settings_provider.dart';
import 'memory_lifecycle_logs.dart';
import 'memory_retriever_config.dart';
import 'memory_vector_index.dart';

enum MemoryEmbeddingStatus {
  idle,
  detecting,
  ready,
  unavailable,
  probeFailed,
  mismatch,
}

/// Keeps the device-local background index aligned with its active settings.
class MemoryEmbeddingIndexOwner {
  MemoryEmbeddingIndexOwner(this.database, this.settings) {
    settings.addListener(_update);
    _update();
  }

  final AppDatabase database;
  final SettingsProvider settings;
  final status = ValueNotifier(MemoryEmbeddingStatus.idle);
  MemoryVectorIndex? _index;
  MemoryVectorIndex? get index => _index;
  MemoryEmbeddingDimensionMismatch? mismatch;
  Future<void> _retiring = Future.value();
  Timer? _retry;
  String? _requestKey;
  ProviderConfig? _provider;
  MemoryEmbeddingSettings? _selection;
  int _revision = 0;

  void _update() {
    final selection = settings.memoryEmbedding;
    final provider = selection == null
        ? null
        : settings.providerConfigs[selection.provider];
    if (selection == _selection && identical(provider, _provider)) return;
    final previousKey = _requestKey;
    final previousSelection = _selection;
    _selection = selection;
    _provider = provider;
    if (selection == null || !selection.enabled) {
      _restart();
      status.value = MemoryEmbeddingStatus.idle;
      return;
    }

    final activeProvider = provider;
    if (activeProvider == null ||
        !activeProvider.enabled ||
        (activeProvider.models.contains(selection.model) &&
            !activeProvider.enabledModels.contains(selection.model))) {
      _restart();
      status.value = MemoryEmbeddingStatus.unavailable;
      return;
    }

    final String key;
    try {
      key = MemoryEmbeddingModel.provider(
        provider: activeProvider,
        modelId: selection.model,
        version: selection.revision ?? '',
        dimensions: 1,
        nativeDimensions: true,
      ).fingerprint;
    } on ArgumentError {
      _restart();
      status.value = MemoryEmbeddingStatus.unavailable;
      return;
    } on FormatException {
      _restart();
      status.value = MemoryEmbeddingStatus.unavailable;
      return;
    }

    // Credential or display changes keep the fingerprint. A known mismatch
    // stays paused until the user explicitly redetects or changes the model.
    if (key == previousKey &&
        selection == previousSelection &&
        status.value == MemoryEmbeddingStatus.mismatch) {
      return;
    }
    _restart();
    _requestKey = key;
    final revision = _revision;
    final dimensions = selection.dimensions;
    if (dimensions != null &&
        (selection.legacyDimensions || selection.dimensionKey == key)) {
      final next = MemoryEmbeddingModel.provider(
        provider: activeProvider,
        modelId: selection.model,
        version: selection.revision ?? '',
        dimensions: dimensions,
        nativeDimensions: !selection.legacyDimensions,
        onDimensionMismatch: (error) {
          if (revision != _revision) return;
          _stopCurrent();
          mismatch = error;
          status.value = MemoryEmbeddingStatus.mismatch;
          MemoryLifecycleLogs.instance.record(
            'embeddingIndex',
            'indexPaused',
            fields: {
              'reason': 'dimensionMismatch',
              'expected': error.expected,
              'actual': error.actual,
              'configurationFingerprint': key,
            },
          );
        },
      );
      unawaited(
        _retiring.then((_) {
          if (revision != _revision) return;
          _index = MemoryVectorIndex(database, next)..start();
          status.value = MemoryEmbeddingStatus.ready;
        }),
      );
      return;
    }

    unawaited(
      _retiring.then((_) => _probe(activeProvider, selection, key, revision)),
    );
  }

  Future<void> _probe(
    ProviderConfig provider,
    MemoryEmbeddingSettings selection,
    String key,
    int revision,
  ) async {
    if (revision != _revision) return;
    status.value = MemoryEmbeddingStatus.detecting;
    const config = MemoryRetrieverConfig();
    try {
      final dimensions = await MemoryEmbeddingModel.detectDimensions(
        provider,
        selection.model,
        config.embeddingTimeout,
      );
      if (revision != _revision || settings.memoryEmbedding != selection) {
        return;
      }
      await settings.setMemoryEmbedding((
        provider: selection.provider,
        model: selection.model,
        enabled: true,
        revision: selection.revision,
        dimensions: dimensions,
        dimensionKey: key,
        legacyDimensions: false,
      ));
      MemoryLifecycleLogs.instance.record(
        'embeddingIndex',
        'probeSucceeded',
        fields: {'configurationFingerprint': key, 'dimensions': dimensions},
      );
    } catch (_) {
      if (revision != _revision) return;
      status.value = MemoryEmbeddingStatus.probeFailed;
      MemoryLifecycleLogs.instance.record(
        'embeddingIndex',
        'probeRetryScheduled',
        fields: {
          'configurationFingerprint': key,
          'retryDelayMs': config.indexInterval.inMilliseconds,
        },
      );
      _retry = Timer(config.indexInterval, () {
        unawaited(_probe(provider, selection, key, revision));
      });
    }
  }

  Future<void> redetectDimensions() async {
    final selection = settings.memoryEmbedding;
    if (selection == null || !selection.enabled) return;
    final MemoryEmbeddingSettings next = (
      provider: selection.provider,
      model: selection.model,
      enabled: true,
      revision: selection.revision,
      dimensions: null,
      dimensionKey: null,
      legacyDimensions: false,
    );
    if (next == selection) {
      _selection = null;
      _update();
    } else {
      await settings.setMemoryEmbedding(next);
    }
  }

  void _restart() {
    _revision++;
    _requestKey = null;
    _retry?.cancel();
    mismatch = null;
    _stopCurrent();
  }

  void _stopCurrent() {
    if (_index case final index?) {
      _retiring = index.dispose();
      _index = null;
    }
  }

  void dispose() {
    settings.removeListener(_update);
    _restart();
    status.dispose();
  }
}
