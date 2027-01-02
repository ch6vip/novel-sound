import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_color_utilities/hct/hct.dart';

import '../services/read_aloud_background.dart';
import '../services/read_aloud_scene_assets.dart';
import '../services/read_aloud_soft_light.dart';
import '../services/system_tts.dart';
import '../services/theme_package.dart' show ThemeColors;
import '../widgets/app_motion.dart';
import 'audio_read_aloud_art.dart';
import 'read_aloud_color_picker.dart';
import 'read_aloud_effect_options.dart';
import 'read_aloud_scene_asset_controls.dart';
import 'read_aloud_surface.dart';

/// Captured by modal routes so the player's latest cover color also reaches
/// drawers that live above its Navigator. The notifier remains the same for
/// the whole player lifetime, including edits to the current book's cover.
class ReadAloudCoverTheme extends InheritedTheme {
  const ReadAloudCoverTheme({
    super.key,
    required this.color,
    this.drawerColor,
    required super.child,
  });

  static const fallback = Color(0xffb6671a);
  final ValueNotifier<Color> color;

  /// NG drawers follow the soft-light primary even when an imported player
  /// background supplies a separate theme seed. Single-channel hosts can omit it.
  final ValueNotifier<Color>? drawerColor;

  static ReadAloudCoverTheme? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReadAloudCoverTheme>();

  @override
  bool updateShouldNotify(ReadAloudCoverTheme oldWidget) =>
      color != oldWidget.color || drawerColor != oldWidget.drawerColor;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      ReadAloudCoverTheme(color: color, drawerColor: drawerColor, child: child);
}

class ReadAloudCoverScope extends StatefulWidget {
  const ReadAloudCoverScope({super.key, required this.child});
  final Widget child;

  @override
  State<ReadAloudCoverScope> createState() => _ReadAloudCoverScopeState();
}

class _ReadAloudCoverScopeState extends State<ReadAloudCoverScope> {
  final _color = ValueNotifier(ReadAloudCoverTheme.fallback);
  final _drawerColor = ValueNotifier(ReadAloudSoftLightPalette.neutral.primary);

  @override
  void dispose() {
    _color.dispose();
    _drawerColor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ReadAloudCoverTheme(
    color: _color,
    drawerColor: _drawerColor,
    child: widget.child,
  );
}

/// NG's liquid drawer follows the application brightness and cover hue.
/// Regular drawers retain the player's dark palette and the app's fonts.
ThemeData readAloudDrawerTheme(
  BuildContext context, {
  required bool eink,
  bool liquid = false,
}) {
  final base = Theme.of(context);
  final dark = !liquid || base.brightness == Brightness.dark;
  final brightness = eink || !dark ? Brightness.light : Brightness.dark;
  final cover = ReadAloudCoverTheme.maybeOf(context);
  final source = Hct.fromInt(
    ((cover?.drawerColor ?? cover?.color)?.value ??
            ReadAloudSoftLightPalette.neutral.primary)
        .toARGB32(),
  );
  Color tone(double chroma, double lightness) =>
      Color(Hct.from(source.hue, chroma, lightness).toInt());
  final chroma = math.min(source.chroma * .26, 15.0);
  final ink = eink
      ? Colors.black
      : liquid
      ? tone(12, dark ? 98 : 13)
      : tone(4, 96);
  final muted = eink
      ? Colors.black
      : liquid
      ? tone(17, dark ? 94 : 23)
      : tone(8, 78);
  final surface = eink
      ? Colors.white
      : liquid
      ? tone(dark ? 26 : 18, dark ? 25 : 94)
      : tone(chroma, 9);
  final card = eink
      ? Colors.white
      : liquid
      ? tone(dark ? 23 : 4, dark ? 16 : 99)
      : tone(chroma, 17);
  final outline = eink
      ? Colors.black
      : liquid
      ? tone(17, dark ? 65 : 46)
      : tone(chroma, 47);
  final separator = eink ? Colors.black : ink.withValues(alpha: .13);
  final accent = eink
      ? Colors.black
      : liquid
      ? tone(36, dark ? 94 : 24)
      : tone(math.max(source.chroma, 36.0), 76);
  final onAccent = eink ? Colors.white : tone(16, liquid && !dark ? 98 : 14);
  final selected = eink
      ? Colors.black
      : liquid
      ? tone(28, dark ? 32 : 83)
      : tone((source.chroma * .56).clamp(20.0, 38.0), 30);
  final field = OutlineInputBorder(
    borderRadius: BorderRadius.circular(15),
    borderSide: BorderSide(color: eink ? ink : Colors.transparent),
  );
  final fieldFocus = field.copyWith(
    borderSide: BorderSide(color: accent, width: 1.5),
  );
  final buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(15),
  );
  final error = eink
      ? Colors.black
      : liquid
      ? base.colorScheme.error
      : const Color(0xffffb4ab);
  return base.copyWith(
    brightness: brightness,
    colorScheme: base.colorScheme.copyWith(
      brightness: brightness,
      surface: surface,
      onSurface: ink,
      onSurfaceVariant: muted,
      primary: accent,
      onPrimary: onAccent,
      primaryContainer: selected,
      onPrimaryContainer: eink ? Colors.white : ink,
      secondary: accent,
      onSecondary: onAccent,
      secondaryContainer: selected,
      onSecondaryContainer: eink ? Colors.white : ink,
      outline: outline,
      outlineVariant: separator,
      surfaceTint: liquid && !eink
          ? tone(42, dark ? 84 : 50)
          : Colors.transparent,
      error: error,
      onError: eink
          ? Colors.white
          : liquid
          ? base.colorScheme.onError
          : const Color(0xff690005),
      surfaceContainerLowest: surface,
      surfaceContainerLow: card,
      surfaceContainer: card,
      surfaceContainerHigh: eink
          ? Colors.white
          : liquid
          ? tone(26, dark ? 28 : 90)
          : tone(chroma, 23),
      surfaceContainerHighest: eink
          ? Colors.white
          : liquid
          ? tone(26, dark ? 32 : 87)
          : tone(chroma, 28),
    ),
    scaffoldBackgroundColor: surface,
    canvasColor: surface,
    cardColor: card,
    disabledColor: muted.withValues(alpha: eink ? 1 : .70),
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: surface,
      foregroundColor: ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: base.textTheme.titleLarge?.copyWith(
        color: ink,
        fontSize: 19,
        fontWeight: FontWeight.w600,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        foregroundColor: onAccent,
        backgroundColor: accent,
        disabledForegroundColor: muted,
        disabledBackgroundColor: eink ? card : ink.withValues(alpha: .1),
        shape: buttonShape,
        minimumSize: const Size(48, 44),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: buttonShape,
        foregroundColor: accent,
        disabledForegroundColor: muted,
        side: BorderSide(color: outline),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: accent,
        disabledForegroundColor: muted,
      ),
    ),
    dividerColor: separator,
    dividerTheme: base.dividerTheme.copyWith(color: separator, thickness: 1),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: accent,
      selectionHandleColor: accent,
      selectionColor: accent.withValues(alpha: .28),
    ),
    sliderTheme: base.sliderTheme.copyWith(
      trackHeight: 4,
      activeTrackColor: accent,
      inactiveTrackColor: eink ? Colors.black : ink.withValues(alpha: .15),
      thumbColor: accent,
      overlayColor: accent.withValues(alpha: eink ? 0 : .14),
    ),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: card,
      selectedColor: selected,
      secondarySelectedColor: selected,
      checkmarkColor: eink ? Colors.white : ink,
      side: BorderSide(color: eink ? ink : Colors.transparent),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
      labelStyle: base.textTheme.labelLarge?.copyWith(color: ink),
      secondaryLabelStyle: base.textTheme.labelLarge?.copyWith(
        color: eink ? Colors.white : ink,
      ),
    ),
    popupMenuTheme: base.popupMenuTheme.copyWith(
      color: card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: separator),
      ),
      textStyle: base.textTheme.bodyMedium?.copyWith(color: ink),
    ),
    textTheme: base.textTheme.apply(bodyColor: ink, displayColor: ink),
    iconTheme: base.iconTheme.copyWith(color: muted),
    listTileTheme: base.listTileTheme.copyWith(
      textColor: ink,
      iconColor: muted,
      titleTextStyle: base.textTheme.titleMedium?.copyWith(color: ink),
      subtitleTextStyle: base.textTheme.bodySmall?.copyWith(color: muted),
    ),
    inputDecorationTheme: base.inputDecorationTheme.copyWith(
      border: field,
      enabledBorder: field,
      focusedBorder: fieldFocus,
      disabledBorder: field,
      errorBorder: field.copyWith(borderSide: BorderSide(color: error)),
      focusedErrorBorder: fieldFocus.copyWith(
        borderSide: BorderSide(color: error),
      ),
      prefixIconColor: muted,
      suffixIconColor: accent,
      floatingLabelStyle: base.textTheme.bodyMedium?.copyWith(color: accent),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      labelStyle: base.textTheme.bodySmall?.copyWith(color: muted),
      hintStyle: base.textTheme.bodyMedium?.copyWith(color: muted),
      filled: true,
      fillColor: card,
    ),
    extensions: [
      for (final extension in base.extensions.values)
        if (extension is! ThemeColors) extension,
      ThemeColors(
        accent: accent,
        background: surface,
        card: card,
        text: ink,
        muted: muted,
      ),
    ],
  );
}

Widget readAloudDrawerScope(
  BuildContext context, {
  required bool eink,
  bool liquid = true,
  required WidgetBuilder builder,
}) {
  final cover = ReadAloudCoverTheme.maybeOf(context);
  Widget themed(BuildContext context) => Theme(
    data: readAloudDrawerTheme(context, eink: eink, liquid: liquid),
    child: ReadAloudSurfaceStyle(
      eink: eink,
      liquid: liquid,
      child: Builder(builder: builder),
    ),
  );
  return cover == null
      ? themed(context)
      : ValueListenableBuilder<Color>(
          valueListenable: cover.drawerColor ?? cover.color,
          builder: (context, _, _) => themed(context),
        );
}

/// Reuses the app's live refractive glass pipeline. The regular material path
/// remains available for e-ink, high contrast, reduced motion and user choice.
class ReadAloudGlassSurface extends StatelessWidget {
  const ReadAloudGlassSurface({
    super.key,
    required this.child,
    required this.eink,
    this.liquid = true,
    this.radius = 24,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final bool eink, liquid;
  final double radius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => readAloudDrawerScope(
    context,
    eink: eink,
    liquid: liquid,
    builder: (_) =>
        ReadAloudSurface(radius: radius, padding: padding, child: child),
  );
}

extension ReadAloudBackgroundLabel on ReadAloudBackgroundKind {
  String get label => switch (this) {
    ReadAloudBackgroundKind.softLight => '柔光',
    ReadAloudBackgroundKind.coverFill => '封面填充',
    ReadAloudBackgroundKind.motion => '动态背景',
  };
}

extension ReadAloudEffectLabel on ReadAloudMotionEffect {
  String get label => switch (this) {
    ReadAloudMotionEffect.flame => '火焰',
    ReadAloudMotionEffect.fluid => '流体',
    ReadAloudMotionEffect.cats => '好奇猫咪',
    ReadAloudMotionEffect.sakura => '湖畔樱花',
    ReadAloudMotionEffect.rainNight => '雨夜',
    ReadAloudMotionEffect.package => '特效包',
  };
}

extension ReadAloudFireLabel on ReadAloudFireStyle {
  String get label => switch (this) {
    ReadAloudFireStyle.godfire => '神火',
    ReadAloudFireStyle.inferno => '炼狱',
    ReadAloudFireStyle.rift => '裂隙',
  };
}

extension ReadAloudFluidLabel on ReadAloudFluidStyle {
  String get label => switch (this) {
    ReadAloudFluidStyle.smoke => '烟雾',
    ReadAloudFluidStyle.water => '水波',
    ReadAloudFluidStyle.edge => '边缘',
  };
}

/// Embeddable settings body. The caller owns its surrounding drawer and the
/// display visibility switches, while this panel owns only the background.
class ReadAloudBackgroundPanel extends StatefulWidget {
  const ReadAloudBackgroundPanel({
    super.key,
    required this.book,
    required this.eink,
    required this.oled,
    this.store,
    this.sceneAssets,
  });

  final SystemTtsBook book;
  final bool eink, oled;
  final ReadAloudBackgroundStore? store;
  final ReadAloudSceneAssets? sceneAssets;

  @override
  State<ReadAloudBackgroundPanel> createState() =>
      _ReadAloudBackgroundPanelState();
}

class _ReadAloudBackgroundPanelState extends State<ReadAloudBackgroundPanel> {
  ReadAloudBackgroundStore get store =>
      widget.store ?? ReadAloudBackgroundStore.instance;
  final _previewKey = GlobalKey();
  bool _editingColor = false;
  double? _colorReturnOffset;

  void _editColor(bool editing) {
    if (editing) {
      _colorReturnOffset = Scrollable.maybeOf(context)?.position.pixels;
    }
    setState(() => _editingColor = editing);
    // This panel replaces its contents in the middle of a settings sheet.
    // Reveal the picker toolbar, then return to the triggering row on exit.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _editingColor != editing) return;
      if (editing) {
        unawaited(Scrollable.ensureVisible(context));
      } else {
        final position = Scrollable.maybeOf(context)?.position;
        final offset = _colorReturnOffset;
        if (position != null && offset != null) {
          position.jumpTo(
            offset.clamp(position.minScrollExtent, position.maxScrollExtent),
          );
        }
      }
    });
  }

  bool _packages = false;
  bool _busy = false;
  String? _message;

  Color get ink =>
      widget.eink ? Colors.black : Theme.of(context).colorScheme.onSurface;
  Color get muted => widget.eink
      ? Colors.black
      : Theme.of(context).colorScheme.onSurfaceVariant;
  Color get accent =>
      widget.eink ? Colors.black : Theme.of(context).colorScheme.primary;

  @override
  void initState() {
    super.initState();
    unawaited(store.load());
  }

  Future<void> _save(ReadAloudBackgroundSettings next) async {
    store.preview(next);
    try {
      await store.update(next);
      if (mounted) setState(() => _message = null);
    } catch (_) {
      if (identical(store.value, next)) store.discardPreview();
      if (mounted) setState(() => _message = '背景设置未能保存，请重试。');
    }
  }

  Future<void> _import() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final selected = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(label: '听书特效 ZIP', extensions: ['zip']),
        ],
      );
      if (selected == null || !mounted) return;
      if (await selected.length() > 64 * 1024 * 1024) {
        throw const FormatException('请选择不超过 64 MB 的听书特效 ZIP');
      }
      final result = await store.importPackage(await selected.readAsBytes());
      if (mounted) {
        setState(() {
          _packages = true;
          _message =
              '已导入 ${result.name}。${ReadAloudEffectPackage.runtimeStatus}。';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _message = error is FormatException
              ? error.message.toString()
              : '特效包导入失败，原有配置已保留。',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export(ReadAloudEffectPackage package) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final location = await getSaveLocation(
        suggestedName: '${package.id}.zip',
        acceptedTypeGroups: [
          const XTypeGroup(label: 'ZIP', extensions: ['zip']),
        ],
      );
      if (location == null) return;
      final file = XFile(package.archivePath);
      await file.saveTo(location.path);
      if (mounted) setState(() => _message = '已导出特效包。');
    } catch (_) {
      if (mounted) setState(() => _message = '特效包导出失败，请检查保存位置。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(ReadAloudEffectPackage package) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ReadAloudDialog(
        scrollable: true,
        title: const Text('删除特效包'),
        content: Text('删除「${package.name}」及本机包文件？当前使用此包时将恢复柔光背景。'),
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
    try {
      await store.removePackage(package.id);
    } catch (_) {
      if (mounted) setState(() => _message = '特效包未能完全删除，请重试。');
    }
  }

  Future<void> _savePickedColor(int color) async {
    final next = store.value.copyWith(customColor: color);
    store.preview(next);
    try {
      await store.update(next);
    } catch (_) {
      if (identical(store.value, next)) store.discardPreview();
      rethrow;
    }
  }

  Future<ReadAloudColorSnapshot> _captureBackground() async {
    final player = ReadAloudBackgroundCapture.captureFor(widget.book.bookId);
    if (player != null) return player;
    return ReadAloudColorSnapshot.capture(
      _previewKey,
      pixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
  }

  Widget _preview() => ClipRRect(
    borderRadius: BorderRadius.circular(16),
    child: SizedBox(
      height: 155,
      child: RepaintBoundary(
        key: _previewKey,
        child: ReadAloudBackdrop(
          publishCoverColor: false,
          book: widget.book,
          eink: widget.eink,
          oled: widget.oled,
          store: store,
        ),
      ),
    ),
  );

  Widget _heading(String label) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 8),
    child: Text(
      label,
      style: TextStyle(
        color: accent,
        fontSize: 14,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _choice(
    String label,
    bool selected,
    VoidCallback action,
    String key,
  ) => ChoiceChip(
    key: ValueKey(key),
    label: Text(label),
    selected: selected,
    onSelected: _busy ? null : (_) => action(),
    labelStyle: TextStyle(
      color: selected ? Theme.of(context).colorScheme.onPrimary : ink,
    ),
    selectedColor: accent,
    backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
    checkmarkColor: Theme.of(context).colorScheme.onPrimary,
    side: BorderSide(color: widget.eink ? Colors.black : Colors.transparent),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final settings = store.value;
      if (_editingColor) {
        return ReadAloudColorPicker(
          initialColor: settings.customColor,
          onColorChanged: _savePickedColor,
          onBack: () => _editColor(false),
          captureBackground: _captureBackground,
          preview: _preview(),
        );
      }
      final effect = _packages
          ? ReadAloudMotionEffect.package
          : settings.effect;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _heading('播放器背景'),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              for (final kind in ReadAloudBackgroundKind.values)
                _choice(
                  kind.label,
                  settings.kind == kind,
                  () => unawaited(_save(settings.copyWith(kind: kind))),
                  'read-aloud-background-${kind.name}',
                ),
            ],
          ),
          const SizedBox(height: 12),
          _preview(),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('实时预览', style: TextStyle(color: muted, fontSize: 11)),
          ),
          if (widget.eink || !AppMotion.enabled(context))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                widget.eink ? '墨水屏使用纯白静态背景，已保留你的动效偏好。' : '系统或应用已禁用动画，当前展示静态效果。',
                style: TextStyle(color: muted, fontSize: 12),
              ),
            ),
          if (settings.kind == ReadAloudBackgroundKind.motion || _packages) ...[
            _heading('动态效果'),
            Wrap(
              spacing: 7,
              runSpacing: 7,
              children: [
                for (final item in ReadAloudMotionEffect.values)
                  _choice(item.label, item == effect, () {
                    setState(
                      () => _packages = item == ReadAloudMotionEffect.package,
                    );
                    if (item != ReadAloudMotionEffect.package) {
                      unawaited(
                        _save(
                          settings.copyWith(
                            kind: ReadAloudBackgroundKind.motion,
                            effect: item,
                          ),
                        ),
                      );
                    }
                  }, 'read-aloud-effect-${item.name}'),
              ],
            ),
            if (effect == ReadAloudMotionEffect.flame) ...[
              _heading('火焰风格'),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final style in ReadAloudFireStyle.values)
                    _choice(
                      style.label,
                      style == settings.fireStyle,
                      () =>
                          unawaited(_save(settings.copyWith(fireStyle: style))),
                      'read-aloud-fire-${style.name}',
                    ),
                ],
              ),
            ],
            if (effect == ReadAloudMotionEffect.fluid) ...[
              _heading('流体类型'),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final style in ReadAloudFluidStyle.values)
                    _choice(
                      style.label,
                      style == settings.fluidStyle,
                      () => unawaited(
                        _save(settings.copyWith(fluidStyle: style)),
                      ),
                      'read-aloud-fluid-${style.name}',
                    ),
                ],
              ),
            ],
            if (effect.isScene) ...[
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(switch (effect) {
                  ReadAloudMotionEffect.cats => '黑白双猫、摇尾与眨眼、飞鸟、飘叶和林间柔光。',
                  ReadAloudMotionEffect.sakura => '远山湖畔、樱花倒影、流动水纹与分层花瓣。',
                  _ => '四层雨丝、落地水花、水面涟漪、低雾与湿叶。',
                }, style: TextStyle(color: muted, height: 1.5)),
              ),
              ReadAloudSceneAssetControls(
                key: ValueKey('read-aloud-scene-assets-${effect.name}'),
                effect: effect,
                assets: widget.sceneAssets,
              ),
            ],
            if (effect != ReadAloudMotionEffect.package) ...[
              _heading('强度 ${settings.intensity}%'),
              Slider(
                key: const ValueKey('read-aloud-background-intensity'),
                value: settings.intensity.toDouble(),
                min: 0,
                max: 100,
                divisions: 100,
                activeColor: accent,
                label: '${settings.intensity}%',
                onChanged: (value) => store.preview(
                  store.value.copyWith(intensity: value.round()),
                ),
                onChangeEnd: (_) => unawaited(_save(store.value)),
              ),
              _heading('效果颜色'),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final mode in ReadAloudColorMode.values)
                    _choice(
                      switch (mode) {
                        ReadAloudColorMode.original => '原色',
                        ReadAloudColorMode.cover => '跟随封面',
                        ReadAloudColorMode.custom => '自定义',
                      },
                      mode == settings.colorMode,
                      () =>
                          unawaited(_save(settings.copyWith(colorMode: mode))),
                      'read-aloud-color-${mode.name}',
                    ),
                ],
              ),
              if (settings.colorMode == ReadAloudColorMode.custom) ...[
                const SizedBox(height: 10),
                ListTile(
                  key: const ValueKey('read-aloud-background-color-picker'),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  leading: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: Color(settings.customColor),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: ink, width: .75),
                    ),
                  ),
                  title: const Text('自定义颜色'),
                  subtitle: Text(
                    '#${(settings.customColor & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}',
                  ),
                  trailing: Icon(LucideIcons.chevron_right, color: muted),
                  onTap: () => _editColor(true),
                ),
              ],
            ] else ...[
              const SizedBox(height: 12),
              Text(
                '导入后默认显示备用图。Android 11 及以上可单独授权可信特效包，在隔离进程中运行。',
                style: TextStyle(color: muted, fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey('read-aloud-background-import'),
                onPressed: _busy ? null : _import,
                icon: const Icon(LucideIcons.download, size: 17),
                label: Text(_busy ? '正在处理…' : '导入听书特效 ZIP'),
              ),
              for (final package in store.packages)
                Card(
                  color: Theme.of(context).colorScheme.surfaceContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: Image.file(
                                File(package.previewPath),
                                width: 48,
                                height: 58,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) =>
                                    Icon(LucideIcons.image, color: muted),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    package.name,
                                    style: TextStyle(
                                      color: ink,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    [
                                      package.author,
                                      package.versionName,
                                    ].where((v) => v.isNotEmpty).join(' · '),
                                    style: TextStyle(
                                      color: muted,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ReadAloudEffectOptions(
                          key: ValueKey(package.sha256),
                          store: store,
                          package: package,
                          eink: widget.eink,
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton(
                              onPressed: () => unawaited(
                                _save(
                                  settings.copyWith(
                                    kind: ReadAloudBackgroundKind.motion,
                                    effect: ReadAloudMotionEffect.package,
                                    packageId: package.id,
                                  ),
                                ),
                              ),
                              child: Text(
                                settings.kind ==
                                            ReadAloudBackgroundKind.motion &&
                                        settings.packageId == package.id &&
                                        settings.effect ==
                                            ReadAloudMotionEffect.package
                                    ? (package.runApproved ? '已使用特效' : '已使用备用图')
                                    : (package.runApproved ? '使用特效' : '使用备用图'),
                              ),
                            ),
                            TextButton(
                              onPressed: () => unawaited(_export(package)),
                              child: const Text('导出'),
                            ),
                            TextButton(
                              onPressed: () => unawaited(_delete(package)),
                              child: const Text('删除'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ],
          if (_message != null || store.loadWarning != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                _message ?? store.loadWarning!,
                style: TextStyle(color: accent, fontSize: 12),
              ),
            ),
        ],
      );
    },
  );
}
