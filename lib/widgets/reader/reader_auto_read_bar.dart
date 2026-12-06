import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/reader_auto_read_speed.dart';
import '../../services/reader_preferences.dart';
import '../wenku/wenku_ui.dart';
import 'reader_theme.dart';

/// Compact controls shown while automatic reading is active.
class ReaderAutoReadBar extends StatefulWidget {
  const ReaderAutoReadBar({
    super.key,
    required this.preset,
    required this.paused,
    required this.secondsPerPage,
    required this.pageMode,
    required this.showPageMode,
    required this.onStop,
    required this.onTogglePaused,
    required this.onSpeedChanged,
    required this.onSpeedChangeEnd,
    required this.onPageModeChanged,
  });

  final ReaderThemePreset preset;
  final bool paused;
  final int secondsPerPage;
  final ReaderAutoReadPageMode pageMode;
  final bool showPageMode;
  final VoidCallback onStop;
  final VoidCallback onTogglePaused;
  final ValueChanged<int> onSpeedChanged;
  final ValueChanged<int> onSpeedChangeEnd;
  final ValueChanged<ReaderAutoReadPageMode> onPageModeChanged;

  @override
  State<ReaderAutoReadBar> createState() => _ReaderAutoReadBarState();
}

class _ReaderAutoReadBarState extends State<ReaderAutoReadBar> {
  late int _seconds = _normalizeSeconds(widget.secondsPerPage);
  bool _dragging = false;

  static int _normalizeSeconds(int seconds) => seconds.clamp(
    readerAutoReadSpeedLevels.last,
    readerAutoReadSpeedLevels.first,
  );

  @override
  void didUpdateWidget(ReaderAutoReadBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && oldWidget.secondsPerPage != widget.secondsPerPage) {
      _seconds = _normalizeSeconds(widget.secondsPerPage);
    }
  }

  void _speedChanged(double position) {
    final seconds = readerAutoReadSecondsAtPosition(position);
    if (seconds == _seconds) return;
    setState(() => _seconds = seconds);
    widget.onSpeedChanged(seconds);
  }

  void _speedChangeEnded(double position) {
    final seconds = readerAutoReadSecondsAtPosition(position);
    if (seconds != _seconds) {
      setState(() => _seconds = seconds);
      widget.onSpeedChanged(seconds);
    }
    _dragging = false;
    widget.onSpeedChangeEnd(seconds);
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: widget.preset.theme(Theme.of(context)),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        child: Align(
          alignment: Alignment.bottomCenter,
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: LiquidGlass(
              key: const ValueKey('reader-auto-read-bar'),
              radius: 18,
              thickness: 16,
              tintColor: widget.preset.panelColor,
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact =
                      constraints.maxWidth < 360 ||
                      MediaQuery.textScalerOf(context).scale(14) > 18;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _header(),
                      const SizedBox(height: 4),
                      _speedRow(compact: compact),
                      if (widget.showPageMode) ...[
                        const SizedBox(height: 6),
                        _pageModeDock(),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header() {
    final preset = widget.preset;
    final status = widget.paused ? '已暂停' : '运行中';
    return Row(
      children: [
        Icon(LucideIcons.gauge, size: 18, color: preset.accentColor),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '自动阅读',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: preset.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                status,
                key: ValueKey(
                  widget.paused
                      ? 'reader-auto-read-status-paused'
                      : 'reader-auto-read-status-running',
                ),
                maxLines: 1,
                style: TextStyle(color: preset.mutedTextColor, fontSize: 11),
              ),
            ],
          ),
        ),
        GlassIconButton(
          key: const ValueKey('reader-auto-read-toggle-paused'),
          icon: widget.paused
              ? LucideIcons.circle_play
              : LucideIcons.circle_pause,
          label: widget.paused ? '继续自动阅读' : '暂停自动阅读',
          color: preset.textColor,
          onPressed: widget.onTogglePaused,
          compactMainPage: true,
        ),
        GlassIconButton(
          key: const ValueKey('reader-auto-read-stop'),
          icon: LucideIcons.square,
          label: '停止自动阅读',
          color: preset.accentColor,
          onPressed: widget.onStop,
          compactMainPage: true,
        ),
      ],
    );
  }

  Widget _speedRow({required bool compact}) {
    final preset = widget.preset;
    final value = Text(
      '$_seconds 秒',
      key: const ValueKey('reader-auto-read-speed-value'),
      maxLines: 1,
      style: TextStyle(
        color: preset.accentColor,
        fontSize: 12,
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    return Row(
      children: [
        if (!compact) ...[
          Text(
            '慢',
            style: TextStyle(color: preset.mutedTextColor, fontSize: 11),
          ),
          const SizedBox(width: 4),
        ],
        Expanded(
          child: Semantics(
            label: '自动阅读速度',
            child: GlassControls.slider(
              context,
              key: const ValueKey('reader-auto-read-speed'),
              value: readerAutoReadSpeedPosition(_seconds),
              min: 0,
              max: (readerAutoReadSpeedLevels.length - 1).toDouble(),
              divisions: readerAutoReadSpeedLevels.length - 1,
              compact: true,
              accentColor: preset.accentColor,
              trackColor: preset.borderColor,
              thumbColor: preset.panelColor,
              tint: preset.panelColor,
              semanticFormatter: (position) =>
                  '${readerAutoReadSecondsAtPosition(position)} 秒',
              onChanged: _speedChanged,
              onChangeStart: (_) => _dragging = true,
              onChangeEnd: _speedChangeEnded,
            ),
          ),
        ),
        if (!compact) ...[
          const SizedBox(width: 4),
          Text(
            '快',
            style: TextStyle(color: preset.mutedTextColor, fontSize: 11),
          ),
        ],
        const SizedBox(width: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 58),
          child: Align(alignment: Alignment.centerRight, child: value),
        ),
      ],
    );
  }

  Widget _pageModeDock() {
    final preset = widget.preset;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: preset.fieldColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: preset.borderColor),
      ),
      child: Row(
        children: [
          _pageModeChoice(
            key: const ValueKey('reader-auto-read-mode-cover'),
            label: '覆盖揭幕',
            mode: ReaderAutoReadPageMode.cover,
          ),
          const SizedBox(width: 3),
          _pageModeChoice(
            key: const ValueKey('reader-auto-read-mode-scroll'),
            label: '滚动推进',
            mode: ReaderAutoReadPageMode.scroll,
          ),
        ],
      ),
    );
  }

  Widget _pageModeChoice({
    required Key key,
    required String label,
    required ReaderAutoReadPageMode mode,
  }) {
    final preset = widget.preset;
    final selected = widget.pageMode == mode;
    final duration = preset.isEink
        ? Duration.zero
        : const Duration(milliseconds: 140);
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        enabled: !selected,
        label: '$label自动阅读方式',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: key,
            onTap: selected ? null : () => widget.onPageModeChanged(mode),
            borderRadius: BorderRadius.circular(9),
            child: AnimatedContainer(
              duration: duration,
              constraints: const BoxConstraints(minHeight: 36),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: selected ? preset.accentColor : Colors.transparent,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                label,
                maxLines: 2,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: selected
                      ? preset.isDark
                            ? preset.backgroundColor
                            : Colors.white
                      : preset.textColor,
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
