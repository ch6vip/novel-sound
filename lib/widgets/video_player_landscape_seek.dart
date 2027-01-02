part of 'video_player_chrome.dart';

/// Keep drag previews and native progress live without rebuilding the controls.
extension _LandscapeSeekBar on _VideoPlayerChromeState {
  Widget _landscapeSeekBar({bool tablet = false, bool compact = false}) =>
      ListenableBuilder(
        listenable: _timeline,
        builder: (context, _) => StorySeekBar(
          key: ValueKey(compact ? 'compact-seek' : 'landscape-seek'),
          value: _progressValue,
          enabled: widget.duration > Duration.zero,
          seeking: _seeking,
          onStart: _startSeek,
          onChanged: (value) => _seekValue.value = value,
          onEnd: (value) => unawaited(_finishSeek(value)),
          onCancel: _cancelSeek,
          trackWidth: tablet ? 4 : 3,
          thumbRadius: tablet ? 7 : 6,
          progressColor: const Color(0xFFFA6725),
          trackColor: const Color(0x47FFFFFF),
        ),
      );
}
