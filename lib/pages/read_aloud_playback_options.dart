import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/audio_preferences.dart';
import '../services/read_aloud_playback_settings.dart';
import '../services/system_tts.dart';
import '../widgets/home/home_design.dart';

class ReadAloudPlaybackOptions extends StatefulWidget {
  const ReadAloudPlaybackOptions({super.key, required this.tts});
  final SystemTtsPlayback tts;

  @override
  State<ReadAloudPlaybackOptions> createState() =>
      _ReadAloudPlaybackOptionsState();
}

class _ReadAloudPlaybackOptionsState extends State<ReadAloudPlaybackOptions> {
  bool _ready = false, _saving = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await widget.tts.playbackSettings.load();
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      if (mounted) setState(() => _message = '读取播放设置失败，请重新打开');
    }
  }

  Future<void> _set(ReadAloudPlaybackOption option, bool enabled) async {
    setState(() => _saving = true);
    try {
      await widget.tts.setReadAloudPlaybackOption(option, enabled);
      if (mounted) setState(() => _message = '已保存播放设置');
    } catch (_) {
      if (mounted) {
        setState(
          () => _message = option == ReadAloudPlaybackOption.pauseOnCall
              ? '未能启用来电暂停，请检查电话状态权限'
              : '保存失败，原设置已保留',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.tts.playbackSettings,
    builder: (context, _) {
      final palette = HomePalette.of(context);
      final settings = widget.tts.playbackSettings;
      Widget toggle(
        ReadAloudPlaybackOption option,
        String title,
        String summary, {
        bool enabled = true,
      }) => SwitchListTile(
        key: ValueKey('read-aloud-playback-${option.name}'),
        contentPadding: EdgeInsets.zero,
        title: Text(title, style: TextStyle(color: palette.ink)),
        subtitle: Text(
          summary,
          style: TextStyle(color: palette.muted, fontSize: 12),
        ),
        value: settings[option],
        onChanged: _ready && !_saving && enabled
            ? (value) => unawaited(_set(option, value))
            : null,
      );
      return Column(
        key: const ValueKey('read-aloud-playback-options'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          toggle(
            ReadAloudPlaybackOption.ignoreAudioFocus,
            '忽略音频焦点',
            'Android 上允许与其他应用同时播放。开启或关闭时保持当前朗读位置。',
            enabled: widget.tts.supportsReadAloudAndroidPolicy,
          ),
          toggle(
            ReadAloudPlaybackOption.pauseOnCall,
            '来电暂停',
            '忽略音频焦点后可启用，需要电话状态权限。手动暂停后不会在挂断时自动恢复。',
            enabled:
                widget.tts.supportsReadAloudAndroidPolicy &&
                settings.ignoreAudioFocus,
          ),
          toggle(
            ReadAloudPlaybackOption.wakeLock,
            '朗读唤醒锁',
            'Android 上在朗读和准备音频期间保持 CPU 与 Wi-Fi 活跃，不会保持屏幕常亮。',
            enabled: widget.tts.supportsReadAloudAndroidPolicy,
          ),
          toggle(
            ReadAloudPlaybackOption.mediaButtonParagraph,
            '媒体键切段',
            '开启后耳机上一项、下一项跳转段落，关闭时沿用按章切换。',
          ),
          toggle(
            ReadAloudPlaybackOption.volumeKeyPage,
            '音量键翻页',
            '仅在朗读页面可见时用音量键上下翻页。离开页面恢复系统音量控制。',
          ),
          toggle(
            ReadAloudPlaybackOption.readByPage,
            '按页朗读',
            '按当前正文排版的实际页边界朗读，翻页处短暂停顿。',
          ),
          toggle(
            ReadAloudPlaybackOption.skipChapterTitle,
            '跳过章名',
            '换章时直接从正文开始，章节标题仍保留在页面与阅读进度中。',
          ),
          ValueListenableBuilder<bool>(
            valueListenable: AudioPreferences.instance.backgroundPlayback,
            builder: (context, value, _) => SwitchListTile(
              key: const ValueKey('read-aloud-playback-background'),
              contentPadding: EdgeInsets.zero,
              title: Text('允许后台朗读', style: TextStyle(color: palette.ink)),
              subtitle: Text(
                '与听书共用后台播放设置。关闭后切到后台会暂停。',
                style: TextStyle(color: palette.muted, fontSize: 12),
              ),
              value: value,
              onChanged: _saving
                  ? null
                  : (value) async {
                      try {
                        await AudioPreferences.instance.setBackgroundPlayback(
                          value,
                        );
                      } catch (_) {
                        if (mounted) setState(() => _message = '后台播放设置未能保存');
                      }
                    },
            ),
          ),
          if (_message != null)
            Text(_message!, style: TextStyle(color: palette.accentText)),
        ],
      );
    },
  );
}
