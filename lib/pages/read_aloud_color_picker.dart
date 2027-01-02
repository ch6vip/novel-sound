import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/read_aloud_color_picker.dart';
import 'read_aloud_surface.dart';

class ReadAloudColorCaptureException implements Exception {
  const ReadAloudColorCaptureException(this.message);
  final String message;
}

/// A background-only frame. Sampling uses the same unscaled RGBA pixels that
/// are displayed, and never reads text, controls, or another application.
class ReadAloudColorSnapshot {
  ReadAloudColorSnapshot({required this.image, required this.rgba});

  final ui.Image image;
  final ByteData rgba;

  int pixel(int x, int y) {
    final offset =
        (y.clamp(0, image.height - 1) * image.width +
            x.clamp(0, image.width - 1)) *
        4;
    return 0xff000000 |
        (rgba.getUint8(offset) << 16) |
        (rgba.getUint8(offset + 1) << 8) |
        rgba.getUint8(offset + 2);
  }

  static int coordinate(double position, double viewport, int pixels) =>
      !position.isFinite || !viewport.isFinite || viewport <= 0 || pixels <= 0
      ? 0
      : (position * pixels / viewport).floor().clamp(0, pixels - 1);

  void dispose() => image.dispose();

  static Future<ReadAloudColorSnapshot> capture(
    GlobalKey key, {
    required double pixelRatio,
  }) async {
    await WidgetsBinding.instance.endOfFrame;
    final source = key.currentContext;
    if (source == null || !source.mounted) throw StateError('背景尚未绘制');
    var externalSurface = false;
    void inspect(Element element) {
      // Texture-backed AndroidView and Flutter scene painters remain readable.
      // Hybrid platform views use a separate surface outside this image.
      if (element.widget is PlatformViewSurface ||
          element.widget is UiKitView) {
        externalSurface = true;
      } else if (!externalSurface) {
        element.visitChildElements(inspect);
      }
    }

    if (source is Element) inspect(source);
    if (externalSurface) {
      throw const ReadAloudColorCaptureException(
        '当前外部原生特效不支持吸管取色。请切换为内置背景或静态备用图后重试。',
      );
    }
    final boundary = source.findRenderObject();
    if (boundary is! RenderRepaintBoundary || boundary.debugNeedsPaint) {
      throw StateError('背景尚未绘制');
    }
    if (boundary.size.isEmpty ||
        !pixelRatio.isFinite ||
        pixelRatio <= 0 ||
        boundary.size.width * boundary.size.height * pixelRatio * pixelRatio >
            12000000) {
      throw StateError('背景图像尺寸超出取色范围');
    }
    final image = await boundary.toImage(pixelRatio: pixelRatio);
    try {
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) throw StateError('背景像素不可用');
      return ReadAloudColorSnapshot(image: image, rgba: rgba);
    } catch (_) {
      image.dispose();
      rethrow;
    }
  }
}

/// Registers only the full-size player's background. A book's settings can
/// sample this frame from a separate modal route without hiding business UI
/// or capturing the drawer, controls, text, or another book's player.
class ReadAloudBackgroundCapture extends StatefulWidget {
  const ReadAloudBackgroundCapture({
    super.key,
    required this.bookId,
    required this.child,
  });

  final String? bookId;
  final Widget child;
  static final _sources = <String, List<_ReadAloudBackgroundCaptureState>>{};

  static Future<ReadAloudColorSnapshot>? captureFor(String bookId) {
    final sources = _sources[bookId];
    if (sources == null || sources.isEmpty) return null;
    return sources.last._capture();
  }

  @override
  State<ReadAloudBackgroundCapture> createState() =>
      _ReadAloudBackgroundCaptureState();
}

class _ReadAloudBackgroundCaptureState
    extends State<ReadAloudBackgroundCapture> {
  final _boundary = GlobalKey();

  void _register() {
    final bookId = widget.bookId;
    if (bookId != null) {
      (ReadAloudBackgroundCapture._sources[bookId] ??= []).add(this);
    }
  }

  void _unregister(String? bookId) {
    if (bookId == null) return;
    final sources = ReadAloudBackgroundCapture._sources[bookId];
    sources?.remove(this);
    if (sources?.isEmpty == true) {
      ReadAloudBackgroundCapture._sources.remove(bookId);
    }
  }

  @override
  void initState() {
    super.initState();
    _register();
  }

  @override
  void didUpdateWidget(ReadAloudBackgroundCapture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bookId != widget.bookId) {
      _unregister(oldWidget.bookId);
      _register();
    }
  }

  @override
  void dispose() {
    _unregister(widget.bookId);
    super.dispose();
  }

  Future<ReadAloudColorSnapshot> _capture() async {
    final bookId = widget.bookId;
    final snapshot = await ReadAloudColorSnapshot.capture(
      _boundary,
      pixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
    if (!mounted || widget.bookId != bookId) {
      snapshot.dispose();
      throw StateError('取色期间已切换书籍或关闭播放器');
    }
    return snapshot;
  }

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(key: _boundary, child: widget.child);
}

/// NG's inline listening picker writes each valid selection immediately.
/// The original swatch restores this session's starting color, while reset
/// restores the listening default. The surrounding drawer owns scrolling.
class ReadAloudColorPicker extends StatefulWidget {
  const ReadAloudColorPicker({
    super.key,
    required this.initialColor,
    required this.onColorChanged,
    required this.onBack,
    required this.captureBackground,
    this.preview,
    this.savedColors,
  });

  final int initialColor;
  final Future<void> Function(int color) onColorChanged;
  final VoidCallback onBack;
  final Future<ReadAloudColorSnapshot> Function() captureBackground;
  final Widget? preview;
  final ReadAloudSavedColorsStore? savedColors;

  @override
  State<ReadAloudColorPicker> createState() => _ReadAloudColorPickerState();
}

class _ReadAloudColorPickerState extends State<ReadAloudColorPicker> {
  late final state = ReadAloudColorPickerState(widget.initialColor);
  late final originalColor = state.color;
  late final _hex = TextEditingController(text: state.hexInput);
  late final _rgb = [
    for (final value in state.rgbInputs) TextEditingController(text: value),
  ];
  late int _lastReported;
  ReadAloudSavedColorsStore get history =>
      widget.savedColors ?? ReadAloudSavedColorsStore.instance;
  bool _historyReady = false,
      _historyBusy = false,
      _sampling = false,
      _saving = false;
  int _writeRevision = 0;
  String? _message, _saveError;

  @override
  void initState() {
    super.initState();
    _lastReported = state.color;
    state.addListener(_changed);
    unawaited(_loadHistory());
  }

  @override
  void dispose() {
    state.removeListener(_changed);
    state.dispose();
    _hex.dispose();
    for (final controller in _rgb) {
      controller.dispose();
    }
    super.dispose();
  }

  void _syncText(TextEditingController controller, String text) {
    if (controller.text == text) return;
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _changed() {
    _syncText(_hex, state.hexInput);
    for (var i = 0; i < 3; i++) {
      _syncText(_rgb[i], state.rgbInputs[i]);
    }
    setState(() {});
    if (state.isInputValid && state.color != _lastReported) {
      _lastReported = state.color;
      unawaited(_commit(state.color));
    }
  }

  Future<void> _commit(int color) async {
    final revision = ++_writeRevision;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await widget.onColorChanged(color);
    } catch (_) {
      if (mounted && revision == _writeRevision) {
        setState(() => _saveError = '背景颜色未能保存，请重试。');
      }
    } finally {
      if (mounted && revision == _writeRevision) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _loadHistory() async {
    try {
      await history.load();
      if (mounted) {
        setState(() {
          _historyReady = true;
          _message = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _message = '保存颜色读取失败，请重试。');
    }
  }

  Future<void> _saveColor() async {
    if (!_historyReady || _historyBusy || !state.isInputValid) return;
    setState(() => _historyBusy = true);
    try {
      final result = await history.add(state.color);
      if (mounted) {
        setState(
          () => _message = switch (result) {
            ReadAloudSavedColorResult.added => '颜色已保存。',
            ReadAloudSavedColorResult.alreadySaved => '此颜色已经保存。',
            ReadAloudSavedColorResult.full => '最多保存 7 个颜色，请先长按删除一个。',
          },
        );
      }
    } catch (_) {
      if (mounted) setState(() => _message = '颜色未能保存，请重试。');
    } finally {
      if (mounted) setState(() => _historyBusy = false);
    }
  }

  Future<void> _removeColor(int color) async {
    if (_historyBusy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ReadAloudDialog(
        title: const Text('删除保存颜色'),
        content: Text('删除 ${ReadAloudColorPickerState.formatHex(color)}？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _historyBusy = true);
    try {
      await history.remove(color);
      if (mounted) setState(() => _message = '已删除保存颜色。');
    } catch (_) {
      if (mounted) setState(() => _message = '颜色未能删除，请重试。');
    } finally {
      if (mounted) setState(() => _historyBusy = false);
    }
  }

  Future<void> _sample() async {
    if (_sampling) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _sampling = true);
    ReadAloudColorSnapshot? snapshot;
    try {
      snapshot = await widget.captureBackground();
      if (!mounted) return;
      final screen = InheritedTheme.captureAll(
        context,
        ReadAloudColorEyedropper(snapshot: snapshot),
      );
      final route = MaterialPageRoute<int>(
        fullscreenDialog: true,
        builder: (_) => screen,
      );
      final selected = await Navigator.of(context).push<int>(route);
      if (mounted && selected != null) state.setColor(selected);
      await route.completed;
    } on ReadAloudColorCaptureException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (_) {
      if (mounted) setState(() => _message = '背景取色失败，请等待预览显示后重试。');
    } finally {
      snapshot?.dispose();
      if (mounted) setState(() => _sampling = false);
    }
  }

  Widget _swatch(
    int color,
    String label, {
    VoidCallback? onTap,
    VoidCallback? onLongPress,
    bool selected = false,
    Key? key,
  }) => Semantics(
    key: key,
    button: onTap != null,
    selected: selected,
    label: '$label ${ReadAloudColorPickerState.formatHex(color)}',
    customSemanticsActions: onLongPress == null
        ? null
        : {const CustomSemanticsAction(label: '删除保存颜色'): onLongPress},
    child: Tooltip(
      message: '$label ${ReadAloudColorPickerState.formatHex(color)}',
      child: InkResponse(
        onTap: onTap,
        onLongPress: onLongPress,
        radius: 24,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: Color(color),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Theme.of(context).colorScheme.onSurface,
                  width: selected ? 2 : .75,
                ),
              ),
              child: selected
                  ? Icon(
                      LucideIcons.check,
                      size: 18,
                      color: Color(color).computeLuminance() > .45
                          ? Colors.black
                          : Colors.white,
                    )
                  : null,
            ),
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              key: const ValueKey('read-aloud-color-picker-back'),
              tooltip: '返回背景设置',
              onPressed: _saving ? null : widget.onBack,
              icon: const Icon(LucideIcons.chevron_left),
            ),
            const Expanded(
              child: Text(
                '自定义颜色',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
            ),
            IconButton(
              key: const ValueKey('read-aloud-color-eyedropper'),
              tooltip: _sampling ? '正在读取背景' : '吸管取色',
              onPressed: _sampling ? null : _sample,
              icon: const Icon(LucideIcons.pipette),
            ),
          ],
        ),
        if (widget.preview != null) ...[
          widget.preview!,
          const SizedBox(height: 12),
        ],
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final mode in ReadAloudColorPickerMode.values)
              ChoiceChip(
                key: ValueKey('read-aloud-color-mode-${mode.name}'),
                label: Text(switch (mode) {
                  ReadAloudColorPickerMode.grid => '色板',
                  ReadAloudColorPickerMode.spectrum => '光谱',
                  ReadAloudColorPickerMode.rgb => 'RGB',
                }),
                selected: state.mode == mode,
                onSelected: (_) {
                  FocusManager.instance.primaryFocus?.unfocus();
                  final discarded = state.setMode(mode);
                  if (discarded) {
                    setState(() => _message = '未完成的 RGB 输入已还原为当前颜色。');
                  }
                },
              ),
          ],
        ),
        const SizedBox(height: 12),
        switch (state.mode) {
          ReadAloudColorPickerMode.grid => _ColorGrid(state: state),
          ReadAloudColorPickerMode.spectrum => _ColorSpectrum(state: state),
          ReadAloudColorPickerMode.rgb => Column(
            children: [
              for (var channel = 0; channel < 3; channel++) _rgbRow(channel),
            ],
          ),
        },
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _swatch(
                  originalColor,
                  '原色',
                  onTap: () => state.setColor(originalColor),
                  key: const ValueKey('read-aloud-color-original'),
                ),
                const Text('原色'),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [_swatch(state.color, '当前颜色'), const Text('当前')],
            ),
            TextButton.icon(
              key: const ValueKey('read-aloud-color-reset'),
              onPressed: () =>
                  state.setColor(ReadAloudColorPickerState.defaultColor),
              icon: const Icon(LucideIcons.rotate_ccw, size: 16),
              label: const Text('重置'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('read-aloud-color-hex'),
          controller: _hex,
          maxLength: 9,
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(
            labelText: 'HEX 颜色',
            hintText: '#RRGGBB / #FFRRGGBB',
            helperText: '背景使用不透明颜色',
            helperMaxLines: 3,
            errorMaxLines: 3,
            errorText: state.hexError ? '请输入 6 或 8 位十六进制颜色' : null,
          ),
          onChanged: state.editHex,
        ),
        const SizedBox(height: 12),
        const Text('保存颜色 · 长按删除'),
        const SizedBox(height: 4),
        Wrap(
          spacing: 2,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_historyReady)
              for (final color in history.colors)
                _swatch(
                  color,
                  '保存颜色',
                  selected: state.color == color,
                  key: ValueKey('read-aloud-saved-color-$color'),
                  onTap: () => state.setColor(color),
                  onLongPress: () => unawaited(_removeColor(color)),
                ),
            IconButton(
              key: const ValueKey('read-aloud-color-save'),
              tooltip: '保存当前颜色',
              onPressed: _historyReady && !_historyBusy && state.isInputValid
                  ? _saveColor
                  : null,
              icon: const Icon(LucideIcons.plus),
            ),
            if (!_historyReady)
              TextButton(
                onPressed: _loadHistory,
                child: const Text('重试读取保存颜色'),
              ),
          ],
        ),
        if (_saving) const Text('正在保存背景颜色…', style: TextStyle(fontSize: 12)),
        if (_saveError != null) ...[
          Semantics(
            liveRegion: true,
            child: Text(_saveError!, style: TextStyle(color: colors.error)),
          ),
          TextButton(
            key: const ValueKey('read-aloud-color-retry'),
            onPressed: () => unawaited(_commit(state.color)),
            child: const Text('重试保存背景颜色'),
          ),
        ],
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(
              liveRegion: true,
              child: Text(_message!, style: const TextStyle(fontSize: 12)),
            ),
          ),
      ],
    );
  }

  Widget _rgbRow(int channel) {
    final label = const ['红', '绿', '蓝'][channel];
    final shift = (2 - channel) * 8;
    final base = state.color & ~(255 << shift);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('$label ${const ['R', 'G', 'B'][channel]}')),
              Semantics(
                label: '$label，0 到 255',
                child: SizedBox(
                  width: math.min(
                    120,
                    MediaQuery.textScalerOf(context).scale(64),
                  ),
                  child: TextField(
                    key: ValueKey('read-aloud-color-rgb-$channel'),
                    controller: _rgb[channel],
                    keyboardType: TextInputType.number,
                    maxLength: 3,
                    textAlign: TextAlign.center,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 6,
                      ),
                      counterText: '',
                      semanticCounterText: '$label，0 到 255',
                      enabledBorder: OutlineInputBorder(
                        borderSide: BorderSide(
                          color: state.rgbErrors[channel]
                              ? Theme.of(context).colorScheme.error
                              : Theme.of(context).colorScheme.outline,
                        ),
                      ),
                    ),
                    onChanged: (text) => state.editRgb(channel, text),
                  ),
                ),
              ),
            ],
          ),
          if (state.rgbErrors[channel])
            Text(
              '请输入 0 到 255',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          _ColorSlider(
            key: ValueKey('read-aloud-color-rgb-slider-$channel'),
            label: label,
            value: state.channels[channel].toDouble(),
            maximum: 255,
            colors: [Color(base), Color(base | (255 << shift))],
            onChanged: (value) => state.setRgb(channel, value.round()),
          ),
        ],
      ),
    );
  }
}

class _ColorGrid extends StatelessWidget {
  const _ColorGrid({required this.state});
  final ReadAloudColorPickerState state;

  @override
  Widget build(BuildContext context) {
    final palette = ReadAloudColorPickerState.gridColors;
    final selected = palette.indexOf(state.color);
    int nextIndex(int delta) =>
        ((selected < 0 ? 0 : selected) + delta).clamp(0, 119);
    void step(int delta) => state.setColor(palette[nextIndex(delta)]);
    return Focus(
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final delta = _arrowDelta(event.logicalKey, vertical: 12);
        if (delta == null) return KeyEventResult.ignored;
        step(delta);
        return KeyEventResult.handled;
      },
      child: Semantics(
        label: '颜色色板，12 列 10 行',
        value: ReadAloudColorPickerState.formatHex(state.color),
        increasedValue: ReadAloudColorPickerState.formatHex(
          palette[nextIndex(1)],
        ),
        decreasedValue: ReadAloudColorPickerState.formatHex(
          palette[nextIndex(-1)],
        ),
        onIncrease: () => step(1),
        onDecrease: () => step(-1),
        customSemanticsActions: {
          const CustomSemanticsAction(label: '上一行'): () => step(-12),
          const CustomSemanticsAction(label: '下一行'): () => step(12),
        },
        child: LayoutBuilder(
          builder: (context, bounds) {
            void select(Offset point) {
              final x = ReadAloudColorSnapshot.coordinate(
                point.dx,
                bounds.maxWidth,
                12,
              );
              final y = ReadAloudColorSnapshot.coordinate(point.dy, 244, 10);
              state.setColor(palette[y * 12 + x]);
            }

            return GestureDetector(
              key: const ValueKey('read-aloud-color-grid'),
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => select(d.localPosition),
              onPanStart: (d) => select(d.localPosition),
              onPanUpdate: (d) => select(d.localPosition),
              child: CustomPaint(
                size: Size(bounds.maxWidth, 244),
                painter: _GridPainter(selected),
              ),
            );
          },
        ),
      ),
    );
  }
}

int? _arrowDelta(LogicalKeyboardKey key, {int vertical = 1}) {
  if (key == LogicalKeyboardKey.arrowLeft) return -1;
  if (key == LogicalKeyboardKey.arrowRight) return 1;
  if (key == LogicalKeyboardKey.arrowUp) return -vertical;
  if (key == LogicalKeyboardKey.arrowDown) return vertical;
  return null;
}

class _GridPainter extends CustomPainter {
  _GridPainter(this.selected);
  final int selected;

  @override
  void paint(Canvas canvas, Size size) {
    final palette = ReadAloudColorPickerState.gridColors;
    for (var i = 0; i < palette.length; i++) {
      final rect = Rect.fromLTWH(
        i % 12 * size.width / 12,
        i ~/ 12 * size.height / 10,
        size.width / 12 + .5,
        size.height / 10 + .5,
      );
      canvas.drawRect(rect, Paint()..color = Color(palette[i]));
      if (i == selected) {
        canvas.drawRect(
          rect.deflate(2),
          Paint()
            ..color = Colors.black
            ..style = PaintingStyle.stroke
            ..strokeWidth = 4,
        );
        canvas.drawRect(
          rect.deflate(2),
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) => old.selected != selected;
}

class _ColorSpectrum extends StatelessWidget {
  const _ColorSpectrum({required this.state});
  final ReadAloudColorPickerState state;

  @override
  Widget build(BuildContext context) {
    void adjust(double ds, double dv) =>
        state.setSaturationValue(state.saturation + ds, state.value + dv);
    return Column(
      children: [
        Focus(
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
              return KeyEventResult.ignored;
            }
            final key = event.logicalKey;
            if (key == LogicalKeyboardKey.arrowLeft) {
              adjust(-.01, 0);
            } else if (key == LogicalKeyboardKey.arrowRight) {
              adjust(.01, 0);
            } else if (key == LogicalKeyboardKey.arrowUp) {
              adjust(0, .01);
            } else if (key == LogicalKeyboardKey.arrowDown) {
              adjust(0, -.01);
            } else {
              return KeyEventResult.ignored;
            }
            return KeyEventResult.handled;
          },
          child: Semantics(
            label: '光谱',
            value:
                '饱和度 ${(state.saturation * 100).round()}%，亮度 ${(state.value * 100).round()}%',
            customSemanticsActions: {
              const CustomSemanticsAction(label: '增加饱和度'): () => adjust(.05, 0),
              const CustomSemanticsAction(label: '降低饱和度'): () =>
                  adjust(-.05, 0),
              const CustomSemanticsAction(label: '增加亮度'): () => adjust(0, .05),
              const CustomSemanticsAction(label: '降低亮度'): () => adjust(0, -.05),
            },
            child: LayoutBuilder(
              builder: (context, bounds) {
                void select(Offset point) => state.setSaturationValue(
                  (point.dx - 12) / math.max(1, bounds.maxWidth - 24),
                  1 - (point.dy - 12) / 176,
                );
                return GestureDetector(
                  key: const ValueKey('read-aloud-color-spectrum'),
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (d) => select(d.localPosition),
                  onPanStart: (d) => select(d.localPosition),
                  onPanUpdate: (d) => select(d.localPosition),
                  child: CustomPaint(
                    size: Size(bounds.maxWidth, 200),
                    painter: _SpectrumPainter(
                      state.hue,
                      state.saturation,
                      state.value,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        _ColorSlider(
          key: const ValueKey('read-aloud-color-hue'),
          label: '色相',
          value: state.hue,
          maximum: 360,
          colors: const [
            Color(0xffff0000),
            Color(0xffffff00),
            Color(0xff00ff00),
            Color(0xff00ffff),
            Color(0xff0000ff),
            Color(0xffff00ff),
            Color(0xffff0000),
          ],
          onChanged: state.setHue,
        ),
      ],
    );
  }
}

class _SpectrumPainter extends CustomPainter {
  _SpectrumPainter(this.hue, this.saturation, this.value);
  final double hue, saturation, value;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      12,
      12,
      math.max(1, size.width - 24),
      size.height - 24,
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: [Colors.white, HSVColor.fromAHSV(1, hue, 1, 1).toColor()],
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black],
        ).createShader(rect),
    );
    _drawThumb(
      canvas,
      Offset(
        rect.left + saturation * rect.width,
        rect.top + (1 - value) * rect.height,
      ),
      9,
    );
  }

  @override
  bool shouldRepaint(_SpectrumPainter old) =>
      old.hue != hue || old.saturation != saturation || old.value != value;
}

void _drawThumb(Canvas canvas, Offset position, double radius) {
  canvas.drawCircle(
    position,
    radius,
    Paint()
      ..color = Colors.black
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4,
  );
  canvas.drawCircle(
    position,
    radius,
    Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2,
  );
}

class _ColorSlider extends StatelessWidget {
  const _ColorSlider({
    super.key,
    required this.label,
    required this.value,
    required this.maximum,
    required this.colors,
    required this.onChanged,
  });
  final String label;
  final double value, maximum;
  final List<Color> colors;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Focus(
    onKeyEvent: (_, event) {
      if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
        return KeyEventResult.ignored;
      }
      final delta = _arrowDelta(event.logicalKey);
      if (delta == null) return KeyEventResult.ignored;
      final direction = event.logicalKey == LogicalKeyboardKey.arrowUp
          ? 1
          : event.logicalKey == LogicalKeyboardKey.arrowDown
          ? -1
          : delta;
      onChanged((value + direction).clamp(0, maximum));
      return KeyEventResult.handled;
    },
    child: Semantics(
      label: label,
      slider: true,
      value: '${value.round()}',
      increasedValue: '${math.min(maximum, value + 1).round()}',
      decreasedValue: '${math.max(0, value - 1).round()}',
      onIncrease: () => onChanged((value + 1).clamp(0, maximum)),
      onDecrease: () => onChanged((value - 1).clamp(0, maximum)),
      child: LayoutBuilder(
        builder: (context, bounds) {
          void select(Offset p) => onChanged(
            ((p.dx - 13) / math.max(1, bounds.maxWidth - 26) * maximum).clamp(
              0,
              maximum,
            ),
          );
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => select(d.localPosition),
            onPanStart: (d) => select(d.localPosition),
            onPanUpdate: (d) => select(d.localPosition),
            child: CustomPaint(
              size: Size(bounds.maxWidth, 44),
              painter: _SliderPainter(value / maximum, colors),
            ),
          );
        },
      ),
    ),
  );
}

class _SliderPainter extends CustomPainter {
  _SliderPainter(this.fraction, this.colors);
  final double fraction;
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(13, 10, math.max(1, size.width - 26), 24);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(12)),
      Paint()..shader = LinearGradient(colors: colors).createShader(rect),
    );
    _drawThumb(canvas, Offset(13 + fraction * rect.width, 22), 13);
  }

  @override
  bool shouldRepaint(_SliderPainter old) =>
      old.fraction != fraction || old.colors != colors;
}

/// Fullscreen background sampler with an 11 by 11 pixel magnifier. Keyboard
/// and screen-reader controls move through actual source pixels.
class ReadAloudColorEyedropper extends StatefulWidget {
  const ReadAloudColorEyedropper({super.key, required this.snapshot});
  final ReadAloudColorSnapshot snapshot;

  @override
  State<ReadAloudColorEyedropper> createState() =>
      _ReadAloudColorEyedropperState();
}

class _ReadAloudColorEyedropperState extends State<ReadAloudColorEyedropper> {
  late int x = widget.snapshot.image.width ~/ 2,
      y = widget.snapshot.image.height ~/ 2;

  void _move(int dx, int dy) => setState(() {
    x = (x + dx).clamp(0, widget.snapshot.image.width - 1);
    y = (y + dy).clamp(0, widget.snapshot.image.height - 1);
  });

  @override
  Widget build(BuildContext context) {
    final shot = widget.snapshot;
    final color = shot.pixel(x, y);
    final hex =
        '#${(color & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, bounds) {
          final position = Offset(
            (x + .5) * bounds.maxWidth / shot.image.width,
            (y + .5) * bounds.maxHeight / shot.image.height,
          );
          void select(Offset p) => setState(() {
            x = ReadAloudColorSnapshot.coordinate(
              p.dx,
              bounds.maxWidth,
              shot.image.width,
            );
            y = ReadAloudColorSnapshot.coordinate(
              p.dy,
              bounds.maxHeight,
              shot.image.height,
            );
          });
          return Stack(
            fit: StackFit.expand,
            children: [
              Focus(
                autofocus: true,
                onKeyEvent: (_, event) {
                  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                    return KeyEventResult.ignored;
                  }
                  final delta = _arrowDelta(event.logicalKey);
                  if (delta == null) return KeyEventResult.ignored;
                  final vertical =
                      event.logicalKey == LogicalKeyboardKey.arrowUp ||
                      event.logicalKey == LogicalKeyboardKey.arrowDown;
                  _move(vertical ? 0 : delta, vertical ? delta : 0);
                  return KeyEventResult.handled;
                },
                child: Semantics(
                  label: '背景像素取色，拖动选择',
                  value: '$hex，像素 $x，$y',
                  increasedValue:
                      '${ReadAloudColorPickerState.formatHex(shot.pixel(x + 1, y))}，像素 ${math.min(x + 1, shot.image.width - 1)}，$y',
                  decreasedValue:
                      '${ReadAloudColorPickerState.formatHex(shot.pixel(x - 1, y))}，像素 ${math.max(0, x - 1)}，$y',
                  onIncrease: () => _move(1, 0),
                  onDecrease: () => _move(-1, 0),
                  customSemanticsActions: {
                    const CustomSemanticsAction(label: '向上移动一个像素'): () =>
                        _move(0, -1),
                    const CustomSemanticsAction(label: '向下移动一个像素'): () =>
                        _move(0, 1),
                  },
                  child: GestureDetector(
                    key: const ValueKey('read-aloud-eyedropper-surface'),
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (d) => select(d.localPosition),
                    onPanStart: (d) => select(d.localPosition),
                    onPanUpdate: (d) => select(d.localPosition),
                    child: CustomPaint(
                      painter: _PixelPainter(shot, x, y, lens: false),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: (position.dx - 67).clamp(
                  12,
                  math.max(12, bounds.maxWidth - 146),
                ),
                top:
                    (position.dy > bounds.maxHeight * .35
                            ? position.dy - 170
                            : position.dy + 36)
                        .clamp(12, math.max(12, bounds.maxHeight - 220)),
                child: IgnorePointer(
                  child: SizedBox(
                    width: 134,
                    height: 134,
                    child: CustomPaint(
                      painter: _PixelPainter(shot, x, y, lens: true),
                    ),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.topCenter,
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: ReadAloudSurface(
                      radius: 20,
                      padding: const EdgeInsets.all(12),
                      child: const Text('拖动选择背景颜色，点击“使用颜色”应用'),
                    ),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: ReadAloudSurface(
                      radius: 22,
                      padding: const EdgeInsets.all(8),
                      child: Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 12,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          TextButton(
                            key: const ValueKey('read-aloud-eyedropper-cancel'),
                            onPressed: () => Navigator.pop(context),
                            child: const Text('取消'),
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 22,
                                height: 22,
                                decoration: BoxDecoration(
                                  color: Color(color),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurface,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(hex),
                            ],
                          ),
                          FilledButton(
                            key: const ValueKey('read-aloud-eyedropper-use'),
                            onPressed: () => Navigator.pop(context, color),
                            child: const Text('使用颜色'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _PixelPainter extends CustomPainter {
  _PixelPainter(this.shot, this.x, this.y, {required this.lens});
  final ReadAloudColorSnapshot shot;
  final int x, y;
  final bool lens;

  @override
  void paint(Canvas canvas, Size size) {
    if (!lens) {
      canvas.drawImageRect(
        shot.image,
        Rect.fromLTWH(
          0,
          0,
          shot.image.width.toDouble(),
          shot.image.height.toDouble(),
        ),
        Offset.zero & size,
        Paint()..filterQuality = FilterQuality.none,
      );
      _drawThumb(
        canvas,
        Offset(
          (x + .5) * size.width / shot.image.width,
          (y + .5) * size.height / shot.image.height,
        ),
        12,
      );
      return;
    }
    canvas.save();
    canvas.clipPath(Path()..addOval(Offset.zero & size));
    final cell = size.width / 11;
    for (var row = -5; row <= 5; row++) {
      for (var column = -5; column <= 5; column++) {
        canvas.drawRect(
          Rect.fromLTWH(
            (column + 5) * cell,
            (row + 5) * cell,
            cell + .5,
            cell + .5,
          ),
          Paint()..color = Color(shot.pixel(x + column, y + row)),
        );
      }
    }
    final selected = Rect.fromLTWH(5 * cell, 5 * cell, cell, cell);
    canvas.drawRect(
      selected,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    canvas.drawRect(
      selected,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.restore();
    canvas.drawCircle(
      size.center(Offset.zero),
      size.width / 2 - 5,
      Paint()
        ..color = Color(shot.pixel(x, y))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7,
    );
    canvas.drawCircle(
      size.center(Offset.zero),
      size.width / 2 - 1.5,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(_PixelPainter old) =>
      old.shot != shot || old.x != x || old.y != y || old.lens != lens;
}
