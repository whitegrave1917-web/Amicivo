import 'dart:io';
import 'dart:math';

import 'package:Cuplivo/core/models/chat_message.dart';
import 'package:Cuplivo/core/providers/settings_provider.dart';
import 'package:Cuplivo/core/services/api/embedding/embedding_api_service.dart';
import 'package:Cuplivo/core/services/memory/memory_retriever_config.dart';
import 'package:Cuplivo/core/services/memory/memory_vector_index.dart';
import 'package:Cuplivo/features/home/services/chat_memory_recall.dart';
import 'package:flutter_test/flutter_test.dart';

// Fictional fixtures only. The opt-in live run takes credentials from its environment.
const _docs = [
  '用户最爱吃芒果味冰淇淋。',
  '用户喜欢喝不加糖的冰美式。',
  '用户养的边牧叫豆包。',
  '用户的猫叫核桃。',
  '用户做意面时不能放奶酪。',
  '用户常用的绘画软件是 Krita。',
  '用户习惯在 Linux 系统上写代码。',
  '用户希望收到的会议纪要先列待办，再写讨论过程。',
  '用户的个人网站部署在家里的服务器上。',
  '用户每周三晚上上西班牙语课。',
];
typedef _Case = ({String text, String previous, int? expected});
final _cases = <_Case>[
  (text: '我喜欢什么口味的冰淇淋？', previous: '', expected: 0),
  (text: '帮我按平常的习惯点一杯咖啡。', previous: '', expected: 1),
  (text: '我家狗叫什么？', previous: '路由器的网络出问题了。', expected: 2),
  (text: '叫什么来着？', previous: '我想给我家猫买个刻名字的项圈。', expected: 3),
  (text: '按我平时的饮食限制给个意面配方。', previous: '', expected: 4),
  (text: '给我画画用的那个软件装个笔刷。', previous: '', expected: 5),
  (text: '我开发用什么系统？', previous: '咖啡豆的烘焙程度怎么选？', expected: 6),
  (text: '会议记录照我惯用的格式整理一下。', previous: '', expected: 7),
  (text: '我自己的站点跑在哪里来着？', previous: '', expected: 8),
  (text: '我一般星期几去学西语？', previous: '', expected: 9),
  (
    text: '${'讨论了很多会议纪要格式和服务器的部署流程。' * 28}换个话题，我家小狗的名字是什么？',
    previous: '',
    expected: 2,
  ),
  (
    text:
        '我喜欢哪种冰淇淋？下面是无关的调试输出。\n${'compile task completed successfully\n' * 18}',
    previous: '',
    expected: 0,
  ),
  (
    text: '${'今天出门走了好多路。' * 18}我用什么软件画画？${'外面一直在下雨。' * 30}',
    previous: '',
    expected: 5,
  ),
  (text: '冰淇淋为什么会融化？', previous: '', expected: null),
  (text: '猫和狗的听觉有什么不同？', previous: '', expected: null),
  (text: '介绍一下 Linux 的发展历史。', previous: '', expected: null),
  (text: '西班牙语的动词有几种变位？', previous: '', expected: null),
  (text: '把 hello 翻译成中文。', previous: '', expected: null),
  (text: '好，谢谢啦！', previous: '明天再聊我家的狗。', expected: null),
  (text: '太阳距离地球有多远？', previous: '', expected: null),
  (text: '之前说的我最爱的雪糕是哪一种？', previous: '', expected: 0),
  (text: '我喝咖啡平时加不加糖？', previous: '', expected: 1),
  (text: '我家的边牧叫什么名字？', previous: '', expected: 2),
  (text: '我家猫叫什么名字？', previous: '', expected: 3),
  (text: '我上次提过意大利面里有什么配料要避开？', previous: '', expected: 4),
  (text: '我平常用哪个绘图工具？', previous: '', expected: 5),
  (text: '按我的常用开发环境给出安装命令。', previous: '', expected: 6),
  (text: '我的会议纪要习惯把什么放在开头？', previous: '', expected: 7),
  (text: '我之前把个人网站部署到哪里了？', previous: '', expected: 8),
  (text: '我一周里哪一天有西班牙语课？', previous: '', expected: 9),
  (
    text: 'Which flavor of ice cream do I usually get?',
    previous: '',
    expected: 0,
  ),
  (text: '我那杯 coffee 是 hot 还是 iced？', previous: '', expected: 1),
  (text: 'What is my dog called?', previous: '', expected: 2),
  (text: '那它叫啥？', previous: '帮我想想给我家猫的生日礼物。', expected: 3),
  (text: '这个我能加吗？', previous: '我做意面时打算加一点奶酪。', expected: 4),
  (
    text: '${'日志已经复制完了，等待后续排查。' * 34}另外之前我常用的画画软件叫什么？',
    previous: '',
    expected: 5,
  ),
  (text: '${'先不讨论旅行的计划了。' * 20}请按我平时写代码用的操作系统给出命令', previous: '', expected: 6),
  (
    text: '我偏好的会议记录排版是什么？\n${'第十一节 参会情况及讨论内容。' * 40}',
    previous: '',
    expected: 7,
  ),
  (text: '${'先放下甜品推荐的话题。' * 18}我自己的站是用家里的机器托管的吗？', previous: '', expected: 8),
  (text: '原定哪天来着？', previous: '这周的西班牙语课我要请假。', expected: 9),
  (text: '冰美式和冷萃的区别是什么？', previous: '', expected: null),
  (text: '边牧一般多久需要洗一次澡？', previous: '', expected: null),
  (text: '讲讲 Krita 的开源历史。', previous: '', expected: null),
  (text: '怎么用旧电脑搭家庭服务器？', previous: '', expected: null),
  (text: '推荐一款意面。', previous: '', expected: 4),
  (text: '翻译成英语：我今天心情很好。', previous: '', expected: null),
  (text: '为什么海水是咸的？', previous: '', expected: null),
  (text: '请帮我检查这段 JSON 的括号。', previous: '', expected: null),
  (text: '晚安啦。', previous: '', expected: null),
  (text: '怎么算圆锥体积？', previous: '', expected: null),
];

// Keep the v26 control independent of the current implementation.
String _baseline(_Case c) {
  final input = String.fromCharCodes(c.text.trim().runes.take(480));
  final previous = String.fromCharCodes(c.previous.trim().runes.take(96));
  return input.runes.length <= 12 && previous.isNotEmpty && input != previous
      ? '$input\n$previous'
      : input;
}

String _compact(_Case c) {
  final messages = [
    for (final text in [if (c.previous.isNotEmpty) c.previous, c.text])
      ChatMessage(role: 'user', conversationId: 'fixture', content: text),
  ];
  return quickMemoryQuery(messages, messages.length - 1);
}

// Split at punctuation and common function words, not topic dictionaries.
// Keep meaningful phrases intact (including negation), prioritizing questions.
String _keywords(_Case c) {
  final input = _compact(c);
  final clauses = input.split(RegExp(r'(?<=[。！？!?，,；;\n])'));
  final phrases = <String>{};
  final separators = RegExp(
    r'(?:请问|能不能|帮我|是什么|什么|哪个|那种|来着|一下|还是|然后|我家(?=[\u3400-\u9fff]{2}的)|我的|[吗呢呀啊吧的了我]|[^\u3400-\u9fffA-Za-z0-9+#.-]+)',
  );
  for (final question in [true, false]) {
    for (final clause in clauses.reversed) {
      if (RegExp(r'[?？]$').hasMatch(clause) != question) continue;
      for (final part in clause.split(separators)) {
        if (part.length < 2 ||
            part.length > 24 ||
            !RegExp(r'[\u3400-\u9fffA-Za-z]').hasMatch(part)) {
          continue;
        }
        phrases.add(part);
      }
      if (question && phrases.length >= 2) break;
    }
    if (phrases.length >= 2) break;
  }
  return phrases.isEmpty ? input : phrases.take(6).join(' ');
}

// Optional associations for general questions, keyed by fixture text.
const _background = <String, Set<int>>{
  '冰美式和冷萃的区别是什么？': {1},
  '边牧一般多久需要洗一次澡？': {2},
  '讲讲 Krita 的开源历史。': {5},
  '怎么用旧电脑搭家庭服务器？': {8},
  '冰淇淋为什么会融化？': {0},
  '猫和狗的听觉有什么不同？': {2, 3},
  '介绍一下 Linux 的发展历史。': {6},
  '西班牙语的动词有几种变位？': {9},
};
typedef _Row = ({int? expected, Set<int> background, List<double> scores});
double _mean(List<double> values) =>
    values.reduce((a, b) => a + b) / values.length;
String _fmt(double n) => n.toStringAsFixed(3);
({int hits, int associated, int wrong, int falseTriggers}) _measure(
  List<_Row> rows,
  double threshold,
) {
  var hits = 0, associated = 0, wrong = 0, falseTriggers = 0;
  for (final row in rows) {
    final ids = [
      for (var i = 0; i < row.scores.length; i++)
        if (row.scores[i] >= threshold) i,
    ]..sort((i, j) => row.scores[j].compareTo(row.scores[i]));
    final top = ids.take(const MemoryRetrieverConfig().fast.maxResults);
    if (top.contains(row.expected)) hits++;
    associated += top.where(row.background.contains).length;
    wrong += top
        .where((i) => i != row.expected && !row.background.contains(i))
        .length;
    if (row.expected == null && row.background.isEmpty && top.isNotEmpty) {
      falseTriggers++;
    }
  }
  return (
    hits: hits,
    associated: associated,
    wrong: wrong,
    falseTriggers: falseTriggers,
  );
}

void _report(String label, List<_Row> rows) {
  final positives = [
    for (final row in rows)
      if (row.expected != null) row.scores[row.expected!],
  ];
  final optional = [
    for (final row in rows)
      for (final i in row.background) row.scores[i],
  ];
  final negatives = [
    for (final row in rows)
      for (var i = 0; i < row.scores.length; i++)
        if (i != row.expected && !row.background.contains(i)) row.scores[i],
  ];
  final noise = [
    for (final row in rows)
      if (row.expected == null && row.background.isEmpty)
        row.scores.reduce(max),
  ];
  // ignore: avoid_print
  print(
    '$label relevant mean=${_fmt(_mean(positives))} background mean=${_fmt(_mean(optional))} unrelated mean=${_fmt(_mean(negatives))} negative-query best mean=${_fmt(_mean(noise))}',
  );
  for (final t in [0.50, 0.55, 0.60, 0.65, 0.70, 0.75, 0.80, 0.85]) {
    final r = _measure(rows, t);
    // ignore: avoid_print
    print(
      '$label >=$t top5 hits=${r.hits}/${positives.length} background=${r.associated}/${optional.length} unrelated items=${r.wrong} false triggers=${r.falseTriggers}/${noise.length}',
    );
  }
}

void main() {
  test(
    'controlled cosine scores include below-threshold and negative pairs',
    () {
      double score(double x) =>
          MemoryVectorIndex.cosineSimilarity([1, 0], [x, sqrt(1 - x * x)]);
      final rows = <_Row>[
        (expected: 0, background: <int>{}, scores: [score(.67), score(-.2)]),
        (expected: null, background: <int>{}, scores: [score(.62), score(.1)]),
      ];
      expect(_mean(rows.first.scores), closeTo(.235, 1e-9));
      expect(_measure(rows, .8), (
        hits: 0,
        associated: 0,
        wrong: 0,
        falseTriggers: 0,
      ));
      expect(_measure(rows, .65), (
        hits: 1,
        associated: 0,
        wrong: 0,
        falseTriggers: 0,
      ));
      expect(_measure(rows, .6), (
        hits: 1,
        associated: 0,
        wrong: 1,
        falseTriggers: 1,
      ));
      expect(
        _measure([
          (expected: 0, background: <int>{}, scores: [.65]),
        ], .65).hits,
        1,
      );
      expect(
        _measure([
          (
            expected: 0,
            background: <int>{},
            scores: [.61, .7, .8, .9, .95, .99],
          ),
        ], .6).hits,
        0,
      );
    },
  );
  test('related background counts separately from distracting matches', () {
    expect(
      _cases.where((c) => _background.containsKey(c.text)).length,
      _background.length,
    );
    final rows = <_Row>[
      (expected: 0, background: <int>{}, scores: [.76, .1]),
      (expected: null, background: {0}, scores: [.66, .61]),
      (expected: null, background: <int>{}, scores: [.4, .3]),
    ];
    expect(_measure(rows, .65), (
      hits: 1,
      associated: 1,
      wrong: 0,
      falseTriggers: 0,
    ));
    expect(_measure(rows, .60), (
      hits: 1,
      associated: 1,
      wrong: 1,
      falseTriggers: 0,
    ));
    _report('synthetic only', rows);
  });
  test(
    'compare current query and local compact variant without sending text',
    () {
      expect(_baseline(_cases[10]), isNot(contains('小狗')));
      expect(_compact(_cases[10]), contains('小狗'));
      expect(_compact(_cases[11]), contains('冰淇淋'));
      expect(_compact(_cases[12]), contains('画画'));
      expect(_compact(_cases[3]), contains('我家猫'));
      expect(_cases, hasLength(50));
      for (final c in _cases) {
        expect(_compact(c).runes.length, lessThanOrEqualTo(120));
      }
      expect(_keywords(_cases[0]), contains('冰淇淋'));
      expect(_keywords(_cases[10]), contains('小狗'));
      expect(_keywords(_cases[10]), isNot(contains('服务器')));
      expect(_keywords(_cases[11]), contains('冰淇淋'));
      expect(_keywords(_cases[12]), contains('画画'));
      expect(
        _keywords((text: '我不喜欢加糖的咖啡。', previous: '', expected: null)),
        contains('不喜欢'),
      );
      for (final build in [_baseline, _compact, _keywords]) {
        final lengths = [
          for (final c in _cases) build(c).runes.length.toDouble(),
        ];
        // ignore: avoid_print
        print(
          'Query lengths: mean=${_fmt(_mean(lengths))} max=${lengths.reduce(max)}',
        );
      }
    },
  );

  // Explicit opt-in only. Set AMICIVO_BENCH_LIVE=1, AMICIVO_BENCH_URL
  // (OpenAI-compatible base URL), AMICIVO_BENCH_MODEL and AMICIVO_BENCH_KEY.
  final env = Platform.environment;
  test(
    'live embedding threshold sweep on fictional fixtures',
    () async {
      final url = Uri.parse(env['AMICIVO_BENCH_URL']!);
      expect(url.scheme, 'https');
      final id = env['AMICIVO_BENCH_MODEL']!;
      final provider = ProviderConfig(
        id: 'bench',
        name: 'bench',
        enabled: true,
        apiKey: env['AMICIVO_BENCH_KEY']!,
        baseUrl: url.toString(),
        providerType: ProviderKind.openai,
        models: [id],
        modelOverrides: {
          id: {'type': 'embedding'},
        },
      );
      Future<List<List<double>>> embed(
        List<String> inputs,
        EmbeddingTask task,
      ) async {
        final result = await EmbeddingApiService.embed(
          config: provider,
          modelId: id,
          inputs: inputs,
          task: task,
        );
        expect(result.vectors.length, inputs.length);
        return result.vectors;
      }

      final docs = await embed(_docs, EmbeddingTask.document);
      final variants = {
        'current': _cases.map(_baseline).toList(),
        'compact': _cases.map(_compact).toList(),
        'keywords': _cases.map(_keywords).toList(),
      };
      final texts = variants.values.expand((q) => q).toSet().toList();
      final queries = Map.fromIterables(
        texts,
        await embed(texts, EmbeddingTask.query),
      );
      for (final entry in variants.entries) {
        final rows = <_Row>[];
        for (final (i, q) in entry.value.indexed) {
          final vector = queries[q]!;
          expect(vector, isNotEmpty);
          expect(docs.every((d) => d.length == vector.length), isTrue);
          final scores = [
            for (final d in docs) MemoryVectorIndex.cosineSimilarity(d, vector),
          ];
          expect(scores.every((s) => s.isFinite), isTrue);
          rows.add((
            expected: _cases[i].expected,
            background: _background[_cases[i].text] ?? const <int>{},
            scores: scores,
          ));
        }
        _report(entry.key, rows);
      }
    },
    skip: env['AMICIVO_BENCH_LIVE'] != '1',
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
