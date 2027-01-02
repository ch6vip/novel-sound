import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../app_motion.dart';

// Drawn to the official geometry rather than copying its drawables.

/// Official `fa3/a`: 2.5dp track (#33 white) and clockwise progress (#E5)
/// from 12 o'clock. Ours tints with the capsule's ink so e-ink stays black.
class RingPainter extends CustomPainter {
  const RingPainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  static const _stroke = 2.5;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      0,
      0,
      size.width,
      size.height,
    ).deflate(_stroke / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke;
    canvas.drawOval(rect, paint..color = color.withValues(alpha: 0.2));
    if (progress <= 0) return;
    canvas.drawArc(
      rect,
      -math.pi / 2,
      math.pi * 2 * progress,
      false,
      paint..color = color.withValues(alpha: 0.9),
    );
  }

  @override
  bool shouldRepaint(RingPainter old) =>
      old.progress != progress || old.color != color;
}

/// Official loading ring: a transparent-to-opaque sweep turning 4°/frame.
class LoadingRing extends StatefulWidget {
  const LoadingRing({super.key, required this.color, required this.animate});

  final Color color;
  final bool animate;

  @override
  State<LoadingRing> createState() => _LoadingRingState();
}

class _LoadingRingState extends State<LoadingRing>
    with SingleTickerProviderStateMixin {
  // 4° per 60Hz frame is one turn in 1.5s.
  late final _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(LoadingRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    if (widget.animate) {
      if (!_spin.isAnimating) _spin.repeat();
    } else {
      _spin.stop();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _spin,
    child: CustomPaint(
      size: const Size.square(32),
      painter: SweepPainter(widget.color),
    ),
  );
}

class SweepPainter extends CustomPainter {
  const SweepPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(0, 0, size.width, size.height).deflate(1.25);
    canvas.drawOval(
      rect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..shader = SweepGradient(
          colors: [color.withValues(alpha: 0), color],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(SweepPainter old) => old.color != color;
}

/// Official `csw`: a filled, slightly rounded right-pointing triangle.
class PlayGlyph extends CustomPainter {
  const PlayGlyph(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(w * 0.30, h * 0.18)
      ..lineTo(w * 0.82, h * 0.50)
      ..lineTo(w * 0.30, h * 0.82)
      ..close();
    final paint = Paint()
      ..color = color
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = w * 0.08;
    // Fill, then a round-joined stroke to soften the corners.
    canvas.drawPath(path, paint);
    canvas.drawPath(path, paint..style = PaintingStyle.stroke);
  }

  @override
  bool shouldRepaint(PlayGlyph old) => old.color != color;
}

/// Official `cax`: two rounded vertical bars.
class PauseGlyph extends CustomPainter {
  const PauseGlyph(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final paint = Paint()..color = color;
    final radius = Radius.circular(w * 0.06);
    for (final left in [w * 0.26, w * 0.60]) {
      canvas.drawRRect(
        RRect.fromLTRBR(left, h * 0.20, left + w * 0.14, h * 0.80, radius),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(PauseGlyph old) => old.color != color;
}

/// Official `alh`: a thin round-capped cross.
class CloseGlyph extends CustomPainter {
  const CloseGlyph(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final paint = Paint()
      ..color = color
      ..strokeWidth = w * 0.1
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(w * 0.25, h * 0.25),
      Offset(w * 0.75, h * 0.75),
      paint,
    );
    canvas.drawLine(
      Offset(w * 0.75, h * 0.25),
      Offset(w * 0.25, h * 0.75),
      paint,
    );
  }

  @override
  bool shouldRepaint(CloseGlyph old) => old.color != color;
}

/// 三点「更多」：与 [CloseGlyph] 同一套画法（实心、圆点、居中留白），
/// 阅读页听书胶囊用它当「切换音色」的入口。
class MoreGlyph extends CustomPainter {
  const MoreGlyph(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final paint = Paint()..color = color;
    final radius = w * 0.075;
    final cy = size.height / 2;
    for (final dx in [w * 0.22, w * 0.50, w * 0.78]) {
      canvas.drawCircle(Offset(dx, cy), radius, paint);
    }
  }

  @override
  bool shouldRepaint(MoreGlyph old) => old.color != color;
}

// Adapted from Legado NG 18f1160b drawable and animator resources.
// SPDX-License-Identifier: GPL-3.0-or-later
class ReadAloudPlaybackGlyph extends StatelessWidget {
  const ReadAloudPlaybackGlyph({
    super.key,
    required this.playing,
    required this.color,
    this.size = 24,
  });

  final bool playing;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: ReadAloudPlaybackPainter(playing: playing, color: color),
  );
}

class ReadAloudPlaybackPainter extends CustomPainter {
  const ReadAloudPlaybackPainter({required this.playing, required this.color});

  final bool playing;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()..color = color;
    if (playing) {
      canvas.drawRect(const Rect.fromLTWH(6, 5, 4, 14), paint);
      canvas.drawRect(const Rect.fromLTWH(14, 5, 4, 14), paint);
    } else {
      canvas.drawPath(
        Path()
          ..moveTo(8, 5)
          ..lineTo(8, 19)
          ..lineTo(19, 12)
          ..close(),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(ReadAloudPlaybackPainter oldDelegate) =>
      oldDelegate.playing != playing || oldDelegate.color != color;
}

enum ReadAloudControl { voices, contents, previous, next, close }

class ReadAloudControlGlyph extends StatelessWidget {
  const ReadAloudControlGlyph({
    super.key,
    required this.control,
    required this.color,
    this.size = 24,
  });

  final ReadAloudControl control;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: ReadAloudControlPainter(control: control, color: color),
  );
}

class ReadAloudControlPainter extends CustomPainter {
  const ReadAloudControlPainter({required this.control, required this.color});

  final ReadAloudControl control;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()..color = color;
    switch (control) {
      case ReadAloudControl.voices:
        paint
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round;
        for (final (x, top, bottom) in [
          (4.0, 10.0, 14.0),
          (8.0, 6.0, 18.0),
          (12.0, 4.0, 20.0),
          (16.0, 8.0, 16.0),
          (20.0, 10.0, 14.0),
        ]) {
          canvas.drawLine(Offset(x, top), Offset(x, bottom), paint);
        }
      case ReadAloudControl.contents:
        for (final top in [7.0, 11.0, 15.0]) {
          canvas.drawRect(Rect.fromLTWH(3, top, 14, 2), paint);
          canvas.drawRect(Rect.fromLTWH(19, top, 2, 2), paint);
        }
      case ReadAloudControl.previous:
        canvas.drawRect(const Rect.fromLTWH(6, 6, 2, 12), paint);
        canvas.drawPath(
          Path()
            ..moveTo(9.5, 12)
            ..lineTo(18, 18)
            ..lineTo(18, 6)
            ..close(),
          paint,
        );
      case ReadAloudControl.next:
        canvas.drawRect(const Rect.fromLTWH(16, 6, 2, 12), paint);
        canvas.drawPath(
          Path()
            ..moveTo(6, 18)
            ..lineTo(14.5, 12)
            ..lineTo(6, 6)
            ..close(),
          paint,
        );
      case ReadAloudControl.close:
        canvas.drawPath(
          Path()
            ..moveTo(19, 6.41)
            ..lineTo(17.59, 5)
            ..lineTo(12, 10.59)
            ..lineTo(6.41, 5)
            ..lineTo(5, 6.41)
            ..lineTo(10.59, 12)
            ..lineTo(5, 17.59)
            ..lineTo(6.41, 19)
            ..lineTo(12, 13.41)
            ..lineTo(17.59, 19)
            ..lineTo(19, 17.59)
            ..lineTo(13.41, 12)
            ..close(),
          paint,
        );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(ReadAloudControlPainter oldDelegate) =>
      oldDelegate.control != control || oldDelegate.color != color;
}

/// NG uses three rounded bars on the player and five bars on its mini player.
class ReadAloudLoadingBars extends StatefulWidget {
  const ReadAloudLoadingBars({
    super.key,
    required this.color,
    this.animate = true,
    this.size = 32,
    this.mini = false,
  });

  final Color color;
  final bool animate;
  final double size;
  final bool mini;

  @override
  State<ReadAloudLoadingBars> createState() => _ReadAloudLoadingBarsState();
}

class _ReadAloudLoadingBarsState extends State<ReadAloudLoadingBars>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _animation = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: widget.mini ? 600 : 900),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(ReadAloudLoadingBars oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _sync();

  void _sync() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final run =
        widget.animate &&
        AppMotion.enabled(context) &&
        TickerMode.valuesOf(context).enabled &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed);
    if (run && !_animation.isAnimating) {
      _animation.repeat();
    } else if (!run) {
      _animation.stop();
      _animation.value = 0;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _animation,
    builder: (context, _) => CustomPaint(
      size: Size(
        widget.size,
        widget.mini ? widget.size : widget.size * 28 / 32,
      ),
      painter: ReadAloudLoadingBarsPainter(
        color: widget.color,
        phase: _animation.isAnimating
            ? (_animation.lastElapsedDuration?.inMicroseconds ?? 0) /
                  _animation.duration!.inMicroseconds
            : null,
        mini: widget.mini,
      ),
    ),
  );
}

class ReadAloudLoadingBarsPainter extends CustomPainter {
  const ReadAloudLoadingBarsPainter({
    required this.color,
    required this.phase,
    this.mini = false,
  });

  final Color color;
  final double? phase;
  final bool mini;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    canvas.save();
    if (!mini) {
      canvas.scale(size.width / 32, size.height / 28);
      for (var i = 0; i < 3; i++) {
        final wave = phase == null
            ? .5
            : (math.sin(phase! * 2 * math.pi + i * 1.3) + 1) / 2;
        final height = 9 + 13 * wave;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(5 + i * 9, (28 - height) / 2, 4, height),
            const Radius.circular(2),
          ),
          paint,
        );
      }
      canvas.restore();
      return;
    }
    canvas.scale(size.width / 24, size.height / 24);
    for (var i = 0; i < 5; i++) {
      final delayed = (phase ?? 0) - i / 6;
      final cycle = delayed < 0 ? 0.0 : delayed % 1;
      final height = phase == null
          ? 12.0
          : 12 * (1 + .83 * (.5 - .5 * math.cos(2 * math.pi * cycle)));
      canvas.drawRect(
        Rect.fromLTWH(1 + i * 4.8, 12 - height / 2, 2.8, height),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(ReadAloudLoadingBarsPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.phase != phase ||
      oldDelegate.mini != mini;
}
