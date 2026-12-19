import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'request_logger.dart';

/// A bounded, serialized local JSONL stream. Producers own the record schema.
class LocalEventLog {
  LocalEventLog(this._prefix, {Future<Directory> Function()? directory})
    : _directory = directory ?? RequestLogger.logDirectory;

  static const _maxSegmentBytes = 512 * 1024;
  static const _maxBytes = 8 * 1024 * 1024;
  static const _retention = Duration(days: 35);

  final String _prefix;
  final Future<Directory> Function() _directory;
  Future<void> _queue = Future.value();
  int _pending = 0;
  File? _active;
  int _activeBytes = 0;
  String? _activeDay;
  late final _fileName = RegExp(
    '^${RegExp.escape(_prefix)}'
    r'-\d{4}-\d{2}-\d{2}-\d+\.jsonl$',
  );

  bool _owns(File file) => _fileName.hasMatch(file.uri.pathSegments.last);

  void record(Map<String, Object?> Function(DateTime time) encode) {
    if (_pending >= 128) return;
    final time = DateTime.now().toUtc();
    _pending++;
    _queue = _queue.then((_) async {
      try {
        await _append(time, encode(time));
      } catch (_) {
        _active = null;
      } finally {
        _pending--;
      }
    });
  }

  Future<void> _append(DateTime time, Map<String, dynamic> row) async {
    final bytes = utf8.encode('${jsonEncode(row)}\n');
    if (bytes.length > _maxSegmentBytes) return;
    final day = time.toIso8601String().substring(0, 10);
    if (_active == null ||
        _activeDay != day ||
        _activeBytes + bytes.length > _maxSegmentBytes) {
      final directory = await _directory();
      await directory.create(recursive: true);
      await _prune(directory, time, _maxBytes - _maxSegmentBytes);
      var segment = 0;
      var file = File('${directory.path}/$_prefix-$day-$segment.jsonl');
      while (await file.exists() &&
          await file.length() + bytes.length > _maxSegmentBytes) {
        segment++;
        file = File('${directory.path}/$_prefix-$day-$segment.jsonl');
      }
      _active = file;
      _activeBytes = await file.exists() ? await file.length() : 0;
      _activeDay = day;
    }
    await _active!.writeAsBytes(bytes, mode: FileMode.append);
    _activeBytes += bytes.length;
  }

  Future<List<Map<String, dynamic>>> read() => _serialize(() async {
    final directory = await _directory();
    if (!await directory.exists()) return [];
    await _prune(directory, DateTime.now(), _maxBytes);
    if (_active != null && !await _active!.exists()) _active = null;
    final rows = <({DateTime time, Map<String, dynamic> data})>[];
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is! File || !_owns(entry)) continue;
      if (await entry.length() > _maxSegmentBytes) continue;
      final lines = entry
          .openRead()
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter());
      await for (final line in lines) {
        try {
          final row = jsonDecode(line);
          if (row is Map<String, dynamic> &&
              row['v'] == 1 &&
              row['time'] is String) {
            final time = DateTime.tryParse(row['time'] as String);
            if (time != null) rows.add((time: time, data: row));
          }
        } on FormatException {
          // A partial final write should not hide other records.
        }
      }
    }
    rows.sort((a, b) => b.time.compareTo(a.time));
    return [for (final row in rows) row.data];
  });

  Future<void> clear() => _serialize(() async {
    _active = null;
    final directory = await _directory();
    if (!await directory.exists()) return;
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is File && _owns(entry)) await entry.delete();
    }
  });

  Future<T> _serialize<T>(Future<T> Function() action) {
    final next = _queue.then((_) => action());
    _queue = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> _prune(Directory directory, DateTime now, int limit) =>
      RequestLogger.pruneLogFiles(
        directory,
        include: _owns,
        cutoff: now.subtract(_retention),
        maxBytes: limit,
      );
}
