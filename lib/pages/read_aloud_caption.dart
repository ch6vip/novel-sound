// Adapted from Legado NG 18f1160b ReadAloudPlayerScreen/Pages/Subtitle.
// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Keeps the complete subtitle available while following the spoken UTF-16
/// position. NG's simple subtitle advances by whole pairs of rendered lines.
class ReadAloudFollowingCaption extends StatefulWidget {
  const ReadAloudFollowingCaption({
    super.key,
    required this.text,
    required this.offset,
    required this.style,
    this.linesPerStep,
    this.eink = false,
  });

  final String text;
  final int offset;
  final TextStyle style;
  final int? linesPerStep;
  final bool eink;

  @override
  State<ReadAloudFollowingCaption> createState() =>
      _ReadAloudFollowingCaptionState();
}

class _ReadAloudFollowingCaptionState extends State<ReadAloudFollowingCaption> {
  final _scroll = ScrollController(keepScrollOffset: false);
  Object? _layout;
  double _target = 0;
  bool _scheduled = false, _pending = false, _positioned = false;

  void _follow(double target, Object layout) {
    if (_layout == layout) return;
    _layout = layout;
    _target = target;
    _pending = true;
    _scheduleFollow();
  }

  void _scheduleFollow() {
    if (!_pending) return;
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted ||
          !_scroll.hasClients ||
          !_scroll.position.hasContentDimensions) {
        return;
      }
      _pending = false;
      final y = _target.clamp(0.0, _scroll.position.maxScrollExtent);
      final initial = !_positioned;
      _positioned = true;
      if ((y - _scroll.offset).abs() < .5) return;
      // A player can open in the middle of a paragraph. Establish its first
      // position after scroll dimensions exist, before animating later progress.
      if (initial || widget.eink || MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(y);
      } else {
        unawaited(
          _scroll.animateTo(
            y,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      var style = DefaultTextStyle.of(context).style.merge(widget.style);
      if (MediaQuery.boldTextOf(context)) {
        style = style.copyWith(fontWeight: FontWeight.bold);
      }
      final scaler = MediaQuery.textScalerOf(context);
      final direction = Directionality.of(context);
      final locale = Localizations.maybeLocaleOf(context);
      final painter = TextPainter(
        text: TextSpan(text: widget.text, style: style),
        textDirection: direction,
        textAlign: TextAlign.center,
        textScaler: scaler,
        locale: locale,
      )..layout(maxWidth: math.max(1.0, bounds.maxWidth));
      final lines = painter.computeLineMetrics();
      var target = 0.0;
      double? steppedHeight;
      if (lines.isNotEmpty && widget.text.isNotEmpty) {
        final current = painter.getLineBoundary(
          TextPosition(offset: widget.offset.clamp(0, widget.text.length - 1)),
        );
        final found = lines.indexWhere((line) {
          final position = painter.getPositionForOffset(
            Offset(bounds.maxWidth / 2, line.baseline - line.ascent / 2),
          );
          final range = painter.getLineBoundary(position);
          return range.start == current.start && range.end == current.end;
        });
        final index = found < 0 ? lines.length - 1 : found;
        double lineTop(int end) =>
            lines.take(end).fold(0.0, (top, line) => top + line.height);
        final step = widget.linesPerStep;
        if (step != null && step > 0) {
          final firstIndex = index ~/ step * step;
          target = lineTop(firstIndex);
          final pair = lines.skip(firstIndex).take(step);
          var pairHeight = pair.fold<double>(
            0.0,
            (height, line) => height + line.height,
          );
          if (pair.length < step) {
            pairHeight += lines[firstIndex].height * (step - pair.length);
          }
          steppedHeight = pairHeight;
        } else {
          // Match readAloudSubtitleScrollOffset for the cover information card.
          final viewport = bounds.maxHeight;
          final maxScroll = math.max(0.0, painter.height - viewport);
          final top = lineTop(index);
          final bottom = top + lines[index].height;
          final threshold = (viewport * .75).roundToDouble();
          final advance = math.max(1.0, (viewport * .42).roundToDouble());
          final desired = bottom <= threshold
              ? 0.0
              : ((bottom - threshold) / advance).ceil() * advance;
          final lower = (bottom - viewport).clamp(0.0, maxScroll);
          final upper = top.clamp(0.0, maxScroll);
          target = lower <= upper ? desired.clamp(lower, upper) : lower;
        }
      }
      painter.dispose();
      _follow(target, (
        widget.text,
        target,
        bounds.biggest,
        style,
        scaler,
        direction,
        locale,
        widget.linesPerStep,
      ));
      return NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) {
          _scheduleFollow();
          return false;
        },
        child: Center(
          child: SizedBox(
            height: steppedHeight == null
                ? null
                : math.min(bounds.maxHeight, steppedHeight),
            child: Center(
              child: SingleChildScrollView(
                key: const ValueKey('read-aloud-caption-scroll'),
                controller: _scroll,
                child: Text(
                  widget.text,
                  key: const ValueKey('audio-read-aloud-caption'),
                  textAlign: TextAlign.center,
                  style: widget.style,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
