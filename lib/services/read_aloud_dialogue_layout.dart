import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:characters/characters.dart';

typedef ReadAloudBubbleFit = ({
  double width,
  double endPadding,
  bool multiline,
});

const _dialogueTrailingMarks = '，。！？、；：…—,.!?;:）】》〉」』”’)]}';

/// Offsets remain UTF-16, while a visible character is always painted whole.
({int start, int end}) dialogueGraphemeRange(String text, int offset) {
  var start = 0;
  for (final character in text.characters) {
    final end = start + character.length;
    if (offset < end) return (start: start, end: end);
    start = end;
  }
  return (start: text.length, end: text.length);
}

/// Include punctuation belonging to the spoken character, without exposing
/// the opening quote or first character of the next sentence.
int dialoguePaintEnd(String text, int end) {
  if (end <= 0 || text.isEmpty) return 0;
  var through = dialogueGraphemeRange(text, math.min(end, text.length) - 1).end;
  while (through < text.length &&
      _dialogueTrailingMarks.contains(text[through])) {
    through++;
  }
  if (through == text.length - 1 && '"\''.contains(text[through])) through++;
  return through;
}

bool dialogueIsTrailingMark(String character) =>
    character.isNotEmpty && _dialogueTrailingMarks.contains(character);

/// Matches NG's shared safe area. Long lines follow the spoken row, and short
/// lines keep the whole bubble centered. The caller clamps to its scroll range.
double dialogueScrollOffset({
  required double viewport,
  required double padding,
  required double rowHeight,
  required double lineCenter,
  required bool reveal,
  double header = 0,
  double footer = 0,
}) {
  final area = math.max(0.0, viewport - header - footer);
  final fade = area * .10;
  final long = rowHeight > math.max(0.0, area - 2 * fade);
  final half = long ? 0.0 : rowHeight / 2;
  final focus = long ? lineCenter.clamp(0.0, rowHeight).toDouble() : half;
  final lower = header + fade + half;
  final upper = math.max(lower, header + area - fade - half);
  final center = (viewport * (reveal ? .61 : .49))
      .clamp(lower, upper)
      .toDouble();
  return padding + focus - center;
}

double dialogueWrapCandidate(double width, double em, double lastWidth) {
  if (lastWidth > em * 2.25 || width < em * 6) return width;
  return width - math.min(width / 8, em * 1.3);
}

/// Measures the complete original line, so progressive reveal keeps its width.
/// Only layout changes. Playback offsets remain in the original UTF-16 text.
ReadAloudBubbleFit fitReadAloudDialogueBubble({
  required String text,
  required TextStyle style,
  required double width,
  required TextScaler scaler,
  required TextDirection direction,
  Locale? locale,
  double padding = 14,
}) {
  width = math.max(1, width);
  final em = scaler.scale(style.fontSize ?? 16);
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textScaler: scaler,
    textDirection: direction,
    locale: locale,
  )..layout(maxWidth: width);
  try {
    var lines = painter.computeLineMetrics();
    if (lines.length > 1) {
      final candidate = dialogueWrapCandidate(width, em, lines.last.width);
      if (candidate < width) {
        painter.layout(maxWidth: candidate);
        final next = painter.computeLineMetrics();
        if (next.length <= lines.length) {
          lines = next;
        } else {
          painter.layout(maxWidth: width);
        }
      }
    }
    var longest = 0.0, ink = 0.0;
    for (final line in lines) {
      final position = painter.getPositionForOffset(
        Offset(line.left, line.baseline),
      );
      final range = painter.getLineBoundary(position);
      final last = text
          .substring(
            range.start.clamp(0, text.length),
            range.end.clamp(0, text.length),
          )
          .trimRight()
          .characters
          .lastOrNull;
      final trim = '。，、；：'.contains(last ?? '\u0000')
          ? .4
          : '？！\u201d\u2019」』）》'.contains(last ?? '\u0000')
          ? .25
          : 0;
      longest = math.max(longest, line.width);
      ink = math.max(ink, line.width - em * trim);
    }
    return (
      // Allow for fractional glyph advances rounded by Paragraph.layout.
      width: (longest.ceilToDouble() + 1).clamp(1, width),
      endPadding: padding - (longest - ink).clamp(0, padding * 2 / 3),
      multiline: lines.length > 1,
    );
  } finally {
    painter.dispose();
  }
}
