// Adapted from Legado NG 18f1160b ReadAloudDialogueText under GPL version 3.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../services/read_aloud_dialogue_layout.dart';
import '../widgets/app_motion.dart';

/// Full text owns layout and hit testing. Speech progress affects paint only.
class ReadAloudDialogueText extends StatefulWidget {
  const ReadAloudDialogueText({
    super.key,
    required this.text,
    required this.style,
    required this.current,
    required this.advancing,
    required this.reveal,
    required this.end,
    this.precise = true,
    this.eink = false,
    this.seek = 0,
    this.transition = const Duration(milliseconds: 100),
    this.paragraphKey,
  });

  final String text;
  final TextStyle style;
  final bool current, advancing, reveal, precise, eink;
  final int end, seek;
  final Duration transition;
  final Key? paragraphKey;

  @override
  State<ReadAloudDialogueText> createState() => _ReadAloudDialogueTextState();
}

class _ReadAloudDialogueTextState extends State<ReadAloudDialogueText>
    with TickerProviderStateMixin {
  late final _cursor = AnimationController.unbounded(vsync: this);
  late final _emphasis = AnimationController(
    vsync: this,
    value: widget.current ? 1 : 0,
    duration: const Duration(milliseconds: 220),
  );
  late final _repaint = Listenable.merge([_cursor, _emphasis]);
  final _layout = _DialogueTextLayout();
  int? _target;
  bool _motion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion = !widget.eink && AppMotion.enabled(context);
    _sync(reset: !_motion);
  }

  @override
  void didUpdateWidget(ReadAloudDialogueText oldWidget) {
    super.didUpdateWidget(oldWidget);
    _motion = !widget.eink && AppMotion.enabled(context);
    _sync(
      reset:
          oldWidget.text != widget.text ||
          oldWidget.seek != widget.seek ||
          oldWidget.current != widget.current ||
          oldWidget.precise != widget.precise,
    );
  }

  void _sync({required bool reset}) {
    final target = dialoguePaintEnd(widget.text, widget.end);
    final previous = _target;
    _target = target;
    if (widget.current) {
      _emphasis.value = 1;
      final delta = target - _cursor.value;
      if (!reset &&
          previous != null &&
          previous != target &&
          _motion &&
          widget.precise &&
          widget.advancing &&
          widget.transition > Duration.zero &&
          _cursor.value > 0 &&
          delta > 0 &&
          delta <= 4) {
        _cursor.animateTo(target.toDouble(), duration: widget.transition);
      } else if (reset || previous != target || !widget.advancing || !_motion) {
        _cursor.value = target.toDouble();
      }
    } else {
      _cursor.stop();
      if (_motion) {
        if (_emphasis.value > 0 && !_emphasis.isAnimating) {
          _emphasis.reverse();
        }
      } else {
        _emphasis.value = 0;
      }
    }
  }

  @override
  void dispose() {
    _cursor.dispose();
    _emphasis.dispose();
    _layout.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final contrast = widget.eink || MediaQuery.highContrastOf(context);
    var style = DefaultTextStyle.of(context).style.merge(widget.style);
    if (MediaQuery.boldTextOf(context)) {
      style = style.copyWith(fontWeight: FontWeight.bold);
    }
    style = style.copyWith(inherit: false);
    final normal = style.color ?? Theme.of(context).colorScheme.onSurface;
    _layout.configure(
      text: widget.text,
      style: style,
      scaler: scaler,
      direction: direction,
      locale: Localizations.maybeLocaleOf(context),
    );
    final revealing = widget.current && widget.reveal && widget.precise;
    final spoken = revealing
        ? widget.text.substring(0, _target ?? 0)
        : widget.text;
    return Semantics(
      label: spoken,
      textDirection: direction,
      child: ExcludeSemantics(
        child: CustomPaint(
          painter: ReadAloudDialogueTextPainter._(
            layout: _layout,
            cursor: _cursor,
            emphasis: _emphasis,
            repaint: _repaint,
            normal: normal,
            read: contrast ? normal : const Color(0xff78d5ff),
            reading: contrast ? normal : const Color(0xffd9f9ff),
            unread: contrast
                ? normal
                : normal.withValues(alpha: normal.a * .65),
            current: widget.current,
            advancing: widget.advancing,
            precise: widget.precise,
            revealing: revealing,
            target: _target ?? 0,
          ),
          child: Opacity(
            opacity: 0,
            child: Text(
              widget.text,
              key: widget.paragraphKey,
              textDirection: direction,
              textScaler: scaler,
              locale: Localizations.maybeLocaleOf(context),
              style: style,
            ),
          ),
        ),
      ),
    );
  }
}

class _DialogueTextLayout {
  final normal = TextPainter();
  final spoken = TextPainter();
  final mask = TextPainter();
  String text = '';
  TextStyle style = const TextStyle();

  void configure({
    required String text,
    required TextStyle style,
    required TextScaler scaler,
    required TextDirection direction,
    required Locale? locale,
  }) {
    this.text = text;
    this.style = style;
    for (final painter in [normal, spoken, mask]) {
      painter
        ..textDirection = direction
        ..textScaler = scaler
        ..locale = locale;
    }
    mask.text = TextSpan(
      text: text,
      style: style.copyWith(color: Colors.white),
    );
  }

  void prepare(double width, Color normalColor, Color spokenColor) {
    normal.text = TextSpan(
      text: text,
      style: style.copyWith(color: normalColor),
    );
    spoken.text = TextSpan(
      text: text,
      style: style.copyWith(color: spokenColor),
    );
    for (final painter in [normal, spoken, mask]) {
      painter.layout(minWidth: width, maxWidth: width);
    }
  }

  void dispose() {
    normal.dispose();
    spoken.dispose();
    mask.dispose();
  }
}

/// Paints read rows, the moving edge and unread rows from the same paragraph.
class ReadAloudDialogueTextPainter extends CustomPainter {
  ReadAloudDialogueTextPainter._({
    required this._layout,
    required this.cursor,
    required this.emphasis,
    required Listenable repaint,
    required this.normal,
    required this.read,
    required this.reading,
    required this.unread,
    required this.current,
    required this.advancing,
    required this.precise,
    required this.revealing,
    required this.target,
  }) : super(repaint: repaint);

  final _DialogueTextLayout _layout;
  final Animation<double> cursor, emphasis;
  final Color normal, read, reading, unread;
  final bool current, advancing, precise, revealing;
  final int target;

  double get progress {
    final value = cursor.value;
    return !advancing || value <= 0 || value > target || target - value > 4
        ? target.toDouble()
        : value;
  }

  void _paintClip(Canvas canvas, Rect clip, TextPainter text) {
    if (clip.isEmpty) return;
    canvas.save();
    canvas.clipRect(clip);
    text.paint(canvas, Offset.zero);
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || _layout.text.isEmpty) return;
    final strength = current ? 1.0 : emphasis.value;
    _layout.prepare(
      size.width,
      current && precise ? unread : normal,
      Color.lerp(normal, read, strength)!,
    );
    if (!current || !precise) {
      (strength > 0 && precise ? _layout.spoken : _layout.normal).paint(
        canvas,
        Offset.zero,
      );
      return;
    }
    if (progress <= 0) {
      if (!revealing) _layout.normal.paint(canvas, Offset.zero);
      return;
    }
    if (progress >= _layout.text.length) {
      _layout.spoken.paint(canvas, Offset.zero);
      return;
    }
    final range = dialogueGraphemeRange(_layout.text, progress.ceil() - 1);
    final boxes = _layout.mask.getBoxesForSelection(
      TextSelection(baseOffset: range.start, extentOffset: range.end),
    );
    final caret = _layout.mask.getOffsetForCaret(
      TextPosition(offset: range.start),
      Rect.zero,
    );
    final lines = _layout.mask.computeLineMetrics();
    if (lines.isEmpty) return;
    final glyph = boxes.isEmpty ? null : boxes.first;
    final top = glyph?.top ?? caret.dy;
    final line = lines.firstWhere(
      (line) => top < line.baseline + line.descent,
      orElse: () => lines.last,
    );
    final rowTop = line.baseline - line.ascent;
    final rowBottom = rowTop + line.height;
    _paintClip(canvas, Rect.fromLTRB(0, 0, size.width, rowTop), _layout.spoken);
    if (!revealing) {
      _paintClip(
        canvas,
        Rect.fromLTRB(0, rowBottom, size.width, size.height),
        _layout.normal,
      );
    }

    final fraction = ((progress - range.start) / (range.end - range.start))
        .clamp(0.0, 1.0);
    final rtl = glyph?.direction == TextDirection.rtl;
    final width =
        math.max(1.0, glyph == null ? 1.0 : glyph.right - glyph.left) *
        (rtl ? -1 : 1);
    final edge =
        (rtl ? glyph!.right : glyph?.left ?? caret.dx) + width * fraction;
    final character = _layout.text.substring(range.start, range.end);
    final next = range.end < _layout.text.length ? _layout.text[range.end] : '';
    final peak = dialogueIsTrailingMark(character)
        ? read
        : range.end == _layout.text.length || dialogueIsTrailingMark(next)
        ? Color.lerp(reading, read, fraction)!
        : reading;
    var clip = Rect.fromLTRB(0, rowTop, size.width, rowBottom);
    // A visual half-line is not a logical prefix when the row contains
    // mixed writing directions. Paint the other runs in logical order and
    // constrain the moving gradient to the current glyph.
    if (glyph != null) {
      final row = _layout.mask.getLineBoundary(
        TextPosition(offset: range.start),
      );
      final runs = _layout.mask.getBoxesForSelection(
        TextSelection(baseOffset: row.start, extentOffset: row.end),
      );
      if (runs.any((box) => box.direction != glyph.direction)) {
        void paintRuns(int start, int end, TextPainter painter) {
          if (start >= end) return;
          for (final box in _layout.mask.getBoxesForSelection(
            TextSelection(baseOffset: start, extentOffset: end),
          )) {
            _paintClip(
              canvas,
              Rect.fromLTRB(box.left, rowTop, box.right, rowBottom),
              painter,
            );
          }
        }

        paintRuns(row.start, range.start, _layout.spoken);
        if (!revealing) paintRuns(range.end, row.end, _layout.normal);
        clip = Rect.fromLTRB(glyph.left, rowTop, glyph.right, rowBottom);
      }
    }
    canvas.save();
    canvas.clipRect(clip);
    canvas.saveLayer(clip, Paint());
    _layout.mask.paint(canvas, Offset.zero);
    canvas.drawRect(
      clip,
      Paint()
        ..blendMode = BlendMode.srcIn
        ..shader = ui.Gradient.linear(
          Offset(edge - width * 1.25, 0),
          Offset(edge, 0),
          [read, peak, peak, revealing ? Colors.transparent : unread],
          [0, .32, .94, 1],
        ),
    );
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(ReadAloudDialogueTextPainter oldDelegate) => true;
}
