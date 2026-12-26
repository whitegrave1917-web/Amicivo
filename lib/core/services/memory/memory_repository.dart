import 'dart:convert';

import '../../database/business_data.dart';
import '../../models/memory_entry.dart';
import '../../models/user_profile_field.dart';
import '../json_blob_store.dart';
import 'memory_lifecycle_logs.dart';

class MemoryCreateDraft {
  const MemoryCreateDraft({
    required this.scope,
    this.assistantId,
    required this.type,
    required this.content,
    required this.source,
    this.metadata = const MemoryMetadata(),
    this.relatedIds = const <String>[],
    this.migrationId,
  });

  final MemoryScope scope;
  final String? assistantId;
  final MemoryType type;
  final String content;
  final MemorySource source;
  final MemoryMetadata metadata;
  final List<String> relatedIds;
  final String? migrationId;
}

class MemoryCreateManyResult {
  const MemoryCreateManyResult({required this.created, required this.skipped});

  final int created;
  final int skipped;
}

/// Write-path entry point for memory system V1 (§13.4).
///
/// Every mutation is a full-table read-modify-write through
/// [BusinessPreferences] → [BusinessRepository.synchronizeEntities], so
/// payload and derived typed columns stay in the same transaction.
class MemoryRepository extends JsonBlobStore<MemoryEntry> {
  MemoryRepository(super.preferences, {MemoryLifecycleLogs? lifecycleLogs})
    : _lifecycleLogs = lifecycleLogs ?? MemoryLifecycleLogs.instance;

  final MemoryLifecycleLogs _lifecycleLogs;

  void _recordMutation(String action, String id, {MemoryEntry? entry}) {
    _lifecycleLogs.record(
      'write',
      action,
      fields: {
        'memoryId': id,
        if (entry != null) ...{
          'scope': entry.scope.name,
          if (entry.assistantId != null) 'assistantId': entry.assistantId,
          'source': entry.source.name,
          'entryUpdatedAt': entry.updatedAt.toUtc().toIso8601String(),
          'entryContentHash': MemoryLifecycleLogs.textHash(entry.content),
        },
      },
    );
  }

  // Share the copy transaction's lock, including across repository instances.
  @override
  Future<R> runExclusive<R>(Future<R> Function() operation) =>
      preferences.runExclusiveMutation(operation);

  static final String _memoriesKey = BusinessEntityKind.memoryEntry.sourceKey;
  static final String _profileKey =
      BusinessEntityKind.userProfileField.sourceKey;
  static final String _assistantsKey = BusinessEntityKind.assistant.sourceKey;

  @override
  String get storageKey => _memoriesKey;

  @override
  MemoryEntry decodeItem(Map<String, dynamic> json) =>
      MemoryEntry.fromPayload(json);

  @override
  Map<String, dynamic> encodeItem(MemoryEntry item) => item.toPayload();

  Future<MemoryEntry> create({
    required MemoryScope scope,
    String? assistantId,
    required MemoryType type,
    required String content,
    required MemorySource source,
    MemoryMetadata metadata = const MemoryMetadata(),
    List<String> relatedIds = const [],
  }) {
    return runExclusive(() async {
      _validateScope(scope, assistantId);
      final all = await readAll();
      final taken = {for (final entry in all) entry.id};
      final id = _newUniqueId(taken);
      final now = DateTime.now().toUtc();
      final entry = MemoryEntry(
        id: id,
        scope: scope,
        assistantId: assistantId,
        type: type,
        status: MemoryStatus.active,
        content: content,
        source: source,
        metadata: metadata,
        relatedIds: List<String>.of(relatedIds),
        createdAt: now,
        updatedAt: now,
      );
      all.add(entry);
      await writeAll(all);
      _recordMutation('created', entry.id, entry: entry);
      return entry;
    });
  }

  /// Creates a deduplicated batch in one read-modify-write transaction.
  ///
  /// Exact scope/content duplicates are skipped. When a skipped draft carries
  /// a [MemoryCreateDraft.migrationId], the receipt is attached to the existing
  /// entry so future migration attempts can skip model conversion as well.
  Future<MemoryCreateManyResult> createMany(List<MemoryCreateDraft> drafts) {
    if (drafts.isEmpty) {
      return Future.value(const MemoryCreateManyResult(created: 0, skipped: 0));
    }
    return runExclusive(() async {
      for (final draft in drafts) {
        _validateScope(draft.scope, draft.assistantId);
        if (draft.migrationId != null && draft.migrationId!.trim().isEmpty) {
          throw ArgumentError.value(
            draft.migrationId,
            'migrationId',
            'Must not be empty',
          );
        }
      }

      final all = await readAll();
      final takenIds = {for (final entry in all) entry.id};
      final knownMigrationIds = <String>{
        for (final entry in all) ...entry.migrationIds,
      };
      final contentIndexes = <String, int>{};
      for (var i = 0; i < all.length; i++) {
        contentIndexes.putIfAbsent(
          _contentKey(all[i].scope, all[i].assistantId, all[i].content),
          () => i,
        );
      }

      final now = DateTime.now().toUtc();
      var created = 0;
      final newEntries = <MemoryEntry>[];
      var skipped = 0;
      var changed = false;
      for (final draft in drafts) {
        final migrationId = draft.migrationId;
        if (migrationId != null && knownMigrationIds.contains(migrationId)) {
          skipped++;
          continue;
        }

        final contentKey = _contentKey(
          draft.scope,
          draft.assistantId,
          draft.content,
        );
        final existingIndex = contentIndexes[contentKey];
        if (existingIndex != null) {
          skipped++;
          if (migrationId != null) {
            final existing = all[existingIndex];
            all[existingIndex] = existing.copyWith(
              migrationIds: [...existing.migrationIds, migrationId],
            );
            knownMigrationIds.add(migrationId);
            changed = true;
          }
          continue;
        }

        final id = _newUniqueId(takenIds);
        takenIds.add(id);
        final entry = MemoryEntry(
          id: id,
          scope: draft.scope,
          assistantId: draft.assistantId,
          type: draft.type,
          status: MemoryStatus.active,
          content: draft.content,
          source: draft.source,
          metadata: draft.metadata,
          relatedIds: List<String>.of(draft.relatedIds),
          migrationIds: migrationId == null
              ? const <String>[]
              : <String>[migrationId],
          createdAt: now,
          updatedAt: now,
        );
        all.add(entry);
        newEntries.add(entry);
        contentIndexes[contentKey] = all.length - 1;
        if (migrationId != null) knownMigrationIds.add(migrationId);
        created++;
        changed = true;
      }

      if (changed) await writeAll(all);
      for (final entry in newEntries) {
        _recordMutation('created', entry.id, entry: entry);
      }
      return MemoryCreateManyResult(created: created, skipped: skipped);
    });
  }

  Future<MemoryEntry?> updateManualImportance(
    String id,
    MemoryImportance? value,
  ) {
    return runExclusive(() async {
      final all = await readAll();
      final index = all.indexWhere((entry) => entry.id == id);
      if (index < 0) return null;
      final current = all[index];
      if (current.metadata.manualImportance == value) return current;
      final updated = current.copyWith(
        metadata: current.metadata.withManualImportance(value),
      );
      all[index] = updated;
      await writeAll(all);
      _recordMutation('importanceChanged', id, entry: updated);
      return updated;
    });
  }

  Future<MemoryEntry?> updateContent(String id, String content) =>
      _updateContent(id, content);

  Future<MemoryEntry?> applyClassifiedContent(
    String id,
    String content, {
    required MemoryMetadata classification,
    MemoryEntry? expected,
  }) => _updateContent(
    id,
    content,
    expected: expected,
    classification: classification,
  );

  Future<MemoryEntry?> _updateContent(
    String id,
    String content, {
    MemoryEntry? expected,
    MemoryMetadata? classification,
  }) {
    return runExclusive(() async {
      final all = await readAll();
      final index = all.indexWhere((entry) => entry.id == id);
      if (index == -1) return null;
      final current = all[index];
      if (expected != null && !_matchesExpected(current, expected)) return null;
      var updated = current.copyWith(
        content: content,
        updatedAt: DateTime.now().toUtc(),
      );
      if (classification != null) {
        updated = updated.copyWith(
          metadata: updated.metadata.withClassification(classification),
        );
      }
      all[index] = updated;
      await writeAll(all);
      _recordMutation('contentUpdated', id, entry: updated);
      return updated;
    });
  }

  static bool _matchesExpected(MemoryEntry current, MemoryEntry expected) =>
      current.status == MemoryStatus.active &&
      current.scope == expected.scope &&
      current.assistantId == expected.assistantId &&
      current.type == expected.type &&
      current.content == expected.content &&
      current.updatedAt == expected.updatedAt;

  // A pin changes inclusion, not the date or classification of the fact.
  Future<bool> setPinned(String id, bool pinned) => runExclusive(() async {
    final all = await readAll();
    final i = all.indexWhere(
      (e) => e.id == id && e.status == MemoryStatus.active,
    );
    if (i < 0) return false;
    if (all[i].pinned == pinned) return true;
    all[i] = all[i].copyWith(pinned: pinned);
    await writeAll(all);
    _recordMutation(pinned ? 'pinned' : 'unpinned', id, entry: all[i]);
    return true;
  });

  Future<MemoryEntry?> updateType(String id, MemoryType type) {
    return runExclusive(() async {
      final all = await readAll();
      final index = all.indexWhere((entry) => entry.id == id);
      if (index == -1) return null;
      final updated = all[index].copyWith(
        type: type,
        updatedAt: DateTime.now().toUtc(),
      );
      all[index] = updated;
      await writeAll(all);
      _recordMutation('typeUpdated', id, entry: updated);
      return updated;
    });
  }

  /// Move an entry between global and an assistant scope (§14.2 scope badge).
  Future<MemoryEntry?> updateScope(
    String id, {
    required MemoryScope scope,
    String? assistantId,
  }) {
    return runExclusive(() async {
      if (scope == MemoryScope.global && assistantId != null) {
        throw ArgumentError.value(
          assistantId,
          'assistantId',
          'Must be null when scope is global',
        );
      }
      if (scope == MemoryScope.assistant &&
          (assistantId == null || assistantId.isEmpty)) {
        throw ArgumentError.value(
          assistantId,
          'assistantId',
          'Required when scope is assistant',
        );
      }
      final all = await readAll();
      final index = all.indexWhere((entry) => entry.id == id);
      if (index == -1) return null;
      final updated = all[index].copyWith(
        scope: scope,
        assistantId: assistantId,
        clearAssistantId: scope == MemoryScope.global,
        updatedAt: DateTime.now().toUtc(),
      );
      all[index] = updated;
      await writeAll(all);
      _recordMutation('scopeUpdated', id, entry: updated);
      return updated;
    });
  }

  /// Soft-delete (model `memory_delete` / CONFLICT). Also strips reverse
  /// `relatedIds` references from every other entry in the same write (D-25).
  Future<bool> archive(String id, {MemoryEntry? expected}) {
    return runExclusive(() async {
      final all = await readAll();
      final index = all.indexWhere((entry) => entry.id == id);
      if (index >= 0 &&
          expected != null &&
          !_matchesExpected(all[index], expected)) {
        return false;
      }
      if (index == -1) return false;
      if (all[index].status == MemoryStatus.archived) {
        _stripReverseRelatedIds(all, id);
        await writeAll(all);
        return true;
      }
      all[index] = all[index].copyWith(
        status: MemoryStatus.archived,
        updatedAt: DateTime.now().toUtc(),
      );
      _stripReverseRelatedIds(all, id);
      await writeAll(all);
      _recordMutation('archived', id, entry: all[index]);
      return true;
    });
  }

  Future<bool> restore(String id) {
    return runExclusive(() async {
      final all = await readAll();
      final index = all.indexWhere((entry) => entry.id == id);
      if (index == -1) return false;
      if (all[index].status == MemoryStatus.active) return true;
      all[index] = all[index].copyWith(
        status: MemoryStatus.active,
        updatedAt: DateTime.now().toUtc(),
      );
      await writeAll(all);
      _recordMutation('restored', id, entry: all[index]);
      return true;
    });
  }

  /// Hard-delete (UI only). Also strips reverse `relatedIds` in the same
  /// write (D-25).
  Future<bool> hardDelete(String id) {
    return runExclusive(() async {
      final all = await readAll();
      final before = all.length;
      all.removeWhere((entry) => entry.id == id);
      if (all.length == before) return false;
      _stripReverseRelatedIds(all, id);
      await writeAll(all);
      _recordMutation('deleted', id);
      return true;
    });
  }

  Future<int> hardDeleteMany(List<String> ids) {
    return runExclusive(() async {
      if (ids.isEmpty) return 0;
      final remove = ids.toSet();
      final all = await readAll();
      final removedIds = [
        for (final entry in all)
          if (remove.contains(entry.id)) entry.id,
      ];
      final before = all.length;
      all.removeWhere((entry) => remove.contains(entry.id));
      final deleted = before - all.length;
      if (deleted == 0) return 0;
      for (final id in remove) {
        _stripReverseRelatedIds(all, id);
      }
      await writeAll(all);
      for (final id in removedIds) {
        _recordMutation('deleted', id);
      }
      return deleted;
    });
  }

  /// Idempotent bidirectional `relatedIds` link (D-25).
  ///
  /// Deliberately leaves `updatedAt` alone: `relatedIds` never reaches the
  /// injected block (§7.2), so bumping the entry date here would change the
  /// snapshot hash and force a pointless full re-injection.
  Future<void> linkBidirectional(String a, String b) {
    return runExclusive(() async {
      if (a == b) return;
      final all = await readAll();
      final indexA = all.indexWhere((entry) => entry.id == a);
      final indexB = all.indexWhere((entry) => entry.id == b);
      if (indexA == -1 || indexB == -1) return;

      var changed = false;
      final entryA = all[indexA];
      final entryB = all[indexB];
      if (!entryA.relatedIds.contains(b)) {
        all[indexA] = entryA.copyWith(relatedIds: [...entryA.relatedIds, b]);
        changed = true;
      }
      if (!entryB.relatedIds.contains(a)) {
        all[indexB] = entryB.copyWith(relatedIds: [...entryB.relatedIds, a]);
        changed = true;
      }
      if (changed) {
        await writeAll(all);
        _lifecycleLogs.record(
          'write',
          'linked',
          fields: {'memoryId': a, 'relatedMemoryId': b},
        );
      }
    });
  }

  /// Hard-deletes assistant-scoped entries whose assistant no longer exists,
  /// cleaning reverse `relatedIds` in the same write.
  Future<int> deleteOrphanAssistantMemories() {
    return runExclusive(() async {
      final assistantIds = await _readAssistantIds();
      final all = await readAll();
      final orphanIds = <String>{
        for (final entry in all)
          if (entry.scope == MemoryScope.assistant &&
              (entry.assistantId == null ||
                  !assistantIds.contains(entry.assistantId)))
            entry.id,
      };
      if (orphanIds.isEmpty) return 0;
      all.removeWhere((entry) => orphanIds.contains(entry.id));
      for (final id in orphanIds) {
        _stripReverseRelatedIds(all, id);
      }
      await writeAll(all);
      for (final id in orphanIds) {
        _recordMutation('orphanDeleted', id);
      }
      return orphanIds.length;
    });
  }

  Future<void> putProfileField(
    String key,
    String value,
    MemorySource source,
  ) async {
    await _putProfileField(key, value, source);
  }

  Future<bool> putDistilledProfileField(
    String key,
    String value, {
    required UserProfileField? expected,
  }) => _putProfileField(
    key,
    value,
    MemorySource.distilled,
    expected: expected,
    checkSnapshot: true,
  );

  Future<bool> _putProfileField(
    String key,
    String value,
    MemorySource source, {
    UserProfileField? expected,
    bool checkSnapshot = false,
  }) {
    return runExclusive(() async {
      if (!UserProfileField.isValidKey(key)) {
        throw ArgumentError.value(key, 'key', 'Invalid profile field key');
      }
      final trimmed = value.trim();
      if (trimmed.isEmpty) {
        throw ArgumentError.value(
          value,
          'value',
          'Empty value clears a field; use removeProfileField',
        );
      }
      final fields = await _readProfileFields();
      final index = fields.indexWhere((field) => field.key == key);
      if (checkSnapshot) {
        final current = index < 0 ? null : fields[index];
        if (current?.source == MemorySource.manual ||
            current?.value == trimmed ||
            current?.updatedAt != expected?.updatedAt ||
            current?.source != expected?.source ||
            current?.value != expected?.value) {
          return false;
        }
      }
      final next = UserProfileField(
        key: key,
        value: trimmed,
        source: source,
        updatedAt: DateTime.now().toUtc(),
      );
      if (index == -1) {
        fields.add(next);
      } else {
        fields[index] = next;
      }
      await _writeProfileFields(fields);
      _lifecycleLogs.record(
        'write',
        'profileWritten',
        fields: {'profileKey': key, 'source': source.name},
      );
      return true;
    });
  }

  Future<bool> removeProfileField(String key) {
    return runExclusive(() async {
      final fields = await _readProfileFields();
      final before = fields.length;
      fields.removeWhere((field) => field.key == key);
      if (fields.length == before) return false;
      await _writeProfileFields(fields);
      _lifecycleLogs.record(
        'write',
        'profileCleared',
        fields: {'profileKey': key},
      );
      return true;
    });
  }

  static void _validateScope(MemoryScope scope, String? assistantId) {
    if (scope == MemoryScope.global && assistantId != null) {
      throw ArgumentError.value(
        assistantId,
        'assistantId',
        'Must be null when scope is global',
      );
    }
    if (scope == MemoryScope.assistant &&
        (assistantId == null || assistantId.isEmpty)) {
      throw ArgumentError.value(
        assistantId,
        'assistantId',
        'Required when scope is assistant',
      );
    }
  }

  static String _newUniqueId(Set<String> taken) {
    var id = MemoryEntry.newId();
    // Random ids collide occasionally; retry rather than fail the write.
    for (var attempt = 0; taken.contains(id) && attempt < 16; attempt++) {
      id = MemoryEntry.newId();
    }
    if (taken.contains(id)) throw StateError('memory_id_collision');
    return id;
  }

  static String _contentKey(
    MemoryScope scope,
    String? assistantId,
    String content,
  ) {
    return '${MemoryEntry.scopeToString(scope)}\u0000${assistantId ?? ''}\u0000'
        '${MemoryEntry.normalizeContent(content)}';
  }

  static void _stripReverseRelatedIds(List<MemoryEntry> all, String targetId) {
    for (var i = 0; i < all.length; i++) {
      final entry = all[i];
      if (!entry.relatedIds.contains(targetId)) continue;
      all[i] = entry.copyWith(
        relatedIds: entry.relatedIds
            .where((id) => id != targetId)
            .toList(growable: false),
      );
    }
  }

  Future<Set<String>> _readAssistantIds() async {
    await preferences.load();
    final raw = preferences.getString(_assistantsKey);
    if (raw == null || raw.isEmpty) return const <String>{};
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return {
        for (final item in decoded)
          if (item is Map && item['id'] is String) item['id'] as String,
      };
    } catch (_) {
      throw StateError('json_blob_store_corrupt:$_assistantsKey');
    }
  }

  Future<List<UserProfileField>> _readProfileFields() async {
    await preferences.load();
    final raw = preferences.getString(_profileKey);
    if (raw == null || raw.isEmpty) return <UserProfileField>[];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return [
        for (final item in decoded)
          UserProfileField.fromPayload((item as Map).cast<String, dynamic>()),
      ];
    } catch (_) {
      throw StateError('json_blob_store_corrupt:$_profileKey');
    }
  }

  Future<void> _writeProfileFields(List<UserProfileField> fields) {
    return preferences.setString(
      _profileKey,
      jsonEncode(fields.map((field) => field.toPayload()).toList()),
    );
  }
}
