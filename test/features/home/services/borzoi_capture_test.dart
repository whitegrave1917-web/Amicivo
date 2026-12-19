import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:Cuplivo/core/models/chat_input_data.dart';
import 'package:Cuplivo/features/home/services/borzoi_capture.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const target = (chat: 'a', provider: 'p', model: 'm', assistant: 'dog');
  final jpeg = Uint8List.fromList([255, 216, 255, 217]);
  late Directory root;
  late BorzoiCapture pet;
  late String session;
  late BorzoiTarget? current;
  late List<ChatInputData> calls;
  late ChatInputSubmissionResult result;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('borzoi_test_');
    current = target;
    calls = [];
    result = ChatInputSubmissionResult.sent;
    pet = BorzoiCapture(
      destination: () => current,
      directory: () async => root,
      send: (input) async {
        calls.add(input);
        return result;
      },
    );
    session = pet.bind(target);
  });
  tearDown(() async => root.delete(recursive: true));

  for (final status in ChatInputSubmissionResult.values) {
    test('image submission ${status.name}', () async {
      result = status;
      final rejected = status == ChatInputSubmissionResult.rejected;
      expect(
        await pet.receive(session, jpeg, '汪'),
        rejected ? 'failed' : status.name,
      );
      final input = calls.single;
      expect(input.text, '汪');
      expect(input.skipMemoryRecall, isTrue);
      expect(const ChatInputData(text: '汪').skipMemoryRecall, isFalse);
      expect(input.draftSubmission, isNull);
      final file = File(input.imagePaths.single);
      expect(await file.exists(), !rejected);
      if (!rejected) expect(await file.readAsBytes(), jpeg);
    });
  }

  test('queued answer ignores score-like text', () async {
    result = ChatInputSubmissionResult.queued;
    await pet.receive(session, jpeg, 'translate', evaluate: false);
    pet.started(calls.single, 'reply');
    final reaction = pet.finished('a', 'reply', '🐾 5/5 · text\nmore')!;
    expect(reaction.rated, isFalse);
    expect(reaction.fullText, '🐾 5/5 · text\nmore');
  });

  test('only a queued screenshot reply can react, once', () async {
    result = ChatInputSubmissionResult.queued;
    await pet.receive(session, jpeg, 'a');
    pet.started(const ChatInputData(text: 'other'), 'wrong');
    expect(pet.finished('a', 'wrong', '🐾 5/5 · no'), isNull);
    pet.started(calls.single, 'right');
    expect(pet.finished('b', 'right', 'wrong'), isNull);
    final reaction = pet.finished('a', 'right', '**🐾 4/5 · 好离谱**\n详细分析')!;
    expect(reaction.caption, '好离谱');
    expect(reaction.fullText, '**🐾 4/5 · 好离谱**\n详细分析');
    expect(reaction.level, 4);
    expect(reaction.session, session);
    expect(pet.finished('a', 'right', 'duplicate'), isNull);
  });

  test('old replies suppressed after a new session or capture', () async {
    await pet.receive(session, jpeg, 'a');
    pet.started(calls.first, 'one');
    await pet.receive(session, jpeg, 'b');
    expect(pet.finished('a', 'one', 'late'), isNull);
    pet.started(calls.last, 'two');
    pet.bind(target);
    expect(pet.finished('a', 'two', 'late'), isNull);
  });

  test('bounded levels and quiet fallback for unstructured replies', () {
    for (var i = 0; i <= 5; i++) {
      expect(BorzoiReaction.parse(session, '🐾 $i/5 · ok')!.level, i);
    }
    expect(BorzoiReaction.parse(session, '🐾 9/5 · no')!.level, 0);
    expect(BorzoiReaction.parse(session, 'hello\n🐾 5/5 · no')!.level, 0);
    expect(BorzoiReaction.parse(session, '  '), isNull);
    expect(BorzoiReaction.parse(session, '🐾 0/5 · 正常')!.rated, isTrue);
    expect(BorzoiReaction.parse(session, '🐾 3／5 有点怪')!.level, 3);
    expect(BorzoiReaction.parse(session, '未评分')!.rated, isFalse);
    expect(BorzoiReaction.parse(session, 'a' * 100)!.caption.length, 64);
  });

  test('unbound, stale and changed sessions cannot submit', () async {
    expect(await pet.receive('expired', jpeg, 'a'), 'changed');
    current = (chat: 'b', provider: 'p', model: 'm', assistant: 'dog');
    expect(await pet.receive(session, jpeg, 'a'), 'changed');
    current = (chat: 'a', provider: 'p', model: 'other', assistant: 'dog');
    expect(await pet.receive(session, jpeg, 'a'), 'changed');
    current = target;
    pet.clear();
    expect(await pet.receive(session, jpeg, 'a'), 'changed');
    expect(calls, isEmpty);
    expect(root.listSync(), isEmpty);
  });

  test('double tap and switch during write do not leak images', () async {
    final ready = Completer<Directory>();
    pet = BorzoiCapture(
      destination: () => current,
      directory: () => ready.future,
      send: (_) => fail('must not send'),
    );
    session = pet.bind(target);
    final first = pet.receive(session, jpeg, 'a');
    expect(await pet.receive(session, jpeg, 'b'), 'busy');
    current = null;
    ready.complete(root);
    expect(await first, 'changed');
    expect(root.listSync(), isEmpty);
  });
}
