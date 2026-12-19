import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The only animated layer between Android's static frame and the first
/// usable Flutter route. Its clock stops on the completed crest if needed.
class BorzoiStartupScreen extends StatefulWidget {
  const BorzoiStartupScreen({required this.home, required this.art, super.key});

  final ValueListenable<Widget?> home;
  final ui.Image art;
  static const overlayKey = ValueKey('amicivo-launch-overlay');
  static const surface = Color(0xFF41101E);
  static const entranceDuration = Duration(milliseconds: 2050);
  static const revealDuration = Duration(milliseconds: 350);

  static Future<ui.Image> loadArt() async {
    final data = await rootBundle.load('assets/amicivo/launch_atlas.png');
    final codec = await ui.instantiateImageCodec(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  @override
  State<BorzoiStartupScreen> createState() => _BorzoiStartupScreenState();
}

class _BorzoiStartupScreenState extends State<BorzoiStartupScreen>
    with TickerProviderStateMixin {
  late final _intro = AnimationController(
    vsync: this,
    duration: BorzoiStartupScreen.entranceDuration,
  )..addStatusListener((_) => _tryReveal());
  late final _reveal =
      AnimationController(
        vsync: this,
        duration: BorzoiStartupScreen.revealDuration,
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() => _finished = true);
          widget.art.dispose();
        }
      });
  bool _started = false;
  bool _homePainted = false;
  bool _finished = false;

  void _tryReveal() {
    if (!_homePainted ||
        !_intro.isCompleted ||
        _finished ||
        _reveal.isAnimating) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _reveal.value = 1;
    } else {
      _reveal.forward();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && !_finished) {
      _started = true;
      _intro.value = 1;
      if (_homePainted) _reveal.value = 1;
    }
  }

  @override
  void dispose() {
    _intro.dispose();
    _reveal.dispose();
    if (!_finished) widget.art.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Widget?>(
    valueListenable: widget.home,
    builder: (context, home, _) => LayoutBuilder(
      builder: (context, constraints) {
        // A cached headless Android engine can exist before attaching a view.
        // Do not consume the intro until there is a drawable viewport.
        if (!_started &&
            constraints.maxWidth > 0 &&
            constraints.maxHeight > 0) {
          _started = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_intro.isCompleted) _intro.forward();
          });
        }
        if (home != null && !_homePainted) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _homePainted) return;
            _homePainted = true;
            _tryReveal();
          });
        }
        return Stack(
          textDirection: TextDirection.ltr,
          fit: StackFit.expand,
          children: [
            if (home != null)
              ExcludeSemantics(
                excluding: !_finished,
                child: IgnorePointer(ignoring: !_finished, child: home),
              ),
            if (!_finished)
              AnimatedBuilder(
                animation: _reveal,
                child: AnnotatedRegion<SystemUiOverlayStyle>(
                  value: const SystemUiOverlayStyle(
                    statusBarColor: Colors.transparent,
                    statusBarIconBrightness: Brightness.light,
                    systemNavigationBarColor: Colors.transparent,
                    systemNavigationBarIconBrightness: Brightness.light,
                    systemNavigationBarContrastEnforced: false,
                  ),
                  child: RepaintBoundary(
                    key: BorzoiStartupScreen.overlayKey,
                    child: CustomPaint(
                      painter: _LaurelPainter(widget.art, _intro),
                    ),
                  ),
                ),
                builder: (context, overlay) => FractionalTranslation(
                  translation: Offset(
                    0,
                    -Curves.easeInOut.transform(_reveal.value),
                  ),
                  child: overlay,
                ),
              ),
          ],
        );
      },
    ),
  );
}

class _LaurelPainter extends CustomPainter {
  _LaurelPainter(this.atlas, this.clock) : super(repaint: clock);
  final ui.Image atlas;
  final Animation<double> clock;
  static const _gold = Color(0xFFF4C581);
  static const _cream = Color(0xFFFEE8CF);

  // Coordinates in the original 420-unit badge and the packed pixel atlas.
  static const _sprites = <List<int>>[
    [1, 1, 178, 189, 119, 118],
    [181, 1, 178, 189, 119, 118],
    [1, 192, 108, 48, 156, 300],
    [111, 192, 45, 40, 188, 67],
    [158, 192, 107, 235, 67, 100],
    [267, 192, 106, 212, 247, 100],
    [375, 192, 36, 16, 107, 292],
    [1, 429, 20, 30, 127, 268],
    [23, 429, 40, 19, 81, 259],
    [65, 429, 12, 34, 96, 217],
    [79, 429, 30, 33, 67, 205],
    [111, 429, 22, 33, 87, 175],
    [135, 429, 21, 39, 74, 153],
    [158, 429, 28, 15, 103, 134],
    [188, 429, 13, 37, 96, 112],
    [203, 429, 31, 27, 113, 100],
    [236, 429, 35, 15, 278, 293],
    [273, 429, 26, 24, 270, 275],
    [301, 429, 38, 19, 300, 259],
    [341, 429, 14, 34, 311, 217],
    [357, 429, 29, 33, 324, 205],
    [388, 429, 23, 35, 311, 174],
    [1, 470, 19, 39, 327, 153],
    [22, 470, 29, 17, 289, 133],
    [53, 470, 13, 37, 311, 112],
    [68, 470, 29, 27, 277, 100],
  ];
  static const _leaves = <List<List<num>>>[
    [
      [6, 0.15048, 144, 298],
      [7, 0.14434, 145, 298],
      [8, 0.29182, 116, 276],
      [9, 0.42079, 98, 249],
      [10, 0.48366, 92, 235],
      [11, 0.61932, 88, 202],
      [12, 0.68508, 88, 186],
      [13, 0.86893, 103, 144],
      [14, 0.8666, 102, 144],
      [15, 0.95462, 116, 127],
    ],
    [
      [16, 0.15048, 276, 298],
      [17, 0.14434, 275, 298],
      [18, 0.29182, 304, 276],
      [19, 0.42079, 322, 249],
      [20, 0.48366, 328, 235],
      [21, 0.61932, 332, 202],
      [22, 0.68508, 332, 186],
      [23, 0.86893, 317, 144],
      [24, 0.8666, 318, 144],
      [25, 0.95462, 304, 127],
    ],
  ];
  static final ui.PathMetric _stem =
      (Path()
            ..moveTo(179, 311)
            ..cubicTo(134, 302, 111, 280, 98, 250)
            ..cubicTo(74, 207, 86, 170, 99, 147)
            ..cubicTo(106, 134, 114, 127, 124, 119))
          .computeMetrics()
          .single;
  static double _unit(double n) => n.clamp(0.0, 1.0).toDouble();
  static double _ease(double n) => Curves.easeInOut.transform(_unit(n));

  void _sprite(Canvas canvas, int id) {
    final r = _sprites[id];
    canvas.drawImageRect(
      atlas,
      Rect.fromLTWH(
        r[0].toDouble(),
        r[1].toDouble(),
        r[2].toDouble(),
        r[3].toDouble(),
      ),
      Rect.fromLTWH(
        r[4].toDouble(),
        r[5].toDouble(),
        r[2].toDouble(),
        r[3].toDouble(),
      ),
      Paint()..filterQuality = FilterQuality.none,
    );
  }

  void _pivot(Canvas c, Offset point, {double scale = 1, double radians = 0}) {
    c.translate(point.dx, point.dy);
    c.rotate(radians);
    c.scale(scale);
    c.translate(-point.dx, -point.dy);
  }

  @override
  void paint(Canvas c, Size size) {
    final t = clock.value * 2.05;
    c.drawColor(BorzoiStartupScreen.surface, BlendMode.src);
    final detail = _ease((t - .17) / .31);
    final pad = math.min(size.width, size.height) * .045;
    if (detail > 0) {
      final rect = (Offset.zero & size).deflate(pad);
      final ink = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0xFF8D4250).withValues(alpha: .62 * detail);
      c.drawRect(rect, ink);
      ink
        ..color = const Color(0xFFBB765F).withValues(alpha: .8 * detail)
        ..strokeWidth = 1.4;
      for (final (p, dx, dy) in [
        (rect.topLeft, 1, 1),
        (rect.topRight, -1, 1),
        (rect.bottomLeft, 1, -1),
        (rect.bottomRight, -1, -1),
      ]) {
        c.drawPath(
          Path()
            ..moveTo(p.dx, p.dy + 10 * dy)
            ..lineTo(p.dx, p.dy)
            ..lineTo(p.dx + 10 * dx, p.dy),
          ink,
        );
      }
    }
    final k =
        math.min(288.0, math.min(size.width * .96, size.height * .68)) / 420;
    c.save();
    c.translate(
      size.width / 2,
      size.height * (.50 - .075 * _ease((t - .12) / .52)),
    );
    c.scale(k);
    c.translate(-210, -210);
    c.save();
    final nod = math.sin(math.pi * _ease((t - .67) / .54)) * .036;
    _pivot(c, const Offset(214, 268), radians: nod);
    _sprite(c, t > .99 && t < 1.15 ? 1 : 0);
    c.restore();
    for (var j = 0; j < 2; ++j) {
      final p =
          1 - math.pow(1 - _unit((t - .255 - j * .039) / .71), 1.4).toDouble();
      if (p <= 0) continue;
      c.save();
      final v = _unit((t - 1.225 - j * .027) / .79);
      final swing =
          (j == 0 ? 1 : -1) *
          .052 *
          math.pow(1 - v, .85) *
          math.sin(v * 4 * math.pi);
      _pivot(c, Offset(j == 0 ? 179 : 241, 311), radians: swing.toDouble());
      if (t >= 1.205) {
        _sprite(c, 4 + j);
      } else {
        c.save();
        if (j == 1) {
          c.translate(420, 0);
          c.scale(-1, 1);
        }
        c.drawPath(
          _stem.extractPath(0, _stem.length * p),
          Paint()
            ..color = _gold
            ..strokeWidth = 2.65
            ..strokeCap = StrokeCap.round
            ..style = PaintingStyle.stroke,
        );
        c.restore();
        for (final leaf in _leaves[j]) {
          final growth = _ease((p - leaf[1] + .017) / .20);
          if (growth <= 0) continue;
          c.save();
          _pivot(
            c,
            Offset(leaf[2].toDouble(), leaf[3].toDouble()),
            scale: growth,
          );
          _sprite(c, leaf[0].toInt());
          c.restore();
        }
      }
      c.restore();
    }
    if (t > .24) _sprite(c, 2);
    final star = _ease((t - .86) / .23);
    if (star > 0) {
      c.save();
      _pivot(c, const Offset(210, 85), scale: .4 + .6 * star);
      _sprite(c, 3);
      c.restore();
    }
    final title = _ease((t - .82) / .31);
    if (title > 0) {
      final text = TextPainter(
        text: TextSpan(
          text: 'Amicivo',
          style: TextStyle(
            color: _cream.withValues(alpha: title),
            fontFamily: 'serif',
            fontSize: 56,
            letterSpacing: .5,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(c, Offset(210 - text.width / 2, 361 + (1 - title) * 8));
      text.dispose();
      final line = Paint()..color = _gold.withValues(alpha: title);
      c.drawLine(Offset(210 - 31 * title, 431), const Offset(204, 431), line);
      c.drawLine(const Offset(216, 431), Offset(210 + 31 * title, 431), line);
      c.drawPath(
        Path()
          ..moveTo(210, 428.5)
          ..lineTo(212.5, 431)
          ..lineTo(210, 433.5)
          ..lineTo(207.5, 431)
          ..close(),
        line,
      );
    }
    c.restore();
  }

  @override
  bool shouldRepaint(covariant _LaurelPainter oldDelegate) =>
      oldDelegate.atlas != atlas || oldDelegate.clock != clock;
}
