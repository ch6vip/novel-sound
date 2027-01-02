import 'package:material_ui/material_ui.dart';

import '../../models/video_fit.dart';

/// 「更多」是独立路由，在面板内即时更新当前档，不等播放器重建。
class VideoFitRow extends StatefulWidget {
  const VideoFitRow({
    super.key,
    required this.initialFit,
    required this.onChanged,
    this.dark = false,
    this.landscape = false,
  });

  final VideoFit initialFit;
  final ValueChanged<VideoFit> onChanged;
  final bool dark;
  final bool landscape;

  @override
  State<VideoFitRow> createState() => _VideoFitRowState();
}

class _VideoFitRowState extends State<VideoFitRow> {
  late VideoFit _fit = widget.initialFit;

  @override
  void didUpdateWidget(VideoFitRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialFit != widget.initialFit ||
        oldWidget.landscape != widget.landscape) {
      _fit = widget.initialFit;
    }
  }

  Future<void> _choose() async {
    final landscape = widget.landscape;
    final initialFit = _fit;
    final onChanged = widget.onChanged;
    final choices = landscape
        ? const [VideoFit.contain, VideoFit.fillFrame]
        : VideoFit.values;
    final selected = await showDialog<VideoFit>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(landscape ? '横屏画幅' : '画幅'),
        children: [
          for (final fit in choices)
            ListTile(
              key: ValueKey('video-fit-${fit.storageName}'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(fit.label),
              subtitle: Text(switch (fit) {
                VideoFit.adaptive => '保留完整高度，左右最多各裁 6%',
                VideoFit.contain => '显示全部画面，可能留黑边',
                VideoFit.fillFrame => '铺满播放区域，可能裁掉字幕',
              }),
              selected: fit == initialFit,
              // ListTile 默认会把标题和说明也染成主色，浅色底上小字对比度不足。
              selectedColor: Theme.of(context).colorScheme.onSurface,
              trailing: fit == initialFit
                  ? Icon(
                      Icons.check_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    )
                  : null,
              onTap: () => Navigator.pop(context, fit),
            ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
            child: Text(
              landscape
                  ? '横屏画幅单独记忆。横剧双指张开可等比铺满，可能裁掉字幕。竖剧横放、展开侧栏和小窗时保持完整。'
                  : '竖屏与平板横屏画幅分别记忆。竖屏画幅只调整竖版短剧，手机横屏、分屏和小窗保持完整画面。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
    if (!mounted || selected == null || selected == initialFit) return;
    if (landscape == widget.landscape) {
      setState(() => _fit = selected);
    }
    // 对话框在旋转前打开时仍写回打开时的画幅偏好。
    onChanged(selected);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ink = widget.dark ? Colors.white : colors.onSurface;
    final muted = widget.dark
        ? Colors.white.withValues(alpha: .6)
        : colors.onSurfaceVariant;
    return Semantics(
      key: const ValueKey('player-more-video-fit-row'),
      button: true,
      label: '画幅',
      value: _fit.label,
      onTap: _choose,
      excludeSemantics: true,
      child: InkWell(
        onTap: _choose,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(Icons.aspect_ratio_rounded, size: 22, color: ink),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '画幅',
                    style: TextStyle(
                      fontSize: 16,
                      color: ink,
                      fontWeight: widget.dark
                          ? FontWeight.normal
                          : FontWeight.bold,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    _fit.label,
                    textAlign: TextAlign.end,
                    style: TextStyle(fontSize: 14, color: muted),
                  ),
                ),
                Icon(Icons.chevron_right, size: 22, color: muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
