import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../../../core/models/chat_input_data.dart';

@immutable
class BorzoiReaction {
  const BorzoiReaction(
    this.session,
    this.level,
    this.caption,
    this.rated,
    this.fullText,
  );
  final String fullText;
  final bool rated;
  final String session;
  final int level;
  final String caption;

  static BorzoiReaction? parse(
    String session,
    String text, {
    bool evaluate = true,
  }) {
    final line = text.trim().split('\n').first.replaceAll('**', '').trim();
    if (line.isEmpty) return null;
    final match = !evaluate
        ? null
        : RegExp(
            r'^🐾️?\s*([0-5])\s*[/／]\s*5\s*(?:[·:：—-]\s*|\s+)(.+)$',
          ).firstMatch(line);
    final short = (match?.group(2) ?? line).trim().characters;
    final caption = short.length > 64 ? '${short.take(63)}…' : short.toString();
    return BorzoiReaction(
      session,
      int.parse(match?.group(1) ?? '0'),
      caption,
      match != null,
      text.trim(),
    );
  }
}

typedef BorzoiTarget = ({
  String chat,
  String provider,
  String model,
  String? assistant,
});

/// Only persist an image for the destination confirmed at session start.
class BorzoiCapture {
  BorzoiCapture({
    required this.destination,
    required this.directory,
    required this.send,
  });

  final BorzoiTarget? Function() destination;
  final Future<Directory> Function() directory;
  final Future<ChatInputSubmissionResult> Function(ChatInputData) send;
  BorzoiTarget? _target;
  String? _session;
  bool _sending = false;
  String? _latestImage;
  String? _replyId;
  bool _evaluate = true;

  // Match queued sends by their original path, then only accept the actual
  // assistant turn created for that input. A newer capture supersedes it.
  void started(ChatInputData input, String id) {
    if (_latestImage == null || !input.imagePaths.contains(_latestImage)) {
      return;
    }
    _latestImage = null;
    _replyId = id;
  }

  BorzoiReaction? finished(String chat, String id, String text) {
    if (id != _replyId || chat != _target?.chat) return null;
    _replyId = null;
    if (_session == null || destination() != _target) return null;
    return BorzoiReaction.parse(_session!, text, evaluate: _evaluate);
  }

  String bind(BorzoiTarget target) {
    clear();
    _target = target;
    return _session = DateTime.now().microsecondsSinceEpoch.toString();
  }

  void clear() {
    _latestImage = null;
    _replyId = null;
    _session = null;
    _target = null;
  }

  Future<String> receive(
    String session,
    Uint8List bytes,
    String prompt, {
    bool evaluate = true,
  }) async {
    bool valid() =>
        _session == session && _target != null && destination() == _target;
    if (!valid()) return 'changed';
    if (_sending) return 'busy';
    if (bytes.isEmpty) return 'failed';
    _sending = true;
    File? pending;
    try {
      final folder = await directory();
      await folder.create(recursive: true);
      final file = File(
        '${folder.path}/borzoi_${DateTime.now().microsecondsSinceEpoch}.jpg',
      );
      await file.create(exclusive: true);
      pending = file;
      await file.writeAsBytes(bytes, flush: true);
      if (!valid()) return 'changed';
      _latestImage = file.path;
      _evaluate = evaluate;
      _replyId = null;
      final result = await send(
        ChatInputData(
          text: prompt,
          imagePaths: [file.path],
          skipMemoryRecall: true,
        ),
      );
      if (result == ChatInputSubmissionResult.rejected) return 'failed';
      pending = null;
      return result.name;
    } finally {
      _sending = false;
      if (pending != null) {
        if (_latestImage == pending.path) _latestImage = null;
        try {
          await pending.delete();
        } on FileSystemException {
          /* best effort */
        }
      }
    }
  }
}
