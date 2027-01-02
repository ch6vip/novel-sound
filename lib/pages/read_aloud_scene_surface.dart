// Motion profiles adapted from Legado NG 18f1160b theme-cats, theme-sakura
// and theme-rain-night under the upstream GNU GPL version 3 license.
// Original artwork and CATV data are read only from the user's installed
// scene data. The locally drawn scenes remain available as offline fallbacks.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../services/read_aloud_background.dart';
import '../services/read_aloud_scene_assets.dart';
import 'read_aloud_original_scene.dart';
import 'read_aloud_scene_motion.dart';

export 'read_aloud_scene_motion.dart';

/// The backdrop owns playback, lifecycle, accessibility and e-ink gating.
/// Stopping retains the current timeline, so resuming never jumps ahead.
class ReadAloudSceneSurface extends StatefulWidget {
  const ReadAloudSceneSurface({
    super.key,
    required this.settings,
    required this.color,
    required this.animated,
  });
  final ReadAloudBackgroundSettings settings;
  final Color color;
  final bool animated;
  @override
  State<ReadAloudSceneSurface> createState() => _ReadAloudSceneSurfaceState();
}

class _ReadAloudSceneSurfaceState extends State<ReadAloudSceneSurface>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _clock = ValueNotifier<double>(0);
  late final Ticker _ticker = createTicker((elapsed) {
    _clock.value = _origin + elapsed.inMicroseconds / 1000000;
  });
  double _origin = 0;
  bool _foreground = true;
  ReadAloudOriginalSceneLease? _original;
  (ReadAloudMotionEffect, int, bool)? _assetSource;
  int _assetRequest = 0;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    ReadAloudSceneAssets.instance.addListener(_assetsChanged);
    _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _loadOriginal();
  }

  void _assetsChanged() {
    if (mounted) {
      _loadOriginal();
    }
  }

  void _loadOriginal() {
    final effect = widget.settings.effect;
    final highResolution =
        MediaQuery.sizeOf(context).longestSide *
            MediaQuery.devicePixelRatioOf(context) >
        1280;
    final source = (
      effect,
      ReadAloudSceneAssets.instance.revision(effect),
      highResolution,
    );
    if (source == _assetSource) {
      return;
    }
    _assetSource = source;
    final request = ++_assetRequest;
    unawaited(() async {
      final lease = await ReadAloudOriginalSceneTextures.acquire(
        effect,
        highResolution: highResolution,
      );
      if (!mounted || request != _assetRequest) {
        lease?.release();
        return;
      }
      if (lease != null) {
        _original?.release();
        _ticker.stop();
        _origin = 0;
        _clock.value = 0;
        setState(() => _original = lease);
        _sync();
      } else if (_original != null) {
        _original!.release();
        setState(() => _original = null);
      }
    }());
  }

  @override
  void didHaveMemoryPressure() =>
      ReadAloudOriginalSceneTextures.trimCache(memoryPressure: true);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    // A paused application does not build frames. Stop here so elapsed time
    // cannot advance before the backdrop's next widget update is delivered.
    _sync();
  }

  @override
  void didUpdateWidget(ReadAloudSceneSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _loadOriginal();
    _sync();
  }

  void _sync() {
    if (_foreground && widget.animated && widget.settings.intensity > 0) {
      if (!_ticker.isActive) {
        _origin = _clock.value;
        _ticker.start();
      }
    } else {
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ReadAloudSceneAssets.instance.removeListener(_assetsChanged);
    _original?.release();
    _ticker.dispose();
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final original = _original;
    if (original != null) {
      final painting = RepaintBoundary(
        key: const ValueKey('read-aloud-original-scene-ready'),
        child: CustomPaint(
          key: ValueKey(
            widget.animated && widget.settings.intensity > 0
                ? 'read-aloud-background-animated'
                : 'read-aloud-background-still',
          ),
          painter: ReadAloudOriginalScenePainter(
            textures: original.textures,
            clock: _clock,
            settings: widget.settings,
            color: widget.color,
          ),
          child: const SizedBox.expand(),
        ),
      );
      if (widget.settings.colorMode == ReadAloudColorMode.original) {
        return painting;
      }
      final amount = widget.settings.colorMode == ReadAloudColorMode.custom
          ? .30
          : .12;
      final remaining = 1 - amount;
      final color = widget.color;
      return ColorFiltered(
        colorFilter: ColorFilter.matrix([
          remaining,
          0,
          0,
          0,
          color.r * 255 * amount,
          0,
          remaining,
          0,
          0,
          color.g * 255 * amount,
          0,
          0,
          remaining,
          0,
          color.b * 255 * amount,
          0,
          0,
          0,
          1,
          0,
        ]),
        child: painting,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            painter: ReadAloudScenePainter(
              settings: widget.settings,
              color: widget.color,
              clock: _clock,
              scenery: true,
            ),
          ),
        ),
        CustomPaint(
          key: ValueKey(
            widget.animated && widget.settings.intensity > 0
                ? 'read-aloud-background-animated'
                : 'read-aloud-background-still',
          ),
          painter: ReadAloudScenePainter(
            settings: widget.settings,
            color: widget.color,
            clock: _clock,
            scenery: false,
          ),
        ),
      ],
    );
  }
}

class ReadAloudScenePainter extends CustomPainter {
  ReadAloudScenePainter({
    required this.settings,
    required this.color,
    required this.clock,
    required this.scenery,
  }) : super(repaint: scenery ? null : clock);
  final ReadAloudBackgroundSettings settings;
  final Color color;
  final ValueListenable<double> clock;
  final bool scenery;
  double get seconds => clock.value;
  double get strength => settings.intensity / 100;
  double _seed(int i, int salt) => ReadAloudSceneMotion.seed(i, salt);
  Color _tint(Color natural) =>
      settings.colorMode == ReadAloudColorMode.original
      ? natural
      : Color.lerp(
          natural,
          color,
          settings.colorMode == ReadAloudColorMode.custom ? .30 : .12,
        )!;
  void _fill(Canvas c, Path path, Color color) =>
      c.drawPath(path, Paint()..color = color);
  void _stroke(Canvas c, Path path, Color color, double width) => c.drawPath(
    path,
    Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round,
  );
  void _oval(Canvas c, double x, double y, double w, double h, Color color) =>
      c.drawOval(
        Rect.fromCenter(center: Offset(x, y), width: w, height: h),
        Paint()..color = color,
      );
  void _gradient(Canvas c, Rect rect, List<Color> colors) => c.drawRect(
    rect,
    Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: colors,
      ).createShader(rect),
  );

  void _foliage(
    Canvas c,
    Offset center,
    double width,
    double height,
    Color color,
    int seed,
  ) {
    final points = List.generate(22, (i) {
      final angle = i * math.pi * 2 / 22;
      final radius = .72 + _seed(i + seed, 83) * .28;
      return center +
          Offset(
            math.cos(angle) * width * radius / 2,
            math.sin(angle) * height * radius / 2,
          );
    });
    final start = Offset.lerp(points.last, points.first, .5)!;
    final path = Path()..moveTo(start.dx, start.dy);
    for (var i = 0; i < points.length; i++) {
      final mid = Offset.lerp(points[i], points[(i + 1) % points.length], .5)!;
      path.quadraticBezierTo(points[i].dx, points[i].dy, mid.dx, mid.dy);
    }
    path.close();
    c.drawPath(
      path,
      Paint()
        ..shader =
            RadialGradient(
              center: const Alignment(-.4, -.6),
              radius: 1.3,
              colors: [
                Color.lerp(color, const Color(0xffe0d49b), .12)!,
                color,
                Color.lerp(color, const Color(0xff102b26), .28)!,
              ],
              stops: const [0, .48, 1],
            ).createShader(
              Rect.fromCenter(center: center, width: width, height: height),
            ),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || !settings.effect.isScene) {
      return;
    }
    final cats = settings.effect == ReadAloudMotionEffect.cats;
    final width = cats ? 720.0 : 732.0, height = cats ? 1280.0 : 1626.0;
    final scale = math.max(size.width / width, size.height / height);
    final focus = cats
        ? .64
        : settings.effect == ReadAloudMotionEffect.sakura
        ? .56
        : .58;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final dx = (size.width - width * scale) / 2;
    final dy = (size.height / 2 - height * focus * scale)
        .clamp(size.height - height * scale, 0.0)
        .toDouble();
    final viewport = Rect.fromLTWH(
      -dx / scale,
      -dy / scale,
      size.width / scale,
      size.height / scale,
    );
    canvas.translate(dx, dy);
    canvas.scale(scale);
    switch (settings.effect) {
      case ReadAloudMotionEffect.cats:
        scenery ? _catGarden(canvas) : _cats(canvas, viewport);
      case ReadAloudMotionEffect.sakura:
        scenery ? _sakuraLake(canvas) : _sakuraMotion(canvas);
      case ReadAloudMotionEffect.rainNight:
        scenery ? _rainStreet(canvas) : _rainMotion(canvas);
      default:
        break;
    }
    canvas.restore();
  }

  void _catGarden(Canvas c) {
    _gradient(c, const Rect.fromLTWH(0, 0, 720, 1280), [
      _tint(const Color(0xff617c61)),
      const Color(0xffd7d9a1),
      const Color(0xff74855b),
    ]);
    _oval(c, 470, 400, 300, 410, const Color(0x33fff4bf));
    for (var i = 0; i < 30; i++) {
      final x = _seed(i, 1) * 800 - 40, y = 470 + _seed(i, 2) * 300;
      _foliage(
        c,
        Offset(x, y),
        80 + _seed(i, 3) * 100,
        110,
        const Color(0xff809269).withValues(alpha: .65),
        i,
      );
      _stroke(
        c,
        Path()
          ..moveTo(x, y - 50)
          ..quadraticBezierTo(x - 15, y + 90, x + 20, 950),
        const Color(0x44515b3c),
        4 + _seed(i, 7) * 8,
      );
    }
    _fill(
      c,
      Path()
        ..moveTo(0, 780)
        ..quadraticBezierTo(280, 695, 720, 760)
        ..lineTo(720, 1280)
        ..lineTo(0, 1280)
        ..close(),
      const Color(0xff839569),
    );
    _fill(
      c,
      Path()
        ..moveTo(0, 1010)
        ..quadraticBezierTo(320, 700, 560, 780)
        ..quadraticBezierTo(300, 850, 180, 1280)
        ..lineTo(0, 1280)
        ..close(),
      const Color(0xffb9b68b),
    );
    _stroke(
      c,
      Path()
        ..moveTo(12, 0)
        ..cubicTo(80, 230, 25, 480, 115, 940),
      const Color(0xff424b30),
      95,
    );
    _stroke(
      c,
      Path()
        ..moveTo(42, 270)
        ..cubicTo(230, 60, 470, 50, 740, 150),
      const Color(0xff424b30),
      43,
    );
    _stroke(
      c,
      Path()
        ..moveTo(70, 470)
        ..quadraticBezierTo(185, 250, 360, 225),
      const Color(0xff535837),
      25,
    );
    for (var i = 0; i < 50; i++) {
      final x = _seed(i, 3) * 880 - 70, y = _seed(i, 4) * 400 - 40;
      _foliage(
        c,
        Offset(x, y),
        110 + _seed(i, 5) * 125,
        55 + _seed(i, 6) * 65,
        [
          const Color(0xff344f33),
          const Color(0xff55713e),
          const Color(0xff78934b),
          const Color(0xffa0af61),
        ][i % 4],
        i + 100,
      );
    }
    for (var i = 0; i < 360; i++) {
      final center = Offset(_seed(i, 86) * 850 - 60, _seed(i, 87) * 420 - 30);
      _leaf(
        c,
        center,
        3 + _seed(i, 88) * 11,
        _seed(i, 89) * math.pi,
        i.isEven ? const Color(0x557f9b50) : const Color(0x55526f3c),
      );
    }
    for (var i = 0; i < 12; i++) {
      _stroke(
        c,
        Path()
          ..moveTo(25 + i * 2.0, 210)
          ..cubicTo(53 + i * 3.0, 430, 60 + i * 3.0, 660, 100 + i * 1.5, 930),
        i.isEven ? const Color(0x55434b2d) : const Color(0x556b7046),
        .7 + i % 3 * .3,
      );
    }
    for (var i = 0; i < 55; i++) {
      final x = _seed(i, 16) * 720, y = 750 + _seed(i, 17) * 370;
      _stroke(
        c,
        Path()
          ..moveTo(x, y + 35)
          ..quadraticBezierTo(x - 4, y + 5, x + 3, y),
        const Color(0xff47613b),
        2,
      );
      _oval(
        c,
        x,
        y,
        5,
        5,
        i % 3 == 0 ? const Color(0xfff1df9f) : const Color(0xffc7d3a1),
      );
    }
  }

  void _cats(Canvas c, Rect viewport) {
    final t = seconds % 10, swing = math.sin(t * math.pi / 5) * strength;
    final catScale = (viewport.width / 720 * .69).clamp(.35, .69).toDouble();
    final left = viewport.left + viewport.width * .16;
    final right = viewport.left + viewport.width * .84;
    final catY = viewport.top + viewport.height * .28;
    final railY = catY + 100 * catScale;
    final fenceBottom = math.min(1280.0, railY + 360 * catScale);
    if (strength > 0) {
      final light = Path()
        ..moveTo(380, -30)
        ..lineTo(550, -30)
        ..lineTo(180, 1030)
        ..lineTo(80, 970)
        ..close();
      _fill(
        c,
        light,
        Color.fromRGBO(
          255,
          245,
          178,
          (.035 + .015 * math.sin(t * math.pi / 5)) * strength,
        ),
      );
      for (var i = 0; i < 3; i++) {
        final phase = (t / 10 + i / 3) % 1,
            x = -70 + phase * 940,
            y = 440 - math.sin(phase * math.pi) * 95 + i * 24;
        final wing = math.sin(t * math.pi * 2 * 4 + i * 1.7) * 5;
        _stroke(
          c,
          Path()
            ..moveTo(x - 10, y + wing)
            ..quadraticBezierTo(x - 4, y - 4, x, y)
            ..quadraticBezierTo(x + 5, y - 3, x + 11, y - wing),
          const Color(0x88525d3e),
          2,
        );
      }
    }
    for (final cat in [(x: left, white: false), (x: right, white: true)]) {
      c.save();
      c.translate(cat.x, catY);
      c.scale(catScale);
      _cat(c, 0, 0, cat.white, t, swing);
      c.restore();
    }
    // Foreground boards occlude the bodies while the paws rest on the rail.
    for (var i = 0; i < 12; i++) {
      final x = i * 67.0 - 40;
      _fill(
        c,
        Path()
          ..moveTo(x, railY + 20)
          ..lineTo(x + 28, railY + 5)
          ..lineTo(x + 57, railY + 22)
          ..lineTo(x + 57, fenceBottom)
          ..lineTo(x, fenceBottom)
          ..close(),
        i.isEven ? const Color(0xff777249) : const Color(0xff8b8054),
      );
      _stroke(
        c,
        Path()
          ..moveTo(x + 7, railY + 32)
          ..quadraticBezierTo(
            x + 17,
            (railY + fenceBottom) / 2,
            x + 8,
            fenceBottom,
          ),
        const Color(0x44514c31),
        2,
      );
      _stroke(
        c,
        Path()
          ..moveTo(x + 47, railY + 35)
          ..lineTo(x + 47, fenceBottom),
        const Color(0x338f9966),
        2,
      );
      for (var grain = 0; grain < 4; grain++) {
        final start =
            railY + 25 + _seed(i * 4 + grain, 91) * (fenceBottom - railY - 50);
        final length = 25 + _seed(i * 4 + grain, 92) * 65;
        final lineX = x + 10 + grain * 9.0;
        _stroke(
          c,
          Path()
            ..moveTo(lineX, start)
            ..cubicTo(
              lineX + 5,
              start + length * .3,
              lineX - 3,
              start + length * .7,
              lineX + 1,
              math.min(fenceBottom - 4, start + length),
            ),
          const Color(0x33534d31),
          .7,
        );
      }
    }
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(-10, railY, 740, 19),
        const Radius.circular(5),
      ),
      Paint()..color = const Color(0xffa39967),
    );
    _stroke(
      c,
      Path()
        ..moveTo(0, railY + 4)
        ..lineTo(720, railY + 4),
      const Color(0xffc7be8b),
      3,
    );
    for (final pair in [
      (x: left - 25 * catScale, white: false),
      (x: left + 25 * catScale, white: false),
      (x: right - 25 * catScale, white: true),
      (x: right + 25 * catScale, white: true),
    ]) {
      _oval(
        c,
        pair.x,
        railY + 2,
        31 * catScale,
        24 * catScale,
        pair.white ? const Color(0xffeee9d3) : const Color(0xff303a35),
      );
      for (var k = 0; k < 2; k++) {
        _stroke(
          c,
          Path()
            ..moveTo(pair.x - 5 + k * 8, railY + 1)
            ..lineTo(pair.x - 5 + k * 8, railY + 5),
          pair.white ? const Color(0xffaaa996) : const Color(0xff69736a),
          1,
        );
      }
    }
    if (strength > 0) {
      for (var i = 0; i < 22; i++) {
        final phase = (t / 10 + _seed(i, 8)) % 1;
        _leaf(
          c,
          Offset(
            _seed(i, 11) * 820 -
                50 +
                math.sin(phase * math.pi * 2 + _seed(i, 8) * 9) * 42,
            -90 + phase * 1450,
          ),
          6 + _seed(i, 12) * 9,
          phase * math.pi * 2,
          i % 4 == 0 ? const Color(0x99c5ce75) : const Color(0x996a8b42),
        );
      }
    }
  }

  void _cat(Canvas c, double x, double y, bool white, double t, double swing) {
    c.save();
    c.translate(x, y);
    final fur = white ? const Color(0xffeee8d8) : const Color(0xff293630);
    final shade = white ? const Color(0xffbcbfa9) : const Color(0xff192a25);
    _stroke(
      c,
      Path()
        ..moveTo(42, 91)
        ..cubicTo(118, 90, 118, -5, 91 + swing * 14, -31),
      fur,
      19,
    );
    _oval(c, 0, 75, 114, 150, fur);
    c.translate(0, -math.sin(t * math.pi * 2 / 5) * 1.2 * strength);
    final twitch =
        math.pow(math.max(0, math.sin(t * math.pi * 2 / 5)), 12).toDouble() *
        3 *
        strength;
    final head = Path()
      ..moveTo(-54, -2)
      ..quadraticBezierTo(-65, -35, -48 - twitch, -72)
      ..lineTo(-20, -44)
      ..quadraticBezierTo(0, -51, 21, -44)
      ..lineTo(51 + twitch, -73)
      ..quadraticBezierTo(65, -31, 54, 0)
      ..cubicTo(60, 56, -58, 57, -54, -2)
      ..close();
    _fill(c, head, fur);
    _fill(
      c,
      Path()
        ..moveTo(-48, -59)
        ..lineTo(-29, -40)
        ..lineTo(-51, -26)
        ..close(),
      white ? const Color(0xffd9a9a0) : const Color(0xff6c7564),
    );
    _fill(
      c,
      Path()
        ..moveTo(48, -59)
        ..lineTo(30, -40)
        ..lineTo(52, -26)
        ..close(),
      white ? const Color(0xffd9a9a0) : const Color(0xff6c7564),
    );
    if (white) {
      _fill(
        c,
        Path()
          ..moveTo(5, -46)
          ..quadraticBezierTo(43, -47, 54, -14)
          ..quadraticBezierTo(27, -18, 5, -46),
        const Color(0xffb9b8a5),
      );
    }
    final blink =
        1 -
        (1 - ReadAloudSceneMotion.catBlink(t + (white ? .6 : 0))) * strength;
    for (final eye in [-1, 1]) {
      c.save();
      c.translate(eye * 24.0, -7);
      c.scale(1, blink);
      _oval(
        c,
        0,
        0,
        29,
        18,
        white ? const Color(0xff8caa8f) : const Color(0xffc4be73),
      );
      _oval(c, math.sin(t * math.pi / 5) * 3 * strength, 0, 5, 15, shade);
      _oval(c, -4, -4, 3, 3, const Color(0xfff4f2d9));
      c.restore();
    }
    _oval(
      c,
      -10,
      18,
      27,
      21,
      white ? const Color(0xfff9f2df) : const Color(0xff6e7c6b),
    );
    _oval(
      c,
      10,
      18,
      27,
      21,
      white ? const Color(0xfff9f2df) : const Color(0xff6e7c6b),
    );
    _fill(
      c,
      Path()
        ..moveTo(-7, 9)
        ..lineTo(7, 9)
        ..quadraticBezierTo(0, 20, -7, 9),
      white ? const Color(0xffba8b85) : const Color(0xff27352b),
    );
    _stroke(
      c,
      Path()
        ..moveTo(0, 17)
        ..quadraticBezierTo(-3, 26, -11, 22)
        ..moveTo(0, 17)
        ..quadraticBezierTo(4, 26, 11, 22),
      shade,
      1.4,
    );
    for (var i = 0; i < 3; i++) {
      _stroke(
        c,
        Path()
          ..moveTo(-17, 17 + i * 4.0)
          ..lineTo(-69, 6 + i * 12.0)
          ..moveTo(17, 17 + i * 4.0)
          ..lineTo(69, 6 + i * 12.0),
        white ? const Color(0x99828a77) : const Color(0x99c4cbb1),
        1,
      );
    }
    c.restore();
  }

  void _sakuraLake(Canvas c) {
    _gradient(c, const Rect.fromLTWH(0, 0, 732, 1626), [
      const Color(0xff7997a7),
      const Color(0xffc7d2d3),
      const Color(0xff527b88),
    ]);
    _oval(c, 510, 410, 136, 136, const Color(0x88f8e8da));
    for (var layer = 0; layer < 3; layer++) {
      final mountain = Path()..moveTo(-90, 670 + layer * 58.0);
      for (var i = 0; i < 9; i++) {
        final x = i * 110.0 - 90;
        final y =
            570 +
            layer * 66 +
            math.sin(i * .73 + layer) * 76 +
            _seed(i, 22 + layer) * 65;
        mountain.quadraticBezierTo(x - 48, y - 35, x, y);
      }
      mountain
        ..lineTo(800, 1000)
        ..lineTo(-60, 1000)
        ..close();
      _fill(
        c,
        mountain,
        [
          const Color(0xff879da9),
          const Color(0xff718b99),
          const Color(0xff5b7e89),
        ][layer],
      );
    }
    _gradient(c, const Rect.fromLTWH(0, 820, 732, 806), [
      const Color(0xff91b4bb),
      const Color(0xff648d9e),
      const Color(0xff315668),
    ]);
    for (var i = 0; i < 45; i++) {
      final x = _seed(i, 25) * 732, y = 840 + _seed(i, 26) * 700;
      _oval(
        c,
        x,
        y,
        35 + _seed(i, 27) * 180,
        2 + _seed(i, 28) * 3,
        const Color(0x2261a5b8),
      );
    }
    _stroke(
      c,
      Path()
        ..moveTo(-40, 60)
        ..cubicTo(110, 145, 13, 430, 268, 505)
        ..cubicTo(420, 530, 414, 370, 780, 340),
      const Color(0xff4b4651),
      38,
    );
    _stroke(
      c,
      Path()
        ..moveTo(80, 300)
        ..quadraticBezierTo(300, 200, 470, 125),
      const Color(0xff5a4b58),
      20,
    );
    _stroke(
      c,
      Path()
        ..moveTo(235, 495)
        ..quadraticBezierTo(370, 675, 590, 606),
      const Color(0xff5a4b58),
      16,
    );
    for (var i = 0; i < 380; i++) {
      final x = _seed(i, 31) * 850 - 60;
      final y = 65 + _seed(i, 32) * 500 + math.sin(x / 150) * 90;
      final radius = 3 + _seed(i, 33) * 13;
      _blossom(
        c,
        Offset(x, y),
        radius,
        _tint(
          [
            const Color(0xffe5beca),
            const Color(0xfff6dce3),
            const Color(0xffcb9dad),
          ][i % 3],
        ),
      );
    }
    for (var i = 0; i < 50; i++) {
      _oval(
        c,
        _seed(i, 39) * 720,
        1140 + _seed(i, 38) * 430,
        10 + _seed(i, 37) * 100,
        3,
        _tint(const Color(0x337b3b67)),
      );
    }
    _fill(
      c,
      Path()
        ..moveTo(-30, 1420)
        ..quadraticBezierTo(70, 1240, 210, 1370)
        ..quadraticBezierTo(305, 1470, 440, 1520)
        ..lineTo(732, 1626)
        ..lineTo(0, 1626)
        ..close(),
      const Color(0xff4d6669),
    );
    for (var i = 0; i < 18; i++) {
      _oval(
        c,
        _seed(i, 44) * 440 - 30,
        1460 + _seed(i, 45) * 180,
        30 + _seed(i, 46) * 70,
        15 + _seed(i, 47) * 40,
        [
          const Color(0xff778b8a),
          const Color(0xff4d6464),
          const Color(0xff99a29a),
        ][i % 3],
      );
    }
  }

  void _blossom(Canvas c, Offset center, double r, Color color) {
    c.save();
    c.translate(center.dx, center.dy);
    for (var p = 0; p < 5; p++) {
      c.save();
      c.rotate(p * math.pi * 2 / 5);
      _fill(
        c,
        Path()
          ..moveTo(0, 0)
          ..cubicTo(-r * .7, -r * .3, -r * .45, -r * 1.05, -r * .1, -r)
          ..lineTo(0, -r * .86)
          ..lineTo(r * .12, -r)
          ..cubicTo(r * .48, -r * 1.02, r * .56, -r * .25, 0, 0)
          ..close(),
        color,
      );
      _stroke(
        c,
        Path()
          ..moveTo(0, -r * .15)
          ..lineTo(0, -r * .65),
        const Color(0x33885174),
        .4,
      );
      c.restore();
    }
    _oval(c, 0, 0, r * .20, r * .20, const Color(0xffe6b597));
    c.restore();
  }

  void _sakuraMotion(Canvas c) {
    final t = seconds;
    // Water highlights follow an analytic wave field, independently of petals.
    for (var i = 0; i < 46; i++) {
      final y = 850 + i * 15.6, depth = (y - 820) / 806;
      final wave = math.sin(t * (.8 + depth) + i * .6) * strength;
      final x = 340 + math.sin(i * 1.23) * 230 + wave * 12;
      _stroke(
        c,
        Path()
          ..moveTo(x - 30 - depth * 110, y)
          ..quadraticBezierTo(x, y + wave * 3, x + 30 + depth * 110, y),
        const Color(
          0xffd3dae0,
        ).withValues(alpha: (.05 + depth * .07) * strength),
        1 + depth,
      );
    }
    for (var i = 0; i < (360 * strength).round(); i++) {
      final p = ReadAloudSceneMotion.petal(i, t, strength);
      c.save();
      c.translate(p.x, p.y);
      c.rotate(p.rotation);
      c.scale(p.flutter, 1);
      final path = Path()
        ..moveTo(0, p.size * .53)
        ..cubicTo(-p.size * .8, 0, -p.size * .4, -p.size * .7, 0, -p.size * .33)
        ..cubicTo(p.size * .5, -p.size * .7, p.size * .65, 0, 0, p.size * .53)
        ..close();
      _fill(
        c,
        path,
        _tint(
          p.hue > .75 ? const Color(0xffffbce3) : const Color(0xfff9d5ef),
        ).withValues(alpha: p.alpha),
      );
      c.restore();
    }
  }

  void _rainStreet(Canvas c) {
    _gradient(c, const Rect.fromLTWH(0, 0, 732, 1626), [
      _tint(const Color(0xff132a36)),
      const Color(0xff263a40),
      const Color(0xff08151c),
    ]);
    // A small illuminated shop and its reflections follow the upstream scene's
    // night-street subject. All facade details are local vector geometry.
    c.drawRect(
      const Rect.fromLTWH(40, 160, 670, 805),
      Paint()..color = const Color(0xff26383b),
    );
    c.drawRect(
      const Rect.fromLTWH(65, 290, 610, 650),
      Paint()..color = const Color(0xff334749),
    );
    for (var row = 0; row < 18; row++) {
      final y = 170 + row * 38.0;
      _stroke(
        c,
        Path()
          ..moveTo(42, y)
          ..lineTo(708, y),
        const Color(0x333f5555),
        1,
      );
      for (var col = 0; col < 9; col++) {
        final x = 40 + col * 86.0 + (row.isEven ? 0 : 43);
        _stroke(
          c,
          Path()
            ..moveTo(x, y)
            ..lineTo(x, y + 38),
          const Color(0x22203439),
          1,
        );
      }
    }
    c.drawRect(
      const Rect.fromLTWH(45, 315, 665, 75),
      Paint()..color = const Color(0xffd9d5b1),
    );
    c.drawRect(
      const Rect.fromLTWH(45, 315, 665, 8),
      Paint()..color = const Color(0xffbc7959),
    );
    c.drawRect(
      const Rect.fromLTWH(45, 379, 665, 11),
      Paint()..color = const Color(0xff4b8a8e),
    );
    final sign = TextPainter(
      textDirection: TextDirection.ltr,
      text: const TextSpan(
        text: 'N I G H T   M A R T',
        style: TextStyle(
          color: Color(0xff39565a),
          fontSize: 25,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    sign.layout();
    sign.paint(c, Offset(375 - sign.width / 2, 339));
    sign.dispose();
    for (var panel = 0; panel < 5; panel++) {
      final x = 75 + panel * 117.0;
      final window = Rect.fromLTWH(x, 420, 106, 452);
      _gradient(c, window, [
        const Color(0xffa7bfaa),
        const Color(0xff8f9c83),
        const Color(0xff465c58),
      ]);
      c.drawRect(
        Rect.fromLTWH(x + 7, 429, 92, 5),
        Paint()..color = const Color(0xfff2ddb2),
      );
      for (var shelf = 0; shelf < 4; shelf++) {
        final y = 528 + shelf * 77.0;
        for (var item = 0; item < 9; item++) {
          final h = 15 + _seed(panel * 100 + shelf * 10 + item, 50) * 27;
          c.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x + 5 + item * 10.5, y - h, 6.5, h),
              const Radius.circular(1.5),
            ),
            Paint()
              ..color = [
                const Color(0xff9c8871),
                const Color(0xff657f78),
                const Color(0xffb5ae8a),
                const Color(0xff68746e),
              ][item % 4],
          );
        }
        c.drawRect(
          Rect.fromLTWH(x + 3, y, 100, 5),
          Paint()..color = const Color(0xff364c49),
        );
      }
      c.drawRect(
        window,
        Paint()
          ..color = const Color(0xff314f50)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 9,
      );
      _stroke(
        c,
        Path()
          ..moveTo(x + 4, 445)
          ..lineTo(x + 100, 634),
        const Color(0x226dd2d6),
        8,
      );
      _stroke(
        c,
        Path()
          ..moveTo(x + 9, 468)
          ..lineTo(x + 100, 644),
        const Color(0x226dd2d6),
        2,
      );
    }
    c.drawRect(
      const Rect.fromLTWH(307, 410, 126, 480),
      Paint()
        ..color = const Color(0xff233f42)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 13,
    );
    _stroke(
      c,
      Path()
        ..moveTo(403, 650)
        ..lineTo(403, 704),
      const Color(0xffb3b7a6),
      4,
    );
    _fill(
      c,
      Path()
        ..moveTo(18, 400)
        ..lineTo(728, 400)
        ..lineTo(697, 437)
        ..lineTo(42, 437)
        ..close(),
      const Color(0xff3d6668),
    );
    for (var i = 0; i < 15; i++) {
      final x = 25 + i * 47.0;
      _fill(
        c,
        Path()
          ..moveTo(x, 400)
          ..lineTo(x + 20, 400)
          ..lineTo(x + 13, 437)
          ..lineTo(x - 5, 437)
          ..close(),
        const Color(0xff638786),
      );
    }
    c.drawRect(
      const Rect.fromLTWH(30, 885, 680, 40),
      Paint()..color = const Color(0xff4b5b58),
    );
    _gradient(c, const Rect.fromLTWH(0, 925, 732, 701), [
      const Color(0xff344648),
      const Color(0xff132b32),
      const Color(0xff07171f),
    ]);
    _stroke(
      c,
      Path()
        ..moveTo(0, 955)
        ..lineTo(732, 940),
      const Color(0xff516466),
      5,
    );
    for (var i = 0; i < 160; i++) {
      final y = 940 + _seed(i, 53) * 680;
      final depth = (y - 940) / 680;
      final x = 366 + (_seed(i, 54) - .5) * (450 + depth * 320);
      _stroke(
        c,
        Path()
          ..moveTo(x, y)
          ..quadraticBezierTo(
            x + 13,
            y + _seed(i, 56) * 5,
            x + 20 + depth * 70,
            y + 1,
          ),
        [
          const Color(0xffb7b391),
          const Color(0xff6a9b9c),
          const Color(0xffae8d69),
        ][i % 3].withValues(
          alpha: (.04 + _seed(i, 57) * .13) * (1 - depth * .6),
        ),
        .7 + _seed(i, 58) * 2,
      );
    }
    _stroke(
      c,
      Path()
        ..moveTo(704, 15)
        ..lineTo(704, 956),
      const Color(0xff183039),
      12,
    );
    _stroke(
      c,
      Path()
        ..moveTo(704, 120)
        ..lineTo(652, 152),
      const Color(0xff25434b),
      8,
    );
    _oval(c, 646, 156, 28, 7, const Color(0xfff0cf9e));
    final glow = const Rect.fromLTWH(500, 75, 290, 430);
    c.drawOval(
      glow,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x33e3c694), Colors.transparent],
        ).createShader(glow),
    );
    for (var i = 0; i < 25; i++) {
      _foliage(
        c,
        Offset(_seed(i, 59) * 830 - 50, _seed(i, 60) * 230 - 35),
        70 + _seed(i, 61) * 100,
        32 + _seed(i, 62) * 50,
        const Color(0xff142e2a),
        i + 500,
      );
    }
    for (var i = 0; i < 34; i++) {
      _leaf(
        c,
        Offset(_seed(i, 63) * 810 - 40, _seed(i, 64) * 235),
        5 + _seed(i, 65) * 17,
        _seed(i, 66) * math.pi,
        const Color(0x8849694a),
      );
    }
  }

  void _rainMotion(Canvas c) {
    final t = seconds % 20;
    const lengths = [18.0, 30.0, 48.0, 76.0],
        widths = [.45, .65, .9, 1.2],
        alphas = [.065, .095, .14, .2];
    for (var layer = 0; layer < 4; layer++) {
      final lines = Path();
      for (var i = 0; i < ReadAloudSceneMotion.rainCounts[layer]; i++) {
        final p = ReadAloudSceneMotion.rain(i, layer, t);
        lines
          ..moveTo(p.dx, p.dy)
          ..lineTo(p.dx - 1 - layer * .6, p.dy + lengths[layer]);
      }
      _stroke(
        c,
        lines,
        _tint(
          const Color(0xffcce0d6),
        ).withValues(alpha: alphas[layer] * 1.3416407865 * strength),
        widths[layer],
      );
    }
    for (var i = 0; i < 48; i++) {
      final cycles = 2 + (ReadAloudSceneMotion.rainHash(i + 300) * 5).floor();
      final life =
          (ReadAloudSceneMotion.rainHash(i + 350) + t / 20 * cycles) % 1;
      final x = ReadAloudSceneMotion.rainHash(i + 400) * 732;
      final y = 1010 + ReadAloudSceneMotion.rainHash(i + 450) * 620;
      final radius = (2 + life * 30) * (y / 1626);
      c.drawOval(
        Rect.fromCenter(
          center: Offset(x, y),
          width: radius * 2,
          height: radius * .35,
        ),
        Paint()
          ..color = const Color(
            0xffb0d0c5,
          ).withValues(alpha: (1 - life) * .23 * strength)
          ..style = PaintingStyle.stroke
          ..strokeWidth = .9,
      );
      if (life < .28) {
        final jump = math.sin(life / .28 * math.pi) * 13;
        _oval(
          c,
          x - 3 - life * 16,
          y - jump,
          1.5,
          3,
          const Color(0xffbad5ca).withValues(alpha: .25 * strength),
        );
        _oval(
          c,
          x + 3 + life * 14,
          y - jump * .8,
          1.2,
          2.5,
          const Color(0xffbad5ca).withValues(alpha: .22 * strength),
        );
      }
    }
    for (var i = 0; i < 6; i++) {
      final phase = t / 20 * math.pi * 2;
      final x = 366 + math.sin(phase + i * 1.7) * 220,
          y = 650 + i * 140 + math.cos(phase + i) * 22;
      final rect = Rect.fromCenter(
        center: Offset(x, y),
        width: 950,
        height: 160 + i * 12.0,
      );
      c.drawOval(
        rect,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xff9cbcaf).withValues(alpha: .042 * strength),
              Colors.transparent,
            ],
          ).createShader(rect),
      );
    }
    for (var i = 0; i < 25; i++) {
      final phase = (t / 20 + _seed(i, 74)) % 1;
      _leaf(
        c,
        Offset(
          _seed(i, 71) * 850 - 60 + math.sin(phase * math.pi * 2) * 25,
          -80 + phase * 1800,
        ),
        4 + _seed(i, 72) * 11,
        phase * math.pi * 4,
        _tint(const Color(0xff648067)).withValues(alpha: .35 * strength),
      );
    }
  }

  void _leaf(Canvas c, Offset center, double size, double angle, Color color) {
    c.save();
    c.translate(center.dx, center.dy);
    c.rotate(angle);
    _fill(
      c,
      Path()
        ..moveTo(-size, 0)
        ..quadraticBezierTo(-size * .1, -size * .60, size, 0)
        ..quadraticBezierTo(size * .1, size * .42, -size, 0)
        ..close(),
      color,
    );
    _stroke(
      c,
      Path()
        ..moveTo(-size * .75, 0)
        ..lineTo(size * .85, 0),
      Color.lerp(color, Colors.white, .18)!,
      math.max(.5, size * .02),
    );
    c.restore();
  }

  @override
  bool shouldRepaint(ReadAloudScenePainter oldDelegate) =>
      oldDelegate.settings != settings ||
      oldDelegate.color != color ||
      oldDelegate.scenery != scenery ||
      oldDelegate.clock != clock;
}
