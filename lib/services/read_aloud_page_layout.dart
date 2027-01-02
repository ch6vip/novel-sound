import 'dart:math' as math;

import 'package:flutter/painting.dart';

typedef ReadAloudPageRange = ({int start, int end});

TextStyle readAloudTranscriptStyle({
  required bool active,
  required bool short,
}) => TextStyle(
  fontSize: !active
      ? 17
      : short
      ? 20
      : 23,
  height: !active
      ? 27 / 17
      : short
      ? 30 / 20
      : 34 / 23,
  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
);

/// Geometry captured from the actual transcript viewport. Background plans use
/// the same text layout as the visible reader, including accessibility scaling.
class ReadAloudPageLayout {
  const ReadAloudPageLayout({
    required this.viewport,
    required this.scaler,
    required this.style,
    required this.direction,
    this.locale,
    this.bold = false,
    this.compact = false,
    this.short = false,
    this.activeOffset = 0,
  });

  final Size viewport;
  final TextScaler scaler;
  final TextStyle style;
  final TextDirection direction;
  final Locale? locale;
  final bool bold;
  final bool compact;
  final bool short;
  final int activeOffset;

  List<ReadAloudPageRange> pages({
    required String text,
    required Iterable<ReadAloudPageRange> cues,
    int? activeOffset,
  }) {
    if (!viewport.width.isFinite ||
        !viewport.height.isFinite ||
        viewport.width <= 0 ||
        viewport.height <= 0 ||
        text.isEmpty) {
      return const [];
    }
    final ranges = cues.toList(growable: false);
    if (ranges.isEmpty) return const [];
    final focus = activeOffset ?? this.activeOffset;
    final width = math.max(1.0, viewport.width - (compact ? 26 : 40) - 4);
    final painter = TextPainter(
      textDirection: direction,
      textScaler: scaler,
      locale: locale,
    );
    try {
      final height = viewport.height;
      final result = <ReadAloudPageRange>[];
      var used = 0.0;
      var start = ranges.first.start;
      for (final cue in ranges) {
        if (cue.start < 0 || cue.end > text.length || cue.end <= cue.start) {
          throw ArgumentError('分页片段超出正文范围');
        }
        painter.text = TextSpan(
          text: text.substring(cue.start, cue.end).trimRight(),
          style: style
              .merge(
                readAloudTranscriptStyle(
                  active: cue.start <= focus && focus < cue.end,
                  short: short,
                ),
              )
              .merge(
                bold ? const TextStyle(fontWeight: FontWeight.bold) : null,
              ),
        );
        painter.layout(maxWidth: width);
        if (used > 0 &&
            used + painter.height + 24 > height &&
            cue.start > start) {
          result.add((start: start, end: cue.start));
          start = cue.start;
          used = 0;
        }
        used += 12;
        for (final line in painter.computeLineMetrics()) {
          if (used > 12 && used + line.height + 12 > height) {
            final pos = painter.getPositionForOffset(
              Offset(0, line.baseline - line.ascent / 2),
            );
            final split = cue.start + painter.getLineBoundary(pos).start;
            if (split > start && split < cue.end) {
              result.add((start: start, end: split));
              start = split;
              used = 12;
            }
          }
          used += line.height;
        }
        used += 12;
      }
      if (start < text.length) result.add((start: start, end: text.length));
      return List.unmodifiable(result);
    } finally {
      painter.dispose();
    }
  }
}
