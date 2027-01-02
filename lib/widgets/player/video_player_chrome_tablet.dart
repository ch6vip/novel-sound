part of '../video_player_chrome.dart';

/// 支持剧集侧栏的播放页共用这套横屏控件，随视频区宽度调整可见操作。
extension _TabletPlayerChrome on _VideoPlayerChromeState {
  bool get _tabletPlayer =>
      widget.shortSeries &&
      widget.splitPanel != null &&
      !_pictureInPicture &&
      isDramaTabletLandscape(_viewportSize);

  bool _useTabletBar(double width) => _tabletPlayer && width >= 350;
  double get _tabletMargin => (_stageSize.width * .028).clamp(16.0, 44.0);

  Widget _tabletHeader(EdgeInsets insets) {
    final narrow = _stageSize.width - insets.horizontal < 560;
    final detail = widget.onOpenSeriesDetail;
    final total = widget.episodes.length;
    final status = widget.seriesStatus;
    final meta = [
      _episodeNumberLabel,
      if (_completeCatalogue && total > 1) '全$total集',
      if (status != null && status.isNotEmpty) status,
    ].join('  ·  ');
    return Positioned(
      left: 0,
      top: 0,
      right: 0,
      child: Container(
        key: const ValueKey('player-top-bar'),
        padding: EdgeInsets.fromLTRB(
          insets.left + _tabletMargin - 12,
          insets.top + 14,
          insets.right,
          40,
        ),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xc9000000), Color(0x77000000), Colors.transparent],
          ),
        ),
        child: Row(
          children: [
            _tabletIcon(
              'tablet-back',
              '返回',
              Icons.arrow_back_ios_new_rounded,
              _back,
              size: 24,
            ),
            const SizedBox(width: 6),
            if (narrow)
              Expanded(
                child: Text(
                  _episodeNumberLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              )
            else
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: InkWell(
                    onTap: detail,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  _seriesTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 21,
                                    height: 1.25,
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (detail != null)
                                const Icon(
                                  Icons.chevron_right_rounded,
                                  color: Colors.white70,
                                  size: 22,
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              height: 1.25,
                              color: Colors.white70,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (_splitActive && !_splitCollapsed)
              _tabletIcon(
                'tablet-collapse',
                '收起侧栏',
                Icons.last_page_rounded,
                () => _setState(() => _splitCollapsed = true),
                size: 28,
              )
            else if (_splitActive || total > 1)
              TextButton.icon(
                key: ValueKey(
                  _splitActive ? 'player-split-expand' : 'landscape-episodes',
                ),
                onPressed: _splitActive
                    ? () => _setState(() => _splitCollapsed = false)
                    : _openPanel,
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white,
                  backgroundColor: Colors.white.withValues(alpha: .14),
                  minimumSize: const Size(88, 40),
                  tapTargetSize: MaterialTapTargetSize.padded,
                  visualDensity: VisualDensity.standard,
                ),
                icon: const Icon(Icons.playlist_play_rounded, size: 26),
                label: const Text(
                  '选集',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
            if (!narrow) const SizedBox(width: 10),
            if (widget.showPictureInPictureButton) ...[
              _tabletIcon(
                'player-pip-button',
                '小窗',
                Icons.picture_in_picture_alt_rounded,
                widget.onEnterPictureInPicture,
                size: 26,
              ),
              const SizedBox(width: 8),
            ],
            _tabletIcon(
              'player-more-button',
              '更多',
              Icons.more_horiz_rounded,
              _showSettingsPanel,
              endPadding: _tabletMargin - 12,
            ),
          ],
        ),
      ),
    );
  }

  Widget _tabletIcon(
    String key,
    String tooltip,
    IconData icon,
    VoidCallback? action, {
    double size = 32,
    double endPadding = 0,
  }) => IconButton(
    key: ValueKey(key),
    tooltip: tooltip,
    onPressed: action,
    constraints: BoxConstraints.tightFor(width: 52 + endPadding, height: 52),
    padding: EdgeInsets.only(right: endPadding),
    visualDensity: VisualDensity.standard,
    color: Colors.white,
    disabledColor: Colors.white30,
    icon: _playbackIcon(icon, size: size, shadows: const [_landShadow]),
  );

  Widget _tabletAction(String key, String label, VoidCallback action) =>
      TextButton(
        key: ValueKey(key),
        onPressed: action,
        style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          minimumSize: const Size(64, 48),
          maximumSize: const Size(132, 52),
          visualDensity: VisualDensity.standard,
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 17),
        ),
      );

  Widget _tabletControls(EdgeInsets insets, {required bool compact}) {
    final prefix = compact ? 'compact' : 'landscape';
    final narrow = _stageSize.width - insets.horizontal < 560;
    final multiple = widget.episodes.length > 1;
    final gap = SizedBox(width: _stageSize.width >= 960 ? 14 : 4);
    // 大字号下给拖动轨道留出空间，窄栏两端的时间最多各占四分之一。
    Widget clock(Widget value) => ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: (_stageSize.width - insets.horizontal) / 4,
      ),
      child: FittedBox(fit: BoxFit.scaleDown, child: value),
    );
    const timeStyle = TextStyle(
      color: Colors.white,
      fontWeight: FontWeight.w600,
      fontSize: 15,
      fontFeatures: [FontFeature.tabularFigures()],
      shadows: [_landShadow],
    );
    return Positioned(
      key: const ValueKey('tablet-controls-layer'),
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        padding: EdgeInsets.fromLTRB(
          insets.left + _tabletMargin,
          38,
          insets.right + _tabletMargin,
          insets.bottom + 14,
        ),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Color(0x89000000), Color(0xd9000000)],
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                clock(
                  ListenableBuilder(
                    listenable: _timeline,
                    builder: (context, _) {
                      final preview = _seekValue.value;
                      final shown = preview == null
                          ? _position.value
                          : widget.duration * preview;
                      return Text(
                        formatPlaybackTime(shown),
                        key: ValueKey('$prefix-time'),
                        style: timeStyle,
                      );
                    },
                  ),
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: _landscapeSeekBar(tablet: true, compact: compact),
                  ),
                ),
                const SizedBox(width: 18),
                clock(
                  Text(
                    formatPlaybackTime(widget.duration),
                    key: ValueKey('$prefix-total-time'),
                    style: timeStyle,
                  ),
                ),
              ],
            ),
            Row(
              children: [
                if (multiple && !narrow) ...[
                  _tabletIcon(
                    '$prefix-previous',
                    '上一集',
                    Icons.skip_previous_rounded,
                    widget.currentIndex > 0
                        ? () =>
                              unawaited(_selectEpisode(widget.currentIndex - 1))
                        : null,
                  ),
                  gap,
                ],
                _tabletIcon(
                  '$prefix-play',
                  _playbackRequested ? '暂停' : '播放',
                  _playbackRequested
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  _togglePlayback,
                  size: 42,
                ),
                if (multiple) ...[
                  gap,
                  _tabletIcon(
                    '$prefix-next',
                    '下一集',
                    Icons.skip_next_rounded,
                    _nextEpisodeOrToast,
                  ),
                ],
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: _tabletAction(
                      '$prefix-rate',
                      _rateText(_rate),
                      _showLandscapeRateSheet,
                    ),
                  ),
                ),
                if (widget.qualityVariants.length > 1) ...[
                  gap,
                  if (narrow)
                    _tabletIcon(
                      '$prefix-quality',
                      '清晰度',
                      Icons.hd_outlined,
                      _showLandscapeQualitySheet,
                      size: 26,
                    )
                  else
                    _tabletAction(
                      '$prefix-quality',
                      _qualityLabel(),
                      _showLandscapeQualitySheet,
                    ),
                ],
                gap,
                _tabletIcon(
                  '$prefix-fullscreen',
                  _fullScreen ? '退出全屏' : '全屏',
                  _fullScreen
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  _toggleFullScreen,
                  size: 36,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
