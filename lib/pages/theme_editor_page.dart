import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/app_style_tokens.dart';
import '../services/app_theme.dart';
import '../services/app_theme_style.dart';
import '../services/theme_package.dart';
import '../services/theme_package_files.dart';
import '../widgets/shelf/shelf_cover_image.dart' show applyThemeCoverStyle;
import '../widgets/theme_backdrop.dart';
import '../widgets/theme_package_dock.dart';

class ThemeEditorPage extends StatefulWidget {
  const ThemeEditorPage({
    super.key,
    required this.store,
    required this.baseStyle,
    this.package,
  });

  final AppThemeStyleStore store;
  final AppThemeStyle baseStyle;
  final ThemePackage? package;

  @override
  State<ThemeEditorPage> createState() => _ThemeEditorPageState();
}

class _ThemeEditorPageState extends State<ThemeEditorPage> {
  late ThemePackage _draft;
  late ThemePresentation _presentation;
  late final TextEditingController _name;
  final _form = GlobalKey<FormState>();
  Brightness _brightness = Brightness.light;
  bool _dirty = false;
  bool _saving = false;
  bool _saved = false;
  bool _picking = false;
  final _files = ThemePackageFiles();
  final _imagePaths = <String>{};

  Iterable<String?> _paths(ThemePackage theme) {
    final presentation = theme.presentation(Brightness.light);
    return [presentation.dayBackground.path, presentation.nightBackground.path];
  }

  @override
  void initState() {
    super.initState();
    _draft =
        widget.package ??
        ThemePackage(
          id: 'custom.${DateTime.now().microsecondsSinceEpoch}',
          name: '我的主题',
          baseStyle: widget.baseStyle,
          light: ThemeColors.fromTheme(
            AppTheme.createTheme(Brightness.light, style: widget.baseStyle),
          ),
          dark: ThemeColors.fromTheme(
            AppTheme.createTheme(Brightness.dark, style: widget.baseStyle),
          ),
          radius: AppStyleTokens.forStyle(widget.baseStyle).panelRadius,
        );
    _presentation = _draft.presentation(Brightness.light);
    _imagePaths.addAll(_paths(_draft).whereType<String>());
    _name = TextEditingController(text: _draft.name);
  }

  @override
  void dispose() {
    unawaited(_cleanupImages());
    _name.dispose();
    super.dispose();
  }

  Future<void> _cleanupImages() async {
    try {
      await _files.discardDraftBackgrounds(
        _imagePaths,
        retainedPackages: widget.store.themes,
      );
    } catch (_) {
      // A storage cleanup failure cannot discard or invalidate a saved theme.
    }
  }

  void _change(ThemePackage draft) => setState(() {
    _draft = draft;
    _dirty = true;
  });

  void _changePresentation(ThemePresentation presentation) => setState(() {
    _presentation = presentation;
    _draft = _draft.copyWith(
      extensions: presentation.mergeExtensions(_draft.extensions),
    );
    _dirty = true;
  });

  Future<void> _pickBackground() async {
    if (_picking || _saving) return;
    setState(() => _picking = true);
    final mode = _brightness;
    try {
      final next = await _files.pickBackground(_presentation.background(mode));
      if (next == null) return;
      if (next.path != null) _imagePaths.add(next.path!);
      if (!mounted) {
        await _cleanupImages();
        return;
      }
      _changePresentation(
        mode == Brightness.light
            ? _presentation.copyWith(dayBackground: next)
            : _presentation.copyWith(nightBackground: next),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException
                  ? error.message.toString()
                  : '未能选择背景图片，请重试。',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<bool> _discard() async {
    if (!_dirty || _saved) return true;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('放弃未保存的修改？'),
            content: const Text('主题库中的主题不会改变。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('继续编辑'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('放弃修改'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _save() async {
    if (_saving || _picking || !_form.currentState!.validate()) return;
    final draft = _draft.copyWith(name: _name.text.trim());
    final warnings = draft.contrastWarnings;
    if (warnings.isNotEmpty) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('文字对比度偏低'),
          content: SingleChildScrollView(
            child: Text(
              '以下组合低于建议的 4.5:1，可能影响阅读。可以返回调整，也可以继续保存。\n\n${warnings.join('\n')}',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('返回调整'),
            ),
            FilledButton(
              key: const ValueKey('theme-contrast-continue'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('仍然保存'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }
    setState(() => _saving = true);
    final selected = await widget.store.savePackage(draft, select: true);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _saved = selected;
    });
    if (selected) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.pop(context);
      });
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('未能保存主题，请重试。')));
    }
  }

  Future<void> _editColor(
    String label,
    Color color,
    ThemeColors Function(Color) update,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _ColorPicker(
        label: label,
        color: color,
        onChanged: (color) {
          final colors = update(color);
          _change(
            _brightness == Brightness.light
                ? _draft.copyWith(light: colors)
                : _draft.copyWith(dark: colors),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = _draft.colors(_brightness);
    return PopScope(
      canPop: (!_dirty || _saved) && !_saving,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop || _saving) return;
        if (await _discard() && mounted) {
          setState(() => _saved = true);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) Navigator.pop(context);
          });
        }
      },
      child: Builder(
        builder: (context) => Scaffold(
          appBar: AppBar(
            title: Text(widget.package == null ? '新建主题' : '编辑主题'),
            actions: [
              TextButton(
                key: const ValueKey('theme-save'),
                onPressed: _saving || _picking ? null : _save,
                child: Text(_saving ? '保存中…' : '保存并使用'),
              ),
            ],
          ),
          body: Form(
            key: _form,
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                20,
                12,
                20,
                MediaQuery.paddingOf(context).bottom + 24,
              ),
              children: [
                TextFormField(
                  key: const ValueKey('theme-name'),
                  controller: _name,
                  maxLength: 40,
                  decoration: const InputDecoration(labelText: '主题名称'),
                  onChanged: (_) => setState(() => _dirty = true),
                  validator: (value) =>
                      value == null || value.trim().isEmpty ? '请输入主题名称' : null,
                ),
                Text(
                  '基于${_draft.baseStyle.label} · 保留原有布局',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                SegmentedButton<Brightness>(
                  segments: const [
                    ButtonSegment(
                      value: Brightness.light,
                      icon: Icon(Icons.light_mode_outlined),
                      label: Text('浅色'),
                    ),
                    ButtonSegment(
                      value: Brightness.dark,
                      icon: Icon(Icons.dark_mode_outlined),
                      label: Text('深色'),
                    ),
                  ],
                  selected: {_brightness},
                  onSelectionChanged: (values) =>
                      setState(() => _brightness = values.first),
                ),
                const SizedBox(height: 16),
                Theme(
                  data: AppTheme.createTheme(_brightness, package: _draft),
                  child: ThemeBackdrop(
                    presentation: _presentation,
                    colors: colors,
                    brightness: _brightness,
                    child: _ThemePreview(
                      colors: colors,
                      radius: _draft.radius,
                      presentation: _presentation,
                      hasImage:
                          _presentation.background(_brightness).path != null,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text('预设配色', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final preset in _presets)
                      ActionChip(
                        label: Text(preset.$1),
                        avatar: CircleAvatar(backgroundColor: preset.$2.accent),
                        onPressed: () => _change(
                          _draft.copyWith(light: preset.$2, dark: preset.$3),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                for (final entry
                    in <(String, Color, ThemeColors Function(Color))>[
                      (
                        '强调色',
                        colors.accent,
                        (color) =>
                            _draft.colors(_brightness).copyWith(accent: color),
                      ),
                      (
                        '背景',
                        colors.background,
                        (color) => _draft
                            .colors(_brightness)
                            .copyWith(background: color),
                      ),
                      (
                        '卡片',
                        colors.card,
                        (color) =>
                            _draft.colors(_brightness).copyWith(card: color),
                      ),
                      (
                        '正文',
                        colors.text,
                        (color) =>
                            _draft.colors(_brightness).copyWith(text: color),
                      ),
                      (
                        '次要文字',
                        colors.muted,
                        (color) =>
                            _draft.colors(_brightness).copyWith(muted: color),
                      ),
                    ])
                  ListTile(
                    key: ValueKey('theme-color-${entry.$1}'),
                    contentPadding: EdgeInsets.zero,
                    leading: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: entry.$2,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: colors.line),
                      ),
                    ),
                    title: Text(entry.$1),
                    subtitle: Text(_hex(entry.$2)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => _editColor(entry.$1, entry.$2, entry.$3),
                  ),
                const SizedBox(height: 8),
                Text('面板圆角 · ${_draft.radius.round()} dp'),
                Slider(
                  key: const ValueKey('theme-radius'),
                  value: _draft.radius,
                  max: 32,
                  divisions: 32,
                  label: '${_draft.radius.round()} dp',
                  onChanged: (value) => _change(_draft.copyWith(radius: value)),
                ),
                const SizedBox(height: 12),
                Text('主题背景图', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(
                  _presentation.background(_brightness).path == null
                      ? '当前${_brightness == Brightness.light ? '白天' : '夜间'}未设置图片'
                      : '已设置${_brightness == Brightness.light ? '白天' : '夜间'}背景图片',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.image_outlined),
                  title: Text(_picking ? '正在处理图片…' : '选择图片'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _picking || _saving ? null : _pickBackground,
                ),
                if (_presentation.background(_brightness).path != null)
                  TextButton.icon(
                    onPressed: _picking
                        ? null
                        : () {
                            final old = _presentation.background(_brightness);
                            final next = ThemeBackgroundSpec(
                              blur: old.blur,
                              dim: old.dim,
                            );
                            _changePresentation(
                              _brightness == Brightness.light
                                  ? _presentation.copyWith(dayBackground: next)
                                  : _presentation.copyWith(
                                      nightBackground: next,
                                    ),
                            );
                          },
                    icon: const Icon(Icons.image_not_supported_outlined),
                    label: const Text('移除当前图片'),
                  ),
                Text(
                  '模糊 · ${_presentation.background(_brightness).blur.round()} dp',
                ),
                Slider(
                  value: _presentation.background(_brightness).blur,
                  max: 24,
                  divisions: 24,
                  label:
                      '${_presentation.background(_brightness).blur.round()} dp',
                  onChanged: (value) {
                    final old = _presentation.background(_brightness);
                    final next = ThemeBackgroundSpec(
                      path: old.path,
                      blur: value,
                      dim: old.dim,
                    );
                    _changePresentation(
                      _brightness == Brightness.light
                          ? _presentation.copyWith(dayBackground: next)
                          : _presentation.copyWith(nightBackground: next),
                    );
                  },
                ),
                Text(
                  '压暗 · ${(_presentation.background(_brightness).dim * 100).round()}%',
                ),
                Slider(
                  value: _presentation.background(_brightness).dim,
                  max: .85,
                  divisions: 17,
                  label:
                      '${(_presentation.background(_brightness).dim * 100).round()}%',
                  onChanged: (value) {
                    final old = _presentation.background(_brightness);
                    final next = ThemeBackgroundSpec(
                      path: old.path,
                      blur: old.blur,
                      dim: value,
                    );
                    _changePresentation(
                      _brightness == Brightness.light
                          ? _presentation.copyWith(dayBackground: next)
                          : _presentation.copyWith(nightBackground: next),
                    );
                  },
                ),
                const SizedBox(height: 8),
                Text('底边栏', style: Theme.of(context).textTheme.titleSmall),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('悬浮底边栏'),
                  value: _presentation.dock.floating,
                  onChanged: (value) => _changePresentation(
                    _presentation.copyWith(
                      dock: ThemeDockSpec(
                        floating: value,
                        opacity: _presentation.dock.opacity,
                        position: _presentation.dock.position,
                        bottomInset: _presentation.dock.bottomInset,
                      ),
                    ),
                  ),
                ),
                Text('透明度 · ${(_presentation.dock.opacity * 100).round()}%'),
                Slider(
                  value: _presentation.dock.opacity,
                  min: .25,
                  max: 1,
                  divisions: 15,
                  onChanged: (value) => _changePresentation(
                    _presentation.copyWith(
                      dock: ThemeDockSpec(
                        floating: _presentation.dock.floating,
                        opacity: value,
                        position: _presentation.dock.position,
                        bottomInset: _presentation.dock.bottomInset,
                      ),
                    ),
                  ),
                ),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'left', label: Text('左')),
                    ButtonSegment(value: 'center', label: Text('中')),
                    ButtonSegment(value: 'right', label: Text('右')),
                  ],
                  selected: {_presentation.dock.position},
                  onSelectionChanged: (values) => _changePresentation(
                    _presentation.copyWith(
                      dock: ThemeDockSpec(
                        floating: _presentation.dock.floating,
                        opacity: _presentation.dock.opacity,
                        position: values.first,
                        bottomInset: _presentation.dock.bottomInset,
                      ),
                    ),
                  ),
                ),
                Text('底部间距 · ${_presentation.dock.bottomInset.round()} dp'),
                Slider(
                  value: _presentation.dock.bottomInset,
                  max: 40,
                  divisions: 8,
                  onChanged: (value) => _changePresentation(
                    _presentation.copyWith(
                      dock: ThemeDockSpec(
                        floating: _presentation.dock.floating,
                        opacity: _presentation.dock.opacity,
                        position: _presentation.dock.position,
                        bottomInset: value,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text('导航图标', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  key: const ValueKey('theme-navigation-icons'),
                  segments: const [
                    ButtonSegment(value: 'outline', label: Text('线框')),
                    ButtonSegment(value: 'filled', label: Text('实心')),
                    ButtonSegment(value: 'rounded', label: Text('圆润')),
                  ],
                  selected: {_presentation.navigation.iconSet},
                  onSelectionChanged: (values) => _changePresentation(
                    _presentation.copyWith(
                      navigation: ThemeNavigationSpec(iconSet: values.first),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  key: const ValueKey('theme-interface-font'),
                  initialValue: _presentation.typography.fontFamily,
                  decoration: const InputDecoration(labelText: '界面字体'),
                  items: const [
                    DropdownMenuItem(value: 'system', child: Text('系统默认')),
                    DropdownMenuItem(value: 'serif', child: Text('系统衬线')),
                    DropdownMenuItem(value: 'Home Serif', child: Text('内置宋体')),
                    DropdownMenuItem(value: 'monospace', child: Text('等宽字体')),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    _changePresentation(
                      _presentation.copyWith(
                        typography: ThemeTypographySpec(fontFamily: value),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 8),
                Text('封面样式', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  key: const ValueKey('theme-cover-shape'),
                  segments: const [
                    ButtonSegment(value: 'rounded', label: Text('圆角')),
                    ButtonSegment(value: 'square', label: Text('方形')),
                    ButtonSegment(value: 'oval', label: Text('椭圆')),
                  ],
                  selected: {_presentation.covers.shape},
                  onSelectionChanged: (values) => _changePresentation(
                    _presentation.copyWith(
                      covers: ThemeCoverSpec(
                        shape: values.first,
                        overlay: _presentation.covers.overlay,
                      ),
                    ),
                  ),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('封面标题渐变遮罩'),
                  value: _presentation.covers.overlay,
                  onChanged: (value) => _changePresentation(
                    _presentation.copyWith(
                      covers: ThemeCoverSpec(
                        shape: _presentation.covers.shape,
                        overlay: value,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text('背景效果', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  key: const ValueKey('theme-background-effect'),
                  segments: const [
                    ButtonSegment(value: 'none', label: Text('无')),
                    ButtonSegment(value: 'gradient', label: Text('渐变')),
                    ButtonSegment(value: 'aurora', label: Text('动态光景')),
                  ],
                  selected: {_presentation.effects.resolvedMode},
                  onSelectionChanged: (values) => _changePresentation(
                    _presentation.copyWith(
                      effects: ThemeEffectsSpec(
                        mode: values.first,
                        gradient: values.first != 'none',
                      ),
                    ),
                  ),
                ),
                Text(
                  '修改会实时显示在预览中；保存并使用后应用到全局。墨水屏模式始终使用黑白配色。',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _hex(Color color) =>
    '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';

class _ThemePreview extends StatelessWidget {
  const _ThemePreview({
    required this.colors,
    required this.radius,
    required this.presentation,
    this.hasImage = false,
  });
  final ThemeColors colors;
  final double radius;
  final ThemePresentation presentation;
  final bool hasImage;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('theme-live-preview'),
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: hasImage || presentation.effects.resolvedMode != 'none'
          ? Colors.transparent
          : colors.background,
      border: Border.all(color: colors.line),
      borderRadius: BorderRadius.circular(radius),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              '实时预览',
              style: TextStyle(color: colors.text, fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            Icon(Icons.book_outlined, color: colors.accent),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.card,
            borderRadius: BorderRadius.circular(radius),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '山间来信',
                style: TextStyle(
                  color: colors.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '风穿过树林，书页在晨光中轻轻翻动。',
                style: TextStyle(color: colors.text, height: 1.6),
              ),
              const SizedBox(height: 8),
              Text(
                '已读 32% · 第十二章',
                style: TextStyle(color: colors.muted, fontSize: 12),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            applyThemeCoverStyle(
              context,
              Container(
                width: 42,
                height: 58,
                decoration: BoxDecoration(
                  color: colors.accent.withValues(alpha: .2),
                ),
                child: Icon(Icons.menu_book_outlined, color: colors.accent),
              ),
              radius: 8,
            ),
            const SizedBox(width: 10),
            Text(
              '封面预览 · ${presentation.covers.shape}',
              style: TextStyle(color: colors.muted),
            ),
          ],
        ),
        const SizedBox(height: 14),
        ThemePackageDock(
          spec: presentation.dock,
          navigation: presentation.navigation,
          selectedIndex: 2,
          onSelected: (_) {},
          showDrama: false,
          overVideo: false,
        ),
      ],
    ),
  );
}

class _ColorPicker extends StatefulWidget {
  const _ColorPicker({
    required this.label,
    required this.color,
    required this.onChanged,
  });
  final String label;
  final Color color;
  final ValueChanged<Color> onChanged;
  @override
  State<_ColorPicker> createState() => _ColorPickerState();
}

class _ColorPickerState extends State<_ColorPicker> {
  late Color _color = widget.color;
  late final TextEditingController _controller = TextEditingController(
    text: _hex(_color),
  );
  String? _error;
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _setColor(Color color) {
    setState(() {
      _color = color;
      _error = null;
      _controller.text = _hex(color);
    });
    widget.onChanged(color);
  }

  @override
  Widget build(BuildContext context) {
    final channels = [
      (_color.toARGB32() >> 16) & 255,
      (_color.toARGB32() >> 8) & 255,
      _color.toARGB32() & 255,
    ];
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            24,
            20,
            24,
            MediaQuery.viewInsetsOf(context).bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '编辑${widget.label}',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('完成'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                height: 44,
                decoration: BoxDecoration(
                  color: _color,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('theme-color-hex'),
                controller: _controller,
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  labelText: '#RRGGBB',
                  errorText: _error,
                ),
                onChanged: (value) {
                  final hex = value.trim().replaceFirst('#', '');
                  final parsed = RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(hex)
                      ? int.tryParse(hex, radix: 16)
                      : null;
                  if (parsed == null) {
                    setState(() => _error = '请输入六位十六进制颜色');
                    return;
                  }
                  setState(() {
                    _color = Color(0xff000000 | parsed);
                    _error = null;
                  });
                  widget.onChanged(_color);
                },
              ),
              const SizedBox(height: 8),
              for (var i = 0; i < 3; i++)
                Row(
                  children: [
                    SizedBox(width: 18, child: Text(['R', 'G', 'B'][i])),
                    Expanded(
                      child: Slider(
                        value: channels[i].toDouble(),
                        max: 255,
                        divisions: 255,
                        label: '${channels[i]}',
                        onChanged: (value) {
                          final next = [...channels];
                          next[i] = value.round();
                          _setColor(
                            Color.fromARGB(255, next[0], next[1], next[2]),
                          );
                        },
                      ),
                    ),
                    SizedBox(width: 28, child: Text('${channels[i]}')),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

const _presets = <(String, ThemeColors, ThemeColors)>[
  (
    '松间',
    ThemeColors(
      accent: Color(0xff356952),
      background: Color(0xffeef3ed),
      card: Color(0xfffafcf8),
      text: Color(0xff20372b),
      muted: Color(0xff526a5b),
    ),
    ThemeColors(
      accent: Color(0xff93c9aa),
      background: Color(0xff14231b),
      card: Color(0xff213329),
      text: Color(0xffe6f0e8),
      muted: Color(0xffa2bbaa),
    ),
  ),
  (
    '雾蓝',
    ThemeColors(
      accent: Color(0xff365f99),
      background: Color(0xffedf2f8),
      card: Color(0xfffafdff),
      text: Color(0xff20324b),
      muted: Color(0xff526782),
    ),
    ThemeColors(
      accent: Color(0xff9ebfee),
      background: Color(0xff142032),
      card: Color(0xff213049),
      text: Color(0xffe4ecf8),
      muted: Color(0xffa5b8d0),
    ),
  ),
  (
    '杏纸',
    ThemeColors(
      accent: Color(0xff9a4d30),
      background: Color(0xfff7efdf),
      card: Color(0xfffffaf0),
      text: Color(0xff493728),
      muted: Color(0xff79614b),
    ),
    ThemeColors(
      accent: Color(0xffe8b08b),
      background: Color(0xff282019),
      card: Color(0xff382c22),
      text: Color(0xfff4e9d8),
      muted: Color(0xffc4ae94),
    ),
  ),
];
