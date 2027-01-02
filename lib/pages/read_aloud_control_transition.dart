// Adapted from Legado NG 18f1160b ReadAloudPlayerPages.kt.
// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:material_ui/material_ui.dart';

/// The foreground and its layout reservation have separate NG timings.
/// Reversing an animation keeps the current opacity and position, while hidden
/// controls immediately leave both hit testing and the accessibility tree.
class ReadAloudControlTransition extends StatefulWidget {
  const ReadAloudControlTransition({
    super.key,
    required this.visible,
    required this.top,
    required this.animate,
    required this.reclaimSpace,
    required this.child,
  });

  final bool visible, top, animate, reclaimSpace;
  final Widget child;

  @override
  State<ReadAloudControlTransition> createState() =>
      _ReadAloudControlTransitionState();
}

class _ReadAloudControlTransitionState extends State<ReadAloudControlTransition>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock;
  late double _opacity, _position, _height;
  late double _fromOpacity, _fromPosition, _fromHeight;

  @override
  void initState() {
    super.initState();
    _opacity = _position = _height = widget.visible ? 1 : 0;
    _fromOpacity = _fromPosition = _fromHeight = _opacity;
    _clock = AnimationController(vsync: this, value: 1)..addListener(_tick);
  }

  @override
  void didUpdateWidget(ReadAloudControlTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.animate) {
      _clock.stop();
      _opacity = _position = _height = widget.visible ? 1 : 0;
    } else if (oldWidget.visible != widget.visible) {
      _fromOpacity = _opacity;
      _fromPosition = _position;
      _fromHeight = _height;
      final milliseconds = widget.visible
          ? (widget.top ? 210 : 220)
          : (widget.reclaimSpace ? 210 : 160);
      _clock.duration = Duration(milliseconds: milliseconds);
      _clock.forward(from: 0);
    }
  }

  void _tick() {
    final duration = _clock.duration?.inMilliseconds ?? 0;
    final elapsed = _clock.value * duration;
    double progress(double start, double length) => Curves.fastOutSlowIn
        .transform(((elapsed - start) / length).clamp(0, 1));
    final showing = widget.visible;
    final target = showing ? 1.0 : 0.0;
    final fade = progress(
      showing && !widget.top ? 60 : 0,
      showing ? (widget.top ? 180 : 160) : 125,
    );
    final movement = progress(0, showing ? 210 : 160);
    final layout = progress(0, 210);
    setState(() {
      _opacity = _fromOpacity + (target - _fromOpacity) * fade;
      _position = _fromPosition + (target - _fromPosition) * movement;
      _height = _fromHeight + (target - _fromHeight) * layout;
    });
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget content = FractionalTranslation(
      translation: Offset(0, (1 - _position) * (widget.top ? -.1 : 1 / 12)),
      child: Opacity(opacity: _opacity.clamp(0, 1), child: widget.child),
    );
    if (widget.reclaimSpace) {
      content = ClipRect(
        child: ConstrainedBox(
          key: ValueKey(
            widget.top
                ? 'read-aloud-transcript-top-inset'
                : 'read-aloud-transcript-bottom-inset',
          ),
          constraints: BoxConstraints(minHeight: widget.top ? 0 : 48),
          child: Align(
            alignment: widget.top
                ? Alignment.topCenter
                : Alignment.bottomCenter,
            heightFactor: _height.clamp(0, 1),
            child: content,
          ),
        ),
      );
    }
    return IgnorePointer(
      ignoring: !widget.visible,
      child: ExcludeSemantics(excluding: !widget.visible, child: content),
    );
  }
}
