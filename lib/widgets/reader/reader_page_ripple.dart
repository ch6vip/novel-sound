import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A stationary pair of page surfaces refracted by a travelling wet edge.
/// The two textures are captured once per turn, never on animation ticks.
class ReaderPageRipple extends StatefulWidget {
  const ReaderPageRipple({
    super.key,
    required this.outgoing,
    required this.incoming,
    required this.progress,
    required this.forward,
    required this.onReady,
    this.originY = 0.5,
  });

  final Widget outgoing;
  final Widget incoming;
  final Animation<double> progress;
  final bool forward;

  /// Touch height in page coordinates. Edge touches bow the advancing rim.
  final double originY;
  final VoidCallback onReady;

  static Future<ui.FragmentProgram>? _program;

  /// Warm the program while the reader is idle, before the first touch.
  static Future<ui.FragmentProgram> preload() => _program ??=
      ui.FragmentProgram.fromAsset('assets/shaders/reader_water_ripple.frag');

  @override
  State<ReaderPageRipple> createState() => _ReaderPageRippleState();
}

class _ReaderPageRippleState extends State<ReaderPageRipple> {
  final _outgoingKey = GlobalKey();
  final _incomingKey = GlobalKey();
  ui.Image? _outgoing;
  ui.Image? _incoming;
  ui.FragmentShader? _shader;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_capture());
  }

  Future<void> _capture() async {
    ui.Image? outgoing;
    ui.Image? incoming;
    ui.FragmentShader? shader;
    try {
      final program = await ReaderPageRipple.preload();
      // Both boundaries must paint, including the incoming page underneath.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final ratio = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.0);
      final oldBoundary =
          _outgoingKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final newBoundary =
          _incomingKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      outgoing = await oldBoundary.toImage(pixelRatio: ratio);
      if (!mounted) return;
      incoming = await newBoundary.toImage(pixelRatio: ratio);
      if (!mounted) return;
      shader = program.fragmentShader();
      shader.setImageSampler(0, outgoing);
      shader.setImageSampler(1, incoming);
      setState(() {
        _outgoing = outgoing;
        _incoming = incoming;
        _shader = shader;
      });
      // Ownership moved to this state; finally only disposes abandoned work.
      outgoing = null;
      incoming = null;
      shader = null;
      widget.onReady();
    } catch (error, stack) {
      if (!mounted) return;
      debugPrint('Reader water ripple unavailable: $error\n$stack');
      setState(() => _failed = true);
      // A failed capture must still settle/commit or cancel the turn.
      widget.onReady();
    } finally {
      shader?.dispose();
      outgoing?.dispose();
      incoming?.dispose();
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    _outgoing?.dispose();
    _incoming?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    if (shader != null) {
      return CustomPaint(
        painter: _RipplePainter(
          shader: shader,
          progress: widget.progress,
          forward: widget.forward,
          originY: widget.originY,
        ),
        child: const SizedBox.expand(),
      );
    }
    if (_failed) {
      return Stack(
        fit: StackFit.expand,
        children: [
          widget.outgoing,
          FadeTransition(opacity: widget.progress, child: widget.incoming),
        ],
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(key: _incomingKey, child: widget.incoming),
        RepaintBoundary(key: _outgoingKey, child: widget.outgoing),
      ],
    );
  }
}

class _RipplePainter extends CustomPainter {
  _RipplePainter({
    required this.shader,
    required this.progress,
    required this.forward,
    required this.originY,
  }) : super(repaint: progress);

  final ui.FragmentShader shader;
  final Animation<double> progress;
  final bool forward;
  final double originY;

  @override
  void paint(Canvas canvas, Size size) {
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, progress.value.clamp(0.0, 1.0))
      ..setFloat(3, forward ? 1 : 0)
      ..setFloat(4, originY.clamp(0.0, 1.0));
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_RipplePainter oldDelegate) =>
      shader != oldDelegate.shader ||
      progress != oldDelegate.progress ||
      forward != oldDelegate.forward ||
      originY != oldDelegate.originY;
}
