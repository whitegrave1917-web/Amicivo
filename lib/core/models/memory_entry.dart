import 'dart:math';

enum MemoryScope { global, assistant }

enum MemoryType { identity, workflow, voice, instruction }

enum MemoryStatus { active, archived }

enum MemorySource { manual, tool, extracted, distilled }

enum MemoryImportance { low, normal, high }

enum MemoryStability { stable, variable, temporary }

/// Optional facts about a memory. Source IDs identify its original evidence
/// and may outlive the conversation. They are not database foreign keys.
class MemoryMetadata {
  const MemoryMetadata({
    this.sourceConversationId,
    this.sourceMessageId,
    this.importance,
    this.manualImportance,
    this.stability,
    this.lastVerifiedAt,
  });

  final String? sourceConversationId;
  final String? sourceMessageId;
  final MemoryImportance? importance;
  final MemoryImportance? manualImportance;
  MemoryImportance? get effectiveImportance => manualImportance ?? importance;
  final MemoryStability? stability;
  final DateTime? lastVerifiedAt;

  Map<String, dynamic> toPayload() => {
    if (sourceConversationId != null)
      'sourceConversationId': sourceConversationId,
    if (sourceMessageId != null) 'sourceMessageId': sourceMessageId,
    if (importance != null) 'importance': importance!.name,
    if (manualImportance != null) 'manualImportance': manualImportance!.name,
    if (stability != null) 'stability': stability!.name,
    if (lastVerifiedAt != null)
      'lastVerifiedAt': lastVerifiedAt!.microsecondsSinceEpoch,
  };

  static MemoryMetadata fromPayload(Object? value) {
    if (value is! Map) return const MemoryMetadata();
    return MemoryMetadata(
      sourceConversationId: _readId(value['sourceConversationId']),
      sourceMessageId: _readId(value['sourceMessageId']),
      importance: _readEnum(MemoryImportance.values, value['importance']),
      manualImportance: _readEnum(
        MemoryImportance.values,
        value['manualImportance'],
      ),
      stability: _readEnum(MemoryStability.values, value['stability']),
      lastVerifiedAt: switch (value['lastVerifiedAt']) {
        final int micros when micros.abs() <= 8640000000000000000 =>
          DateTime.fromMicrosecondsSinceEpoch(micros, isUtc: true),
        _ => null,
      },
    );
  }

  static String? _readId(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;

  static T? _readEnum<T extends Enum>(List<T> values, Object? name) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return null;
  }

  MemoryMetadata withManualImportance(MemoryImportance? value) =>
      MemoryMetadata(
        sourceConversationId: sourceConversationId,
        sourceMessageId: sourceMessageId,
        importance: importance,
        manualImportance: value,
        stability: stability,
        lastVerifiedAt: lastVerifiedAt,
      );

  MemoryMetadata withoutVerification() => MemoryMetadata(
    sourceConversationId: sourceConversationId,
    sourceMessageId: sourceMessageId,
    importance: importance,
    manualImportance: manualImportance,
    stability: stability,
  );

  /// The organizer can suggest labels, while provenance and verification
  /// come from the application or the user.
  MemoryMetadata withClassification(MemoryMetadata labels) => MemoryMetadata(
    sourceConversationId: sourceConversationId,
    sourceMessageId: sourceMessageId,
    importance: labels.importance ?? importance,
    manualImportance: manualImportance,
    stability: labels.stability ?? stability,
    lastVerifiedAt: lastVerifiedAt,
  );
}

class MemoryEntry {
  final String id;
  final MemoryScope scope;
  final String? assistantId;
  final MemoryType type;
  final MemoryStatus status;
  final bool pinned;
  final String content;
  final MemorySource source;
  final MemoryMetadata metadata;
  final List<String> relatedIds;
  final List<String> migrationIds;
  final DateTime createdAt;
  final DateTime updatedAt;

  const MemoryEntry({
    required this.id,
    required this.scope,
    this.assistantId,
    required this.type,
    this.status = MemoryStatus.active,
    this.pinned = false,
    required this.content,
    this.source = MemorySource.manual,
    this.metadata = const MemoryMetadata(),
    this.relatedIds = const <String>[],
    this.migrationIds = const <String>[],
    required this.createdAt,
    required this.updatedAt,
  });

  MemoryEntry copyWith({
    String? id,
    MemoryScope? scope,
    String? assistantId,
    MemoryType? type,
    MemoryStatus? status,
    bool? pinned,
    String? content,
    MemorySource? source,
    MemoryMetadata? metadata,
    List<String>? relatedIds,
    List<String>? migrationIds,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool clearAssistantId = false,
  }) => MemoryEntry(
    id: id ?? this.id,
    scope: scope ?? this.scope,
    assistantId: clearAssistantId ? null : (assistantId ?? this.assistantId),
    type: type ?? this.type,
    status: status ?? this.status,
    pinned: pinned ?? this.pinned,
    content: content ?? this.content,
    source: source ?? this.source,
    metadata:
        metadata ??
        (content != null && content != this.content
            ? this.metadata.withoutVerification()
            : this.metadata),
    relatedIds: relatedIds ?? this.relatedIds,
    migrationIds: migrationIds ?? this.migrationIds,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, dynamic> toPayload() => {
    'id': id,
    'scope': scopeToString(scope),
    'assistantId': assistantId,
    'type': typeToString(type),
    'status': statusToString(status),
    if (pinned) 'pinned': true,
    'content': content,
    'source': sourceToString(source),
    if (metadata.toPayload() case final values when values.isNotEmpty)
      'metadata': values,
    'relatedIds': relatedIds,
    if (migrationIds.isNotEmpty) 'migrationIds': migrationIds,
    'createdAt': createdAt.microsecondsSinceEpoch,
    'updatedAt': updatedAt.microsecondsSinceEpoch,
  };

  static MemoryEntry fromPayload(Map<String, dynamic> json) {
    final scope = scopeFromString(json['scope'] as String);
    return MemoryEntry(
      id: json['id'] as String,
      scope: scope,
      pinned: json['pinned'] == true,
      assistantId: json['assistantId'] as String?,
      type: typeFromString(json['type'] as String),
      status: statusFromString((json['status'] as String?) ?? 'active'),
      content: json['content'] as String,
      source: sourceFromString((json['source'] as String?) ?? 'manual'),
      metadata: MemoryMetadata.fromPayload(json['metadata']),
      relatedIds:
          (json['relatedIds'] as List?)?.cast<String>() ?? const <String>[],
      migrationIds:
          (json['migrationIds'] as List?)?.cast<String>() ?? const <String>[],
      createdAt: DateTime.fromMicrosecondsSinceEpoch(
        (json['createdAt'] as num).toInt(),
      ),
      updatedAt: DateTime.fromMicrosecondsSinceEpoch(
        (json['updatedAt'] as num).toInt(),
      ),
    );
  }

  /// Trim, collapse every whitespace run to a single space, then lowercase.
  static String normalizeContent(String content) {
    return content.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  }

  /// Alphabet: `0123456789abcdef` (8 hex chars after `mem_`).
  static String newId([Random? random]) {
    final rng = random ?? Random.secure();
    const alphabet = '0123456789abcdef';
    final buf = StringBuffer('mem_');
    for (var i = 0; i < 8; i++) {
      buf.write(alphabet[rng.nextInt(alphabet.length)]);
    }
    return buf.toString();
  }

  static String scopeToString(MemoryScope scope) {
    switch (scope) {
      case MemoryScope.global:
        return 'global';
      case MemoryScope.assistant:
        return 'assistant';
    }
  }

  static MemoryScope scopeFromString(String value) {
    switch (value) {
      case 'global':
        return MemoryScope.global;
      case 'assistant':
        return MemoryScope.assistant;
      default:
        throw FormatException('Unknown MemoryScope: $value');
    }
  }

  static String typeToString(MemoryType type) {
    switch (type) {
      case MemoryType.identity:
        return 'identity';
      case MemoryType.workflow:
        return 'workflow';
      case MemoryType.voice:
        return 'voice';
      case MemoryType.instruction:
        return 'instruction';
    }
  }

  static MemoryType typeFromString(String value) {
    switch (value) {
      case 'identity':
        return MemoryType.identity;
      case 'workflow':
        return MemoryType.workflow;
      case 'voice':
        return MemoryType.voice;
      case 'instruction':
        return MemoryType.instruction;
      default:
        throw FormatException('Unknown MemoryType: $value');
    }
  }

  static String statusToString(MemoryStatus status) {
    switch (status) {
      case MemoryStatus.active:
        return 'active';
      case MemoryStatus.archived:
        return 'archived';
    }
  }

  static MemoryStatus statusFromString(String value) {
    switch (value) {
      case 'active':
        return MemoryStatus.active;
      case 'archived':
        return MemoryStatus.archived;
      default:
        throw FormatException('Unknown MemoryStatus: $value');
    }
  }

  static String sourceToString(MemorySource source) {
    switch (source) {
      case MemorySource.manual:
        return 'manual';
      case MemorySource.tool:
        return 'tool';
      case MemorySource.extracted:
        return 'extracted';
      case MemorySource.distilled:
        return 'distilled';
    }
  }

  static MemorySource sourceFromString(String value) {
    switch (value) {
      case 'manual':
        return MemorySource.manual;
      case 'tool':
        return MemorySource.tool;
      case 'extracted':
        return MemorySource.extracted;
      case 'distilled':
        return MemorySource.distilled;
      default:
        throw FormatException('Unknown MemorySource: $value');
    }
  }
}
