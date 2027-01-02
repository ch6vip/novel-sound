import 'package:material_ui/material_ui.dart';

import '../services/app_theme.dart';
import '../services/appearance_preferences.dart';

/// Scope the buttons to one viewport. In particular a sheet or another tab
/// must never drive the scroll position of the page behind it.
class EinkScrollArea extends StatefulWidget {
  const EinkScrollArea({
    super.key,
    required this.child,
    this.reserveMargin = false,
    this.bottomInset = 0,
  });
  final bool reserveMargin;
  final double bottomInset;
  final Widget child;

  @override
  State<EinkScrollArea> createState() => _EinkScrollAreaState();
}

class _EinkScrollAreaState extends State<EinkScrollArea> {
  ScrollableState? _target;

  bool _metrics(ScrollMetricsNotification notice) {
    if (notice.depth != 0 || notice.metrics.axis != Axis.vertical) return false;
    final target =
        notice.metrics.maxScrollExtent > notice.metrics.minScrollExtent
        ? Scrollable.maybeOf(notice.context)
        : null;
    if (_target != target) setState(() => _target = target);
    return false;
  }

  void _move(int direction) {
    final target = _target;
    if (target == null || !target.mounted) return;
    final position = target.position;
    if (!position.hasContentDimensions || !position.hasPixels) return;
    final sign = position.axisDirection == AxisDirection.up ? -1 : 1;
    final offset =
        position.pixels + direction * sign * position.viewportDimension * .85;
    position.jumpTo(
      offset.clamp(position.minScrollExtent, position.maxScrollExtent),
    );
  }

  @override
  Widget build(BuildContext context) {
    final prefs = AppearancePreferences.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([prefs, einkModeNotifier]),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: _metrics,
        child: widget.child,
      ),
      builder: (context, child) {
        final visible =
            _target?.mounted == true &&
            einkModeNotifier.value &&
            prefs.einkScroll;
        // Keep the same line breaks when opening or closing over text.
        final gutter = visible && widget.reserveMargin ? 48.0 : 0.0;
        return Stack(
          fit: StackFit.passthrough,
          children: [
            Padding(
              padding: EdgeInsets.only(
                left: prefs.einkScrollLeft ? gutter : 0,
                right: prefs.einkScrollLeft ? 0 : gutter,
              ),
              child: child,
            ),
            if (visible)
              Positioned.fill(
                bottom: widget.bottomInset,
                child: _ScrollButtons(move: _move),
              ),
          ],
        );
      },
    );
  }
}

class _ScrollButtons extends StatefulWidget {
  const _ScrollButtons({required this.move});
  final ValueChanged<int> move;

  @override
  State<_ScrollButtons> createState() => _ScrollButtonsState();
}

class _ScrollButtonsState extends State<_ScrollButtons> {
  static const _size = 48.0;
  static const _divider = SizedBox(
    width: _size - 4,
    child: Divider(height: 0, thickness: 1, color: Colors.black),
  );
  bool _open = false;
  Offset? _drag;

  Widget _button(String label, IconData icon, VoidCallback action) => Semantics(
    label: label,
    button: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: action,
      child: SizedBox.square(
        dimension: _size,
        child: Icon(
          icon,
          color: Colors.black,
          size: icon == Icons.close || icon == Icons.swap_vert ? 25 : 36,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      const inset = 8.0;
      final width = box.maxWidth;
      final height = box.maxHeight;
      if (width < _size + 2 * inset || height < _size * 3 + 2 * inset) {
        return const SizedBox.shrink();
      }
      final prefs = AppearancePreferences.instance;
      final expanded = _open;
      final half = expanded ? _size * 1.5 : _size / 2;
      final right = width - inset - _size;
      final anchor = Offset(
        prefs.einkScrollLeft ? inset : right,
        height * prefs.einkScrollY,
      );
      Offset bounded(Offset point) => Offset(
        point.dx.clamp(inset, right),
        point.dy.clamp(half + inset, height - half - inset),
      );
      final center = bounded(_drag ?? anchor);
      return Stack(
        children: [
          Positioned(
            left: center.dx,
            top: center.dy - half,
            child: GestureDetector(
              onPanStart: (_) => _drag = center,
              onPanUpdate: (details) => setState(
                () => _drag = bounded((_drag ?? center) + details.delta),
              ),
              onPanCancel: () => setState(() => _drag = null),
              onPanEnd: (_) async {
                final point = _drag ?? center;
                setState(() => _drag = null);
                try {
                  await prefs.setEinkScrollPosition(
                    point.dx < (width - _size) / 2,
                    point.dy / height,
                  );
                } catch (_) {
                  if (context.mounted) {
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      const SnackBar(content: Text('悬浮按钮位置保存失败')),
                    );
                  }
                }
              },
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(_size / 2),
                  border: Border.all(color: Colors.black, width: 1.6),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (expanded) ...[
                      _button(
                        '向上滚动',
                        Icons.arrow_drop_up,
                        () => widget.move(-1),
                      ),
                      _divider,
                    ],
                    _button(
                      expanded ? '收起滚动按钮' : '展开滚动按钮',
                      expanded ? Icons.close : Icons.swap_vert,
                      () => setState(() => _open = !_open),
                    ),
                    if (expanded) ...[
                      _divider,
                      _button(
                        '向下滚动',
                        Icons.arrow_drop_down,
                        () => widget.move(1),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}
