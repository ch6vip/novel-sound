import 'dart:async';

import '../../../services/drama_feature_preferences.dart';
import '../../../services/eink_refresh.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../../services/linux_platform.dart';
import '../../../services/reader_content_config.dart';
import '../../../services/reader_preferences.dart';
import '../../app_ui/app_ui_scope.dart';
import '../../system_insets_scope.dart';
import '../reader_tap_zone_sheet.dart';
import '../reader_theme.dart';
import '../reader_value_slider.dart';

import 'reader_settings_categories.dart';
import 'reader_settings_state.dart';
import 'reader_typography_settings.dart';
import 'reader_settings_widgets.dart';

/// Actions that close both settings sheets before opening their destination.
enum ReaderMoreSettingsResult { textReplacement, listeningSource }

enum ReaderBehaviorCategory { all, page, theme, turn, operations, listening }

/// 打开「更多设置」。
///
/// 单独一层约 75% 高的面板，而不是首屏内翻页：改动行距 / 字距时页面还露在
/// 上方，能直接看到实时预览；高度低于首屏，正文不会被完全盖住。
Future<ReaderMoreSettingsResult?> showReaderMoreSettings({
  required BuildContext context,
  required ReaderPreferences initialValue,
  required ValueChanged<ReaderPreferences> onChanged,
  required bool einkOverride,
  required bool oledOverride,
  required bool backgroundLocked,
  bool nativeEpub = false,
  bool showListeningSource = false,
  VoidCallback? onContentChanged,
  ValueChanged<bool>? onPreviewChanged,
}) {
  return showModalBottomSheet<ReaderMoreSettingsResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.transparent,
    enableDrag: false,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (context) => RawSystemInsets(
      child: ReaderMoreSettingsSheet(
        initialValue: initialValue,
        onChanged: onChanged,
        einkOverride: einkOverride,
        oledOverride: oledOverride,
        backgroundLocked: backgroundLocked,
        nativeEpub: nativeEpub,
        showListeningSource: showListeningSource,
        onContentChanged: onContentChanged,
        onPreviewChanged: onPreviewChanged,
      ),
    ),
  );
}

class ReaderMoreSettingsSheet extends StatefulWidget {
  const ReaderMoreSettingsSheet({
    super.key,
    required this.initialValue,
    required this.onChanged,
    this.einkOverride = false,
    this.oledOverride = false,
    this.backgroundLocked = false,
    this.nativeEpub = false,
    this.showListeningSource = false,
    this.onContentChanged,
    this.category = ReaderBehaviorCategory.all,
    this.embedded = false,
    this.onAction,
    this.onPreviewChanged,
    this.onEmbeddedAdjust,
  });

  final ReaderPreferences initialValue;
  final ValueChanged<ReaderPreferences> onChanged;

  /// 全局墨水屏 / OLED 接管背景时，恢复默认不能悄悄改掉保存的预设。
  final bool einkOverride;
  final bool oledOverride;
  final bool backgroundLocked;
  final bool nativeEpub;
  final bool showListeningSource;
  final VoidCallback? onContentChanged;
  final ReaderBehaviorCategory category;
  final bool embedded;
  final ValueChanged<ReaderMoreSettingsResult>? onAction;

  /// 调整数值期间的预览态变化（阅读页用来冻结进度锚点）。
  final ValueChanged<bool>? onPreviewChanged;

  /// 嵌入式（挂在上级设置面板里）时把当前正在调的行 key 上报给宿主，
  /// 让宿主隐藏其余内容；独立弹层时用回调 通知一级面板。
  final ValueChanged<Key?>? onEmbeddedAdjust;

  @override
  State<ReaderMoreSettingsSheet> createState() =>
      _ReaderMoreSettingsSheetState();
}

class _ReaderMoreSettingsSheetState
    extends ReaderSettingsState<ReaderMoreSettingsSheet> {
  @override
  ReaderPreferences get initialPreferences => widget.initialValue;

  @override
  ValueChanged<ReaderPreferences> get onPreferencesChanged => widget.onChanged;

  ReaderThemePreset get _displayPreset {
    if (widget.einkOverride) return ReaderThemePreset.eink;
    if (widget.oledOverride) return ReaderThemePreset.dark;
    return value.themePreset;
  }

  void _apply(ReaderPreferences Function(ReaderPreferences) change) =>
      commitPreferences(change(value));

  @override
  void commitPreferences(ReaderPreferences next) {
    if (!mounted) return;
    if (!widget.embedded) {
      super.commitPreferences(next);
      return;
    }
    // The category host owns the debounce and final flush. Do not leave a
    // second timer in a child that can disappear during navigation.
    adoptPreferences(next);
    widget.onChanged(next.normalized());
  }

  // ── 调整透视：拖滑块时只留当前那一行，其余隐藏，底板透明露出正文 ──

  Key? _activeAdjustment;
  Key? _adjustPulseKey;
  Timer? _adjustPulseTimer;
  Key? get _adjustKey => _activeAdjustment ?? _adjustPulseKey;

  void _syncAdjust() {
    final active = _adjustKey != null;
    if (widget.embedded) {
      widget.onEmbeddedAdjust?.call(_adjustKey);
    }
    widget.onPreviewChanged?.call(active);
  }

  void _preview(Key key, bool active) {
    if (!mounted || (!active && _activeAdjustment != key)) return;
    if (active) {
      _adjustPulseTimer?.cancel();
      _adjustPulseTimer = null;
      _adjustPulseKey = null;
    }
    setState(() => _activeAdjustment = active ? key : null);
    _syncAdjust();
  }

  void _pulseAdjust(Key key) {
    if (!mounted || _activeAdjustment != null) return;
    _adjustPulseTimer?.cancel();
    setState(() => _adjustPulseKey = key);
    _syncAdjust();
    _adjustPulseTimer = Timer(const Duration(milliseconds: 900), () {
      if (!mounted) return;
      _endAdjustPulse();
    });
  }

  void _endAdjustPulse() {
    _adjustPulseTimer?.cancel();
    _adjustPulseTimer = null;
    if (_adjustPulseKey == null) return;
    setState(() => _adjustPulseKey = null);
    if (_activeAdjustment == null) _syncAdjust();
  }

  @override
  void dispose() {
    _adjustPulseTimer?.cancel();
    _adjustPulseTimer = null;
    if (_adjustKey != null) {
      if (widget.embedded) {
        final report = widget.onEmbeddedAdjust;
        scheduleMicrotask(() => report?.call(null));
      } else {
        final preview = widget.onPreviewChanged;
        scheduleMicrotask(() => preview?.call(false));
      }
    }
    super.dispose();
  }

  bool get _noAnimation =>
      value.pageTurnStyle == ReaderPageTurnStyle.none || value.instantSwipeTurn;

  void _setNoAnimation(bool enabled) {
    commitPreferences(
      value.copyWith(
        pageTurnStyle: enabled
            ? ReaderPageTurnStyle.none
            : ReaderPageTurnStyle.slide,
        instantSwipeTurn: enabled,
      ),
    );
  }

  /// 恢复默认排版：保留亮度与跟随系统；背景被全局模式接管时，也保留用户
  /// 已保存的预设，关闭全局模式后仍回到原来那套背景。
  Future<void> _editTapZones() async {
    flushPreferences();
    final zones = await showReaderTapZoneEditor(
      context: context,
      initialZones: value.tapZones,
      preset: _displayPreset,
    );
    if (zones != null && mounted) {
      _apply((current) => current.copyWith(tapZones: zones));
    }
  }

  late final _einkCapabilities = EinkRefreshService.instance.capabilities;

  @override
  void didUpdateWidget(ReaderMoreSettingsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialValue != widget.initialValue) {
      adoptPreferences(widget.initialValue);
    }
  }

  void _action(ReaderMoreSettingsResult action) {
    flushPreferences();
    if (widget.onAction case final callback?) {
      callback(action);
    } else {
      Navigator.pop(context, action);
    }
  }

  bool _shows(ReaderBehaviorCategory category) =>
      widget.category == ReaderBehaviorCategory.all ||
      widget.category == category;

  bool get _compactForm =>
      AppUiScope.isClassic(context) &&
      widget.category == ReaderBehaviorCategory.all &&
      !widget.embedded;

  Widget _adjustSlot(Key key, Widget child) =>
      ReaderAdjustSlot(adjustKey: key, activeKey: _adjustKey, child: child);

  /// 其余行统一隐藏（保留占位）：调整时只留正在调的那一行。
  Widget _wrapChild(Widget child) {
    if (child is ReaderTypographySettings) return child; // 内部自己用槽
    if (child is ReaderAdjustSlot) return child;
    // 独立弹层里分隔线 / 分组标题是 ReaderPanelSections 分组结构的依据，不能包进槽里
    // （分组标题在透明态由 ReaderPanelSections 自己隐去）；嵌入模式只是一列 Column，
    // 连它们一起隐藏。
    if (!widget.embedded &&
        (child is ReaderSettingsDivider ||
            child is ReaderSettingsSectionHeader)) {
      return child;
    }
    return ReaderAdjustSlot(
      adjustKey: const ValueKey('more-passive'),
      activeKey: _adjustKey,
      child: child,
    );
  }

  Widget _typographySlider({
    required String id,
    required String label,
    required double current,
    required double min,
    required double max,
    required int divisions,
    required String Function(double) format,
    required ReaderPreferences Function(ReaderPreferences, double) apply,
  }) {
    void update(double next, {bool finish = false}) {
      if (!mounted) return;
      _apply((prefs) => apply(prefs, next));
      if (finish) flushPreferences();
    }

    // Read the inherited form layout below this sheet, where its compact
    // breakpoint, gutters and the reader theme are available.
    return Builder(
      builder: (context) {
        final compact = ReaderSettingsFormLayout.isCompact(context);
        return _adjustSlot(
          ValueKey(id),
          Padding(
            padding: compact
                ? EdgeInsets.symmetric(
                    horizontal: ReaderSettingsFormLayout.gutterOf(context),
                    vertical: 2,
                  )
                : const EdgeInsets.symmetric(horizontal: 12),
            child: ReaderValueSlider(
              sliderKey: ValueKey(id),
              label: label,
              value: current,
              min: min,
              max: max,
              divisions: divisions,
              format: format,
              inline: compact,
              leading: compact
                  ? Text(
                      label,
                      style: TextStyle(
                        fontSize: 14,
                        color: ReaderSettingsTheme.of(context).textColor,
                      ),
                    )
                  : null,
              preset: compact ? ReaderSettingsTheme.of(context) : null,
              onPreview: update,
              onCommitted: (next) => update(next, finish: true),
              onInteractionChanged: (active) => _preview(ValueKey(id), active),
            ),
          ),
        );
      },
    );
  }

  Widget _typographyDecorate(Widget child, [Key? key]) => ReaderAdjustSlot(
    adjustKey: key ?? const ValueKey('more-typography-other'),
    activeKey: _adjustKey,
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[
      if (widget.category == ReaderBehaviorCategory.all) ...[
        if (!_compactForm) const ReaderSettingsSectionHeader(title: '排版'),
        ReaderTypographySettings(
          nativeEpub: widget.nativeEpub,
          value: value,
          onChanged: commitPreferences,
          backgroundLocked: widget.backgroundLocked,
          sliderBuilder: _typographySlider,
          decorate: _typographyDecorate,
          onNumericAdjust: (id) => _pulseAdjust(ValueKey('$id-numeric')),
        ),
        const ReaderSettingsDivider(),
      ],
      if (_shows(ReaderBehaviorCategory.operations)) ...[
        const ReaderSettingsSectionHeader(title: '操作'),
        ReaderSettingsNavRow(label: '点击区域', onTap: _editTapZones),
        if (!isLinuxDesktop)
          ReaderSettingsSwitchRow(
            label: '音量键翻页',
            value: value.volumeKeyTurn,
            onChanged: (on) => _apply((p) => p.copyWith(volumeKeyTurn: on)),
          ),
      ],
      if (_shows(ReaderBehaviorCategory.turn) ||
          widget.category == ReaderBehaviorCategory.operations) ...[
        ReaderSettingsSwitchRow(
          label: '连续阅读',
          value: value.continuousReading,
          onChanged: (on) => _apply((p) => p.copyWith(continuousReading: on)),
        ),
        ReaderSettingsSwitchRow(
          label: '无动画翻页',
          value: _noAnimation,
          onChanged: _setNoAnimation,
        ),
      ],
      if (_shows(ReaderBehaviorCategory.page)) ...[
        if (_compactForm) const ReaderSettingsDivider(),
        const ReaderSettingsSectionHeader(title: '显示'),
        _columnModeRow(),
        _infoModeRow(),
        ReaderSettingsSwitchRow(
          label: '系统状态栏',
          value: value.showSystemStatusBar,
          onChanged: (on) => _apply((p) => p.copyWith(showSystemStatusBar: on)),
        ),
        ReaderSettingsSwitchRow(
          label: '底部导航栏',
          value: value.showSystemNavigationBar,
          onChanged: (on) =>
              _apply((p) => p.copyWith(showSystemNavigationBar: on)),
        ),
        ReaderSettingsSwitchRow(
          label: '段评气泡',
          value: value.showParagraphBubbles,
          onChanged: (on) =>
              _apply((p) => p.copyWith(showParagraphBubbles: on)),
        ),
        if (value.showParagraphBubbles) _paragraphBubbleSizeRow(),
        _paragraphCommentImageModeRow(),
        ReaderSettingsSwitchRow(
          key: const ValueKey('reader-dialogue-highlight'),
          label: '正文对话高亮',
          value: value.dialogueHighlight,
          onChanged: (on) => _apply((p) => p.copyWith(dialogueHighlight: on)),
        ),
        if (value.dialogueHighlight) _dialogueStyleRow(),
        ReaderSettingsSwitchRow(
          label: '屏幕常亮',
          value: value.keepScreenOn,
          onChanged: (on) => _apply((p) => p.copyWith(keepScreenOn: on)),
        ),
      ],
      if (_shows(ReaderBehaviorCategory.theme) &&
          (widget.einkOverride ||
              value.themePreset == ReaderThemePreset.eink)) ...[
        FutureBuilder<EinkCapabilities>(
          future: _einkCapabilities,
          initialData: EinkRefreshService.instance.cachedCapabilities,
          builder: (context, snapshot) {
            final caps = snapshot.data ?? EinkCapabilities.unsupported;
            return caps.hasAnyCapability
                ? _einkRefreshModeRow(caps)
                : const SizedBox.shrink();
          },
        ),
        _einkRefreshRow(),
      ],
      if (_shows(ReaderBehaviorCategory.listening)) ...[
        if (_compactForm) const ReaderSettingsDivider(),
        _listeningSection(),
      ],
      if (_shows(ReaderBehaviorCategory.operations)) ...[
        if (!isLinuxDesktop && DramaFeaturePreferences.visible) ...[
          const ReaderSettingsDivider(),
          ..._videoSettings(),
        ],
        const ReaderSettingsDivider(),
        ReaderSettingsNavRow(
          label: '正文替换',
          icon: LucideIcons.replace,
          onTap: () => _action(ReaderMoreSettingsResult.textReplacement),
        ),
      ],
    ];
    final rows = [for (final child in children) _wrapChild(child)];
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      );
    }
    return ReaderSettingsFormLayout(
      compact: _compactForm,
      child: ReaderSettingsSheetFrame(
        preset: _displayPreset,
        einkScroll: widget.category == ReaderBehaviorCategory.all,
        title: '更多设置',
        closeTooltip: '关闭更多设置',
        transparent: _adjustKey != null,
        scrollKey: const ValueKey('reader-more-settings-scroll'),
        maxHeightFactor: 0.75,
        onClose: flushPreferences,
        children: rows,
      ),
    );
  }

  int _paragraphBubbleSize = ReaderContentConfig.global
      .number('paragraphCommentIcon.size', 16)
      .clamp(8, 48)
      .round();

  Future<void> _setParagraphBubbleSize(int size) async {
    final next = size.clamp(8, 48);
    if (next == _paragraphBubbleSize) return;
    setState(() => _paragraphBubbleSize = next);
    try {
      await ReaderContentConfig.saveGlobal({'paragraphCommentIcon.size': next});
      widget.onContentChanged?.call();
    } catch (_) {
      // A failed save keeps the previous persisted size; the slider still
      // reflects the draft until the sheet closes.
    }
  }

  Widget _paragraphBubbleSizeRow() => _adjustSlot(
    const ValueKey('reader-paragraph-bubble-size'),
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: ReaderValueSlider(
        sliderKey: const ValueKey('reader-paragraph-bubble-size'),
        label: '段评图标大小',
        value: _paragraphBubbleSize.toDouble(),
        min: 8,
        max: 48,
        divisions: 40,
        format: (value) => value.round().toString(),
        onPreview: (value) => unawaited(_setParagraphBubbleSize(value.round())),
        onCommitted: (value) =>
            unawaited(_setParagraphBubbleSize(value.round())),
        onInteractionChanged: (active) =>
            _preview(const ValueKey('reader-paragraph-bubble-size'), active),
      ),
    ),
  );

  Widget _paragraphCommentImageModeRow() => ReaderSettingsRow(
    label: '段评图片',
    child: ReaderSettingsChipRow(
      children: [
        for (final mode in ReaderParagraphCommentImageMode.values)
          ReaderSettingsChip(
            key: ValueKey('reader-comment-image-mode-${mode.name}'),
            label: switch (mode) {
              ReaderParagraphCommentImageMode.automatic => '自动',
              ReaderParagraphCommentImageMode.show => '显示',
              ReaderParagraphCommentImageMode.hide => '隐藏',
            },
            selected: value.paragraphCommentImageMode == mode,
            onTap: () => _apply(
              (current) => current.copyWith(paragraphCommentImageMode: mode),
            ),
          ),
      ],
    ),
  );

  Widget _dialogueStyleRow() => ReaderSettingsRow(
    label: '对话样式',
    child: ReaderSettingsChipRow(
      children: [
        for (final style in ReaderDialogueHighlightStyle.values)
          ReaderSettingsChip(
            key: ValueKey('reader-dialogue-style-${style.name}'),
            label: switch (style) {
              ReaderDialogueHighlightStyle.automatic => '自动',
              ReaderDialogueHighlightStyle.background => '背景',
              ReaderDialogueHighlightStyle.underline => '下划线',
            },
            selected: value.dialogueHighlightStyle == style,
            onTap: () => _apply(
              (current) => current.copyWith(dialogueHighlightStyle: style),
            ),
          ),
      ],
    ),
  );

  List<Widget> _videoSettings() => [
    const ReaderSettingsSectionHeader(title: '改编剧'),
    ReaderSettingsSwitchRow(
      label: '阅读器展示「看」悬浮球',
      value: value.showVideoButton,
      onChanged: (on) =>
          _apply((current) => current.copyWith(showVideoButton: on)),
    ),
    ReaderSettingsSwitchRow(
      label: '按阅读章节播放改编剧',
      value: value.videoChapterSync,
      onChanged: (on) =>
          _apply((current) => current.copyWith(videoChapterSync: on)),
    ),
  ];

  Widget _listeningSection() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const ReaderSettingsSectionHeader(title: '听书'),
      if (widget.showListeningSource)
        ReaderSettingsNavRow(
          label: '听书方式',
          icon: LucideIcons.headphones,
          onTap: () => _action(ReaderMoreSettingsResult.listeningSource),
        ),
      ReaderSettingsSwitchRow(
        label: '跟随翻页',
        value: value.listeningFollow,
        onChanged: (on) =>
            _apply((current) => current.copyWith(listeningFollow: on)),
      ),
      ReaderSettingsSwitchRow(
        label: '朗读句高亮',
        value: value.narrationHighlight,
        onChanged: (on) =>
            _apply((current) => current.copyWith(narrationHighlight: on)),
      ),
      // 高亮样式：背景色块 / 文字下划线，或「自动」（墨水屏下划线、其余背景）。
      // 高亮色板：第一枚「自动」跟随当前背景派生（背景同色系深一档），
      // 后面是可选的固定色。关掉高亮时不必展示。
      if (value.narrationHighlight) ...[
        ReaderSettingsRow(label: '高亮样式', child: _highlightStylePicker()),
        ReaderSettingsRow(label: '高亮颜色', child: _highlightColorPicker()),
      ],
    ],
  );

  /// 高亮样式选择：null = 自动（墨水屏下划线，其余背景色块）。
  Widget _highlightStylePicker() {
    final preset = ReaderSettingsTheme.of(context);
    final selected = value.narrationHighlightStyle;
    if (_compactForm) {
      return ReaderSettingsChipRow(
        children: [
          for (final (style, label) in const <(int?, String)>[
            (null, '自动'),
            (ReaderPreferences.narrationHighlightStyleWash, '背景'),
            (ReaderPreferences.narrationHighlightStyleUnderline, '下划线'),
          ])
            ReaderSettingsChip(
              key: ValueKey('reader-narration-style-${style ?? 'auto'}'),
              label: label,
              selected: selected == style,
              onTap: () => _apply(
                (current) => style == null
                    ? current.copyWith(autoNarrationHighlightStyle: true)
                    : current.copyWith(narrationHighlightStyle: style),
              ),
            ),
        ],
      );
    }

    Widget chip(int? style, String label) {
      final active = selected == style;
      return Padding(
        padding: const EdgeInsets.only(right: 10),
        child: InkWell(
          key: ValueKey('reader-narration-style-${style ?? 'auto'}'),
          borderRadius: BorderRadius.circular(8),
          onTap: () => _apply(
            (current) => style == null
                ? current.copyWith(autoNarrationHighlightStyle: true)
                : current.copyWith(narrationHighlightStyle: style),
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: active
                    ? preset.paletteOf(context).textColor
                    : preset
                          .paletteOf(context)
                          .textColor
                          .withValues(alpha: 0.25),
                width: active ? 2 : 1,
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: preset.paletteOf(context).textColor,
                fontSize: 13,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ),
      );
    }

    return Wrap(
      children: [
        chip(null, '自动'),
        chip(ReaderPreferences.narrationHighlightStyleWash, '背景'),
        chip(ReaderPreferences.narrationHighlightStyleUnderline, '下划线'),
      ],
    );
  }

  /// 高亮底色选择：null = 自动（跟随背景派生），其余为
  /// [ReaderPreferences.narrationHighlightPresets] 里的固定色。
  Widget _highlightColorPicker() {
    final preset = ReaderSettingsTheme.of(context);
    final selected = value.narrationHighlightColor;

    Widget dot(int? argb) {
      final active = selected == argb;
      final color = argb == null
          ? Color.alphaBlend(
              preset.paletteOf(context).textColor.withValues(alpha: 0.10),
              preset.paletteOf(context).panelColor,
            )
          : Color(argb);
      final swatch = Container(
        width: 26,
        height: 26,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: active
                ? preset.paletteOf(context).textColor
                : preset.paletteOf(context).textColor.withValues(alpha: 0.25),
            width: active ? 2 : 1,
          ),
        ),
        child: argb == null
            ? Icon(
                Icons.auto_awesome,
                size: 13,
                color: preset.paletteOf(context).textColor,
              )
            : null,
      );
      final target = InkWell(
        key: ValueKey('reader-narration-color-${argb ?? 'auto'}'),
        borderRadius: BorderRadius.circular(18),
        onTap: () => _apply(
          (current) => argb == null
              ? current.copyWith(autoNarrationHighlightColor: true)
              : current.copyWith(narrationHighlightColor: argb),
        ),
        child: _compactForm
            ? SizedBox(width: 48, height: 48, child: Center(child: swatch))
            : swatch,
      );
      return Padding(
        padding: EdgeInsets.only(right: _compactForm ? 0 : 10),
        child: _compactForm
            ? Semantics(
                button: true,
                selected: active,
                label: argb == null
                    ? '自动高亮颜色'
                    : '高亮颜色 ${ReaderPreferences.narrationHighlightPresets.indexOf(argb) + 1}',
                child: target,
              )
            : target,
      );
    }

    return Wrap(
      children: [
        dot(null),
        for (final argb in ReaderPreferences.narrationHighlightPresets)
          dot(argb),
      ],
    );
  }

  Widget _columnModeRow() => ReaderSettingsRow(
    label: '页面分栏',
    child: ReaderSettingsChipRow(
      children: [
        for (final mode in ReaderColumnMode.values)
          ReaderSettingsChip(
            key: ValueKey('reader-column-${mode.name}'),
            label: switch (mode) {
              ReaderColumnMode.auto => '自动',
              ReaderColumnMode.single => '单栏',
              ReaderColumnMode.dual => '双栏',
            },
            selected: value.effectiveColumnMode == mode,
            onTap: () => _apply(
              (current) => mode == ReaderColumnMode.auto
                  ? current.withPageSpread(ReaderPageSpread.auto)
                  : current.copyWith(
                      columnMode: mode,
                      pageMode: mode == ReaderColumnMode.dual
                          ? ReaderPageMode.paged
                          : null,
                    ),
            ),
          ),
      ],
    ),
  );

  Widget _infoModeRow() => ReaderSettingsRow(
    label: '阅读信息',
    child: ReaderSettingsChipRow(
      children: [
        for (final mode in ReaderInfoMode.values)
          ReaderSettingsChip(
            key: ValueKey('reader-info-${mode.name}'),
            label: switch (mode) {
              ReaderInfoMode.hidden => '关闭',
              ReaderInfoMode.compact => '简洁',
              ReaderInfoMode.detailed => '详细',
            },
            selected: value.readingInfoMode == mode,
            onTap: () =>
                _apply((current) => current.copyWith(readingInfoMode: mode)),
          ),
      ],
    ),
  );

  Widget _einkRefreshModeRow(EinkCapabilities caps) {
    final modes = caps.supportedModes;
    final effective = caps.resolveEffectiveMode(value.einkRefreshMode);
    return ReaderSettingsRow(
      label: '刷新模式',
      child: ReaderSettingsChipRow(
        key: const ValueKey('einkRefreshMode'),
        children: [
          for (final mode in modes)
            ReaderSettingsChip(
              key: ValueKey('einkRefreshMode-${mode.name}'),
              label: mode.label,
              selected: effective == mode,
              onTap: () =>
                  _apply((current) => current.copyWith(einkRefreshMode: mode)),
            ),
        ],
      ),
    );
  }

  Widget _einkRefreshRow() => ReaderSettingsRow(
    label: '整屏刷新',
    child: ReaderSettingsStepper(
      key: const ValueKey('einkRefreshInterval'),
      value: value.einkRefreshInterval == 0
          ? '关闭'
          : '${value.einkRefreshInterval} 页',
      decreaseTooltip: '减小刷新间隔',
      increaseTooltip: '增大刷新间隔',
      onDecrease: value.einkRefreshInterval > 0
          ? () => _apply(
              (current) => current.copyWith(
                einkRefreshInterval: current.einkRefreshInterval - 1,
              ),
            )
          : null,
      onIncrease: value.einkRefreshInterval < 100
          ? () => _apply(
              (current) => current.copyWith(
                einkRefreshInterval: current.einkRefreshInterval + 1,
              ),
            )
          : null,
    ),
  );
}
