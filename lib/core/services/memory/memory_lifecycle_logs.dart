import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../network/local_event_log.dart';

/// Device-local diagnostics. Event producers pass only IDs, digests and
/// implementation-defined status fields.
class MemoryLifecycleLogs {
  MemoryLifecycleLogs({Future<Directory> Function()? directory})
    : _log = LocalEventLog('memory-lifecycle', directory: directory);

  static final instance = MemoryLifecycleLogs();
  final LocalEventLog _log;

  static String textHash(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  void record(
    String category,
    String event, {
    Map<String, Object?> fields = const {},
  }) => _log.record(
    (time) => {
      ...fields,
      'v': 1,
      'time': time.toIso8601String(),
      'category': category,
      'event': event,
    },
  );

  Future<List<Map<String, dynamic>>> read() => _log.read();

  Future<void> clear() => _log.clear();
}
