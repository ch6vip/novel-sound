import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/ai_reading/ai_client.dart' show AiNetworkException;
import '../services/read_aloud_display.dart';
import '../services/desktop_platform.dart';
import '../services/system_tts.dart';
import '../widgets/home/home_design.dart';
import 'audio_read_aloud_background.dart';
import 'audio_read_aloud_cache.dart';
import 'read_aloud_native_background_confirm.dart';
import 'read_aloud_playback_options.dart';
import 'read_aloud_surface.dart';

enum ReadAloudAction { speed, music, engine, stop }

Future<ReadAloudAction?> showReadAloudMore(
  BuildContext context, {
  required SystemTtsPlayback playback,
  required ReadAloudDisplay display,
  required bool dialogue,
  required ValueChanged<double> previewHeight,
}) async {
  try {
    return await showModalBottomSheet<ReadAloudAction>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheet) => ListenableBuilder(
        listenable: display,
        builder: (sheet, _) => readAloudDrawerScope(
          sheet,
          eink: HomePalette.of(sheet).eink,
          liquid: display.liquid,
          builder: (_) => _Options(
            tts: playback,
            display: display,
            dialogue: dialogue,
            previewHeight: previewHeight,
          ),
        ),
      ),
    );
  } finally {
    previewHeight(0);
  }
}

class _Options extends StatefulWidget {
  const _Options({
    required this.tts,
    required this.display,
    required this.dialogue,
    required this.previewHeight,
  });
  final SystemTtsPlayback tts;
  final ReadAloudDisplay display;
  final bool dialogue;
  final ValueChanged<double> previewHeight;

  @override
  State<_Options> createState() => _OptionsState();
}

class _OptionsState extends State<_Options> {
  bool _editingDialogue = false;
  String? _error;
  bool _switching = false;
  ReadAloudDisplay get display => widget.display;
  bool get _inkScreen => HomePalette.of(context).eink;
  ColorScheme get _colors => Theme.of(context).colorScheme;
  Color get _ink => _colors.onSurface;
  Color get _muted => _colors.onSurfaceVariant;
  Color get _accent => _colors.primary;

  Future<void> _save(Future<void> command) async {
    try {
      await command;
      if (mounted && _error != null) setState(() => _error = null);
    } catch (error) {
      if (mounted) setState(() => _error = '未能保存设置，请重试');
    }
  }

  Future<void> _switchBackground() async {
    final tts = widget.tts;
    if (_switching || tts.closed) return;
    final leaving = tts.nativeBackground;
    setState(() {
      _switching = true;
      _error = null;
    });
    try {
      if (leaving) {
        await tts.leaveNativeBackground();
      } else {
        final destination = await tts.castSession.planDestination();
        if (!mounted || tts.closed || tts != widget.tts) return;
        final storyboardDestination = await tts.planStoryboardDestination();
        if (!mounted || tts.closed || tts != widget.tts) return;
        final confirmed = await showReadAloudNativeBackgroundConfirmation(
          context,
          chapterCount: tts.book.chapters.length,
          castDestination: destination,
          storyboardDestination: storyboardDestination,
        );
        if (confirmed == null ||
            !mounted ||
            tts != widget.tts ||
            !tts.canPrepareNativeBackground ||
            tts.nativeBackground) {
          return;
        }
        await tts.prepareNativeBackground(
          autoplay: tts.wantPlay,
          castDestination: confirmed.castDestination,
          storyboardDestination: confirmed.storyboardDestination,
          storyboardOnDemand: confirmed.storyboardOnDemand,
          resumeStoryboard: confirmed.resumeStoryboard,
          confirmStoryboardWindows: (chapterTitle, requests, maximumRequests) =>
              showReadAloudNativeStoryboardWindowsConfirmation(
                context,
                chapterTitle: chapterTitle,
                requests: requests,
                maximumRequests: maximumRequests,
                current: () =>
                    mounted &&
                    !tts.closed &&
                    tts == widget.tts &&
                    tts.nativePreparing,
              ),
        );
      }
    } catch (error) {
      if (mounted) {
        _error = error is AiNetworkException
            ? error.message
            : leaving
            ? '未能切回普通朗读，请检查播放状态。'
            : '独立后台准备失败，请检查章节、音源和网络。';
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(_error!)));
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  Widget _background() => ListenableBuilder(
    listenable: widget.tts,
    builder: (context, _) {
      final tts = widget.tts;
      final active = tts.nativeBackground;
      return ListTile(
        key: const ValueKey('read-aloud-native-background'),
        title: _label(
          tts.nativePreparing
              ? '取消准备'
              : active
              ? '切回普通朗读'
              : '独立后台朗读',
          tts.nativePreparing
              ? tts.nativePreparationProgress
              : active
              ? tts.nativeStoryboardStatus ?? '已启用独立后台，切回后可播放在线歌曲'
              : '准备全书文本，兼容的音源可边合成边播放',
        ),
        trailing: Icon(
          tts.nativePreparing ? Icons.close : Icons.chevron_right_rounded,
          color: _muted,
        ),
        onTap: tts.nativePreparing
            ? tts.cancelNativePreparation
            : !_switching && (active || tts.canPrepareNativeBackground)
            ? _switchBackground
            : null,
      );
    },
  );

  void _openDialogue(bool open) {
    setState(() => _editingDialogue = open);
    if (!open) widget.previewHeight(0);
  }

  Widget _group(String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 9),
            child: Text(
              title,
              style: TextStyle(
                color: _accent,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        Material(
          color: _inkScreen
              ? Colors.white
              : display.liquid
              ? _colors.surfaceContainer.withValues(
                  alpha: Theme.of(context).brightness == Brightness.dark
                      ? .54
                      : .72,
                )
              : _ink.withValues(alpha: .065),
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_inkScreen ? 6 : 18),
            side: _inkScreen ? const BorderSide() : BorderSide.none,
          ),
          child: Column(
            children: [
              for (final (i, row) in children.indexed) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: _colors.outlineVariant,
                  ),
                row,
              ],
            ],
          ),
        ),
      ],
    ),
  );

  Widget _label(String title, [String? detail]) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: TextStyle(
          color: _ink,
          fontSize: 16,
          fontWeight: FontWeight.w500,
        ),
      ),
      if (detail != null) ...[
        const SizedBox(height: 3),
        Text(
          detail,
          style: TextStyle(color: _muted, fontSize: 12, height: 1.45),
        ),
      ],
    ],
  );

  Widget _toggle(ReadAloudOption key, String label, [String? detail]) {
    void set(bool enabled) => unawaited(_save(display.set(key, enabled)));
    return MergeSemantics(
      child: InkWell(
        key: ValueKey('read-aloud-setting-${key.name}'),
        onTap: () => set(!display[key]),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 10, 8),
          child: Row(
            children: [
              Expanded(child: _label(label, detail)),
              Switch(
                value: display[key],
                activeTrackColor: _accent,
                activeThumbColor: _colors.onPrimary,
                inactiveThumbColor: _muted,
                inactiveTrackColor: _colors.surfaceContainerHighest,
                onChanged: set,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _choice(
    String title,
    ReadAloudOption key,
    String first,
    String second,
  ) => Padding(
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label(title),
        const SizedBox(height: 10),
        ReadAloudSegments<bool>(
          value: display[key],
          items: {false: first, true: second},
          keyFor: (enabled) =>
              ValueKey('read-aloud-setting-${key.name}-$enabled'),
          onChanged: (enabled) => _save(display.set(key, enabled)),
        ),
      ],
    ),
  );

  Widget _link(
    IconData icon,
    String label,
    VoidCallback open, {
    String? detail,
  }) => InkWell(
    onTap: open,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: Row(
        children: [
          Icon(icon, color: _muted, size: 21),
          const SizedBox(width: 12),
          Expanded(child: _label(label, detail)),
          Icon(Icons.chevron_right_rounded, color: _muted),
        ],
      ),
    ),
  );

  Widget _slider(DialogueScale key, String title, String unit) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
    child: Column(
      children: [
        Row(
          children: [
            Expanded(child: _label(title)),
            Text(
              '${display.scale(key)} $unit',
              style: TextStyle(color: _accent),
            ),
          ],
        ),
        Slider(
          key: ValueKey('read-aloud-dialogue-${key.name}'),
          activeColor: _accent,
          inactiveColor: _muted.withValues(alpha: _inkScreen ? 1 : .35),
          value: display.scale(key).toDouble(),
          min: key.min.toDouble(),
          max: key.max.toDouble(),
          divisions: key.steps,
          onChanged: (v) => display.preview(key, v.round()),
          onChangeEnd: (_) => _save(display.saveScale(key)),
        ),
      ],
    ),
  );

  List<Widget> _dialogue() => [
    _group('', [
      _toggle(ReadAloudOption.separateSides, '左右分列', '主角在右侧，其余角色在左侧'),
      _toggle(ReadAloudOption.reveal, '跟读显字', '只显示已经读到的内容'),
    ]),
    _group('', [
      _slider(DialogueScale.avatar, '头像大小', 'dp'),
      _slider(DialogueScale.font, '对白字号', 'sp'),
      _slider(DialogueScale.transparency, '气泡透明度', '%'),
    ]),
  ];

  List<Widget> _main(HomePalette palette) {
    void close(ReadAloudAction action) => Navigator.pop(context, action);
    return [
      ReadAloudBackgroundPanel(
        book: widget.tts.book,
        eink: palette.eink,
        oled: palette.oled,
      ),
      const SizedBox(height: 16),
      _group('显示设置', [
        _choice('抽屉外观', ReadAloudOption.liquid, '封面取色', '液态玻璃'),
        _toggle(ReadAloudOption.autoHide, '自动隐藏控制栏', '播放时 5 秒无操作自动隐藏'),
        _toggle(ReadAloudOption.pages, '分页指示器', '关闭后仅保留封面页，同时关闭横向滑动'),
        _toggle(ReadAloudOption.cover, '封面'),
        _toggle(ReadAloudOption.bookName, '书名'),
        _toggle(ReadAloudOption.subtitle, '实时字幕'),
        if (display[ReadAloudOption.subtitle])
          _choice('字幕样式', ReadAloudOption.simple, '卡片', '简洁'),
        if (widget.dialogue && display[ReadAloudOption.pages])
          _link(
            Icons.forum_outlined,
            '对白设置',
            () => _openDialogue(true),
            detail: display[ReadAloudOption.separateSides] ? '左右分列' : '全部居左',
          ),
      ]),
      _group('播放设置', [
        if (widget.tts.supportsThought && widget.tts.roles?.enabled == true)
          ListenableBuilder(
            listenable: widget.tts,
            builder: (context, _) => SwitchListTile(
              title: _label('心声混响', '只对分镜标记的心声生效，支持系统合成文件与 HTTP 朗读'),
              activeTrackColor: _accent,
              value: widget.tts.thoughtEnabled,
              onChanged: (v) => _save(widget.tts.setThoughtEnabled(v)),
            ),
          ),
        if (isAndroidPlatform) _background(),
        ListenableBuilder(
          listenable: widget.tts,
          builder: (context, _) =>
              widget.tts.supportsMix || widget.tts.supportsNativeMix
              ? _link(
                  Icons.music_note_outlined,
                  '背景音乐与音效',
                  () => close(ReadAloudAction.music),
                )
              : const SizedBox.shrink(),
        ),
        _link(Icons.speed, '语速与音调', () => close(ReadAloudAction.speed)),
        _link(
          Icons.settings_outlined,
          '朗读引擎管理',
          () => close(ReadAloudAction.engine),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: ReadAloudPlaybackOptions(tts: widget.tts),
        ),
      ]),
      _group('', [
        _link(
          Icons.receipt_long_outlined,
          '任务日志',
          () =>
              showReadAloudTaskLog(context, widget.tts, liquid: display.liquid),
        ),
        _link(
          Icons.storage_outlined,
          '音频缓存容量与清理',
          () => showReadAloudCacheSettings(
            context,
            widget.tts,
            liquid: display.liquid,
          ),
        ),
      ]),
      _group('', [
        _link(
          Icons.stop_circle_outlined,
          '停止朗读',
          () => close(ReadAloudAction.stop),
          detail: '停止服务并关闭播放器',
        ),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return ListenableBuilder(
      listenable: display,
      builder: (context, _) {
        final height =
            MediaQuery.sizeOf(context).height * (_editingDialogue ? .68 : .85);
        if (_editingDialogue) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && context.mounted && _editingDialogue) {
              widget.previewHeight(context.size?.height ?? height);
            }
          });
        }
        return PopScope<ReadAloudAction>(
          canPop: !_editingDialogue,
          onPopInvokedWithResult: (popped, _) {
            if (!popped && _editingDialogue) _openDialogue(false);
          },
          child: ReadAloudGlassSurface(
            eink: palette.eink,
            liquid: display.liquid,
            child: SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: height),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: 10),
                    Container(
                      width: 34,
                      height: 4,
                      decoration: BoxDecoration(
                        color: _muted.withValues(alpha: .6),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    Row(
                      children: [
                        IconButton(
                          tooltip: _editingDialogue ? '返回朗读设置' : '关闭朗读设置',
                          icon: Icon(
                            _editingDialogue ? Icons.chevron_left : Icons.close,
                            color: _ink,
                            size: 20,
                          ),
                          style: IconButton.styleFrom(
                            backgroundColor:
                                _inkScreen || MediaQuery.highContrastOf(context)
                                ? _colors.surface
                                : _ink.withValues(alpha: .075),
                            padding: const EdgeInsets.all(5),
                            minimumSize: const Size(40, 40),
                            shape: CircleBorder(
                              side: _inkScreen
                                  ? BorderSide(color: _ink)
                                  : BorderSide.none,
                            ),
                          ),
                          onPressed: () => _editingDialogue
                              ? _openDialogue(false)
                              : Navigator.pop(context),
                        ),
                        Expanded(
                          child: Text(
                            _editingDialogue ? '对白设置' : '朗读设置',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: _ink,
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (_editingDialogue)
                          TextButton(
                            onPressed: () => _save(display.resetDialogue()),
                            child: Text('还原', style: TextStyle(color: _accent)),
                          )
                        else
                          const SizedBox(width: 48),
                      ],
                    ),
                    if (_error != null)
                      Text(_error!, style: TextStyle(color: _accent)),
                    Flexible(
                      child: SingleChildScrollView(
                        key: PageStorageKey(
                          'read-aloud-more-$_editingDialogue',
                        ),
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: _editingDialogue
                              ? _dialogue()
                              : _main(palette),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
