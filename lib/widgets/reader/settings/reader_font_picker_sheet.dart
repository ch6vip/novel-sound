import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../../services/reader_device.dart';
import '../../../services/reader_preferences.dart';
import '../../system_insets_scope.dart';
import '../reader_theme.dart';
import 'reader_settings_widgets.dart';

/// 字体选择结果。内置宋体不是导入文件，因此由 [builtinSerif] 明确区分，
/// 避免用空路径或显示名称猜测字体来源。
typedef ReaderFontSelection = ({String path, String name, bool builtinSerif});

/// 小号字体选择器：跟随界面字体 / 内置宋体 / 导入字体。
Future<ReaderFontSelection?> showReaderFontPicker({
  required BuildContext context,
  required ReaderThemePreset preset,
  required String currentPath,
  required String currentName,
  required Future<ReaderFont?> Function() onPickFont,
  required bool currentBuiltinSerif,
}) {
  return showModalBottomSheet<ReaderFontSelection>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (context) => RawSystemInsets(
      child: _ReaderFontPickerSheet(
        preset: preset,
        currentPath: currentPath,
        currentName: currentName,
        onPickFont: onPickFont,
        currentBuiltinSerif: currentBuiltinSerif,
      ),
    ),
  );
}

class _ReaderFontPickerSheet extends StatefulWidget {
  const _ReaderFontPickerSheet({
    required this.preset,
    required this.currentPath,
    required this.currentName,
    required this.onPickFont,
    required this.currentBuiltinSerif,
  });

  final ReaderThemePreset preset;
  final String currentPath;
  final String currentName;
  final Future<ReaderFont?> Function() onPickFont;
  final bool currentBuiltinSerif;

  @override
  State<_ReaderFontPickerSheet> createState() => _ReaderFontPickerSheetState();
}

class _ReaderFontPickerSheetState extends State<_ReaderFontPickerSheet> {
  bool _importing = false;
  late final _currentFamily = ReaderFonts.load(widget.currentPath);
  String? _pendingFamily;
  ReaderFontSelection? _selection;
  String? _error;

  bool get _busy => _importing || _selection != null;

  void _followInterface() => _select((path: '', name: '', builtinSerif: false));

  Future<void> _select(ReaderFontSelection selection, {String? family}) async {
    if (_selection != null) return;
    final route = ModalRoute.of(context);
    if (route?.isCurrent != true) return;
    setState(() {
      _selection = selection;
      _pendingFamily = family;
    });
    await Future<void>.delayed(const Duration(milliseconds: 180));
    if (!mounted) return;
    // 反馈期间可能已返回或打开其他页面，延迟回调只能关闭本面板。
    if (route?.isCurrent != true) {
      setState(() {
        _pendingFamily = null;
        _selection = null;
      });
      return;
    }
    Navigator.pop(context, selection);
  }

  Future<void> _import() async {
    if (_busy) return;
    setState(() {
      _importing = true;
      _error = null;
    });
    try {
      final font = await widget.onPickFont();
      if (!mounted ||
          font == null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final family = await ReaderFonts.load(font.path);
      if (!mounted) return;
      await _select((
        path: font.path,
        name: font.name,
        builtinSerif: false,
      ), family: family);
    } catch (error) {
      if (!mounted) return;
      setState(
        () => _error = error is ReaderFontLimitException
            ? '已导入字体过多，重启应用后可继续更换字体'
            : error is PlatformException
            ? error.message ?? '字体导入失败，请重新选择'
            : '无法载入字体，请选择有效的 TTF、OTF 或 TTC 文件',
      );
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    final selection =
        _selection ??
        (
          path: widget.currentPath,
          name: widget.currentName,
          builtinSerif: widget.currentBuiltinSerif,
        );
    final hasCustom = selection.path.isNotEmpty;
    final builtinSelected = selection.builtinSerif && !hasCustom;
    return ReaderSettingsSheetFrame(
      preset: widget.preset,
      title: '字体',
      closeTooltip: '关闭字体设置',
      scrollKey: const ValueKey('reader-font-scroll'),
      maxHeightFactor: 0.7,
      children: [
        _fontOption(
          chip: ReaderSettingsChip(
            key: const ValueKey('reader-font-system'),
            label: '跟随界面字体',
            selected: !hasCustom && !builtinSelected,
            onTap: _busy ? null : _followInterface,
          ),
          preview: _preview(
            'system',
            Theme.of(context).textTheme.bodyLarge?.fontFamily,
          ),
        ),
        _fontOption(
          chip: ReaderSettingsChip(
            key: const ValueKey('reader-font-serif'),
            label: '宋体',
            selected: builtinSelected,
            onTap: _busy
                ? null
                : () => _select((path: '', name: '宋体', builtinSerif: true)),
          ),
          preview: _preview('serif', 'Home Serif'),
        ),
        _fontOption(
          tapPreview: false,
          chip: ReaderSettingsChip(
            key: const ValueKey('reader-font-import'),
            label: '导入字体',
            selected: hasCustom,
            onTap: _busy ? null : _import,
          ),
          preview: hasCustom
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '当前字体：${selection.name}',
                      style: TextStyle(
                        color: preset.paletteOf(context).mutedTextColor,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _customPreview(),
                    const SizedBox(height: 12),
                    ReaderSettingsChip(
                      key: const ValueKey('reader-font-remove'),
                      label: '移除导入字体',
                      selected: false,
                      onTap: _busy ? null : _followInterface,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '仅恢复跟随界面字体，保留原文件',
                      style: TextStyle(
                        color: preset.paletteOf(context).mutedTextColor,
                        fontSize: 12,
                      ),
                    ),
                  ],
                )
              : null,
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              _error!,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 12,
              ),
            ),
          ),
      ],
    );
  }

  Widget _customPreview() {
    // 新导入的字体仅在选择反馈期间试用，取消选择时恢复原先的预览。
    if (_pendingFamily != null) return _preview('custom', _pendingFamily);
    return FutureBuilder<String?>(
      future: _currentFamily,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Semantics(
            liveRegion: true,
            child: Text(
              snapshot.error is ReaderFontLimitException
                  ? '字体预览数量已达上限，重启应用后重试'
                  : '字体预览失败，请重新导入或移除当前字体',
              key: const ValueKey('reader-font-preview-error'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          );
        }
        if (!snapshot.hasData) {
          return const Text('正在加载字体预览…');
        }
        return _preview('custom', snapshot.data);
      },
    );
  }

  Widget _fontOption({
    required ReaderSettingsChip chip,
    Widget? preview,
    bool tapPreview = true,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        chip,
        if (preview != null) ...[
          const SizedBox(height: 8),
          if (tapPreview)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: chip.onTap,
              child: SizedBox(width: double.infinity, child: preview),
            )
          else
            preview,
        ],
      ],
    ),
  );

  Widget _preview(String source, String? family) => Text(
    '永字八法 天地玄黄',
    key: ValueKey('reader-font-preview-$source'),
    style: TextStyle(
      fontFamily: family,
      fontSize: 18,
      color: widget.preset.paletteOf(context).textColor,
    ),
  );
}
