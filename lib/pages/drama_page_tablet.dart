part of 'drama_page.dart';

extension _TabletDramaFeed on _DramaPageState {
  bool _tabletFeedEnabled(double width, DramaChannel channel) =>
      channel.playsInline &&
      _gridShape(channel) == null &&
      isDramaTabletLandscape(MediaQuery.sizeOf(context)) &&
      width >= PlayerVideoLayout.minimumSideSplitWidth;

  double _tabletFeedSideWidth(double width) =>
      (width * .34).clamp(320.0, 390.0);

  void _tabletChangeDrama(DramaChannel channel, int index) {
    final controller = _pagesFor(channel.tabIndex);
    if (!controller.hasClients || _modalOpen || _openingId != null) return;
    unawaited(
      controller.animateToPage(
        index,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      ),
    );
  }

  Widget _tabletFeedNavigation(DramaChannel channel, int index, int count) =>
      Stack(
        children: [
          Positioned(
            top: MediaQuery.paddingOf(context).top,
            right: 4,
            child: IconButton(
              key: const Key('tablet-drama-toggle-sidebar'),
              tooltip: _tabletFeedSidebarOpen ? '收起侧栏' : '展开侧栏',
              onPressed: _toggleTabletFeedSidebar,
              color: Colors.white,
              icon: Icon(
                _tabletFeedSidebarOpen
                    ? LucideIcons.panel_right_close
                    : LucideIcons.panel_right_open,
              ),
            ),
          ),
          Positioned(
            right: 8,
            top: 0,
            bottom: 0,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton.filledTonal(
                    key: const Key('tablet-drama-previous'),
                    tooltip: '上一部',
                    onPressed: index > 0
                        ? () => _tabletChangeDrama(channel, index - 1)
                        : null,
                    icon: const Icon(LucideIcons.chevron_up),
                  ),
                  const SizedBox(height: 8),
                  IconButton.filledTonal(
                    key: const Key('tablet-drama-next'),
                    tooltip: '下一部',
                    onPressed: index + 1 < count
                        ? () => _tabletChangeDrama(channel, index + 1)
                        : null,
                    icon: const Icon(LucideIcons.chevron_down),
                  ),
                ],
              ),
            ),
          ),
        ],
      );

  Widget _tabletFeedControls(MediaItem item) => AnimatedBuilder(
    animation: Listenable.merge([
      _inline.playing,
      _inline.duration,
      _inline.position,
      _inline.activeVid,
      _inline.muted,
    ]),
    builder: (context, _) {
      final episodes = _inline.episodes;
      final index = _inline.activeEpisodeIndex ?? 0;
      final episode = index < episodes.length ? episodes[index].title : '';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (episode.isNotEmpty)
            Text(
              episode,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          _SeekBar(playback: _inline),
          Row(
            children: [
              IconButton(
                key: const Key('tablet-drama-play'),
                tooltip: _inline.playing.value ? '暂停' : '播放',
                onPressed: _togglePlay,
                color: Colors.white,
                icon: Icon(
                  _inline.playing.value ? LucideIcons.pause : LucideIcons.play,
                ),
              ),
              Expanded(
                child: Text(
                  '${formatPlaybackTime(_inline.position.value)} / ${formatPlaybackTime(_inline.duration.value)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
              IconButton(
                tooltip: _inline.muted.value ? '取消静音' : '静音',
                color: Colors.white,
                onPressed: () => unawaited(_inline.toggleMute()),
                icon: Icon(
                  _inline.muted.value
                      ? LucideIcons.volume_x
                      : LucideIcons.volume_2,
                ),
              ),
              IconButton(
                key: const Key('tablet-drama-fullscreen'),
                tooltip: '全屏观看',
                onPressed: () {
                  final active = _inline.activeId.value == item.id;
                  final complete =
                      active && hasCompleteEpisodeCatalogue(episodes);
                  _openPlayer(
                    item,
                    openFullScreen: true,
                    loadedEpisodes: complete ? episodes : null,
                    startEpisodeId: active
                        ? _inline.activeEpisode?.itemId
                        : null,
                  );
                },
                color: Colors.white,
                icon: const Icon(LucideIcons.maximize),
              ),
            ],
          ),
        ],
      );
    },
  );

  Widget _tabletFeedSidePanel(MediaItem item) => AnimatedBuilder(
    animation: Listenable.merge([
      _inline.activeId,
      _inline.activeVid,
      _inline.textureId,
      _inline.duration,
      _inline.error,
      _inline.playing,
    ]),
    builder: (context, _) => Theme(
      data: ThemeData.dark(useMaterial3: true),
      child: _TabletFeedSidebar(
        key: ValueKey(item.id),
        item: item,
        episodes: _inline.activeId.value == item.id
            ? _inline.episodes
            : const [],
        currentIndex: _inline.activeEpisodeIndex ?? 0,
        error: _inline.error.value,
        commentsLoader: widget.seriesCommentLoader,
        detailLoader: _isPluginMode
            ? null
            : widget.seriesDetailLoader ??
                  (widget.directoryLoader == null
                      ? ApiClient.instance.seriesDetail
                      : null),
        onOpenBook: _openDetail,
        onOpenDetail: () => _openSeriesDetail(item),
        onMore: () => unawaited(_showFeedMorePanel()),
        onDownload: _inline.episodes.isEmpty
            ? null
            : () => unawaited(_openFeedDownloadSheet()),
        onListen: _inline.episodes.isEmpty
            ? null
            : () => unawaited(_openFeedListenMode()),
        onRetry: () => unawaited(_inline.activate(item)),
        onSelectEpisode: (index) {
          if (_modalOpen || _openingId != null || _paging) return;
          unawaited(_inline.activate(item, startEpisodeIndex: index));
        },
      ),
    ),
  );
}

class _TabletFeedSidebar extends StatefulWidget {
  const _TabletFeedSidebar({
    required super.key,
    required this.item,
    required this.episodes,
    required this.currentIndex,
    required this.onSelectEpisode,
    required this.onOpenDetail,
    required this.onMore,
    required this.onRetry,
    required this.onOpenBook,
    this.detailLoader,
    this.onDownload,
    this.onListen,
    this.commentsLoader,
    this.error,
  });

  final MediaItem item;
  final List<Chapter> episodes;
  final int currentIndex;
  final ValueChanged<int> onSelectEpisode;
  final VoidCallback onOpenDetail, onMore, onRetry;
  final VoidCallback? onDownload, onListen;
  final ValueChanged<MediaItem> onOpenBook;
  final Future<SeriesDetail> Function(String)? detailLoader;
  final Future<PlayletCommentPage> Function(String)? commentsLoader;
  final String? error;

  @override
  State<_TabletFeedSidebar> createState() => _TabletFeedSidebarState();
}

class _TabletFeedSidebarState extends State<_TabletFeedSidebar> {
  bool _comments = false;
  bool _descending = false;
  final _episodeScroll = ScrollController();
  int _columns = 6;
  double _rowExtent = 52;

  // 批量预热只返回列表字段。停留在本剧后才取完整详情，切集、倒序和
  // 切换剧评复用同一个请求，快速滑过时不额外拉取原著。
  Timer? _detailTimer;
  Future<SeriesDetail>? _detail;

  @override
  void initState() {
    super.initState();
    _revealCurrentEpisode();
    final load = widget.detailLoader;
    if (load != null) {
      _detailTimer = Timer(const Duration(milliseconds: 500), () {
        setState(() {
          _detail = load(widget.item.seriesId ?? widget.item.id);
        });
      });
    }
  }

  void _revealCurrentEpisode() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_episodeScroll.hasClients || widget.episodes.isEmpty) {
        return;
      }
      final display = _descending
          ? widget.episodes.length - 1 - widget.currentIndex
          : widget.currentIndex;
      final row = display ~/ _columns;
      final offset = (row * _rowExtent).clamp(
        0.0,
        _episodeScroll.position.maxScrollExtent,
      );
      _episodeScroll.jumpTo(offset);
    });
  }

  @override
  void didUpdateWidget(covariant _TabletFeedSidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex ||
        oldWidget.episodes.length != widget.episodes.length) {
      _revealCurrentEpisode();
    }
  }

  @override
  void dispose() {
    _detailTimer?.cancel();
    _episodeScroll.dispose();
    super.dispose();
  }

  Future<void> _toggleFollow() async {
    try {
      final added = await ShelfStore.instance.toggle(widget.item);
      if (mounted) PlayerToast.show(context, added ? '已收藏' : '已取消收藏');
    } catch (_) {
      if (mounted) PlayerToast.show(context, '收藏失败，请重试');
    }
  }

  Widget _action(String label, IconData icon, VoidCallback? onTap) => Expanded(
    child: TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20),
          const SizedBox(height: 4),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final media = MediaQuery.of(context);
    final compact =
        media.size.height - media.padding.vertical <
        350 + media.textScaler.scale(120);
    return ColoredBox(
      color: const Color(0xff19191c),
      child: SafeArea(
        left: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    onTap: widget.onOpenDetail,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 42,
                            height: 58,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: StoryCover(item: item, cacheWidth: 120),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.title,
                                  maxLines: compact ? 1 : 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                                if (!compact && item.categories.isNotEmpty)
                                  Text(
                                    item.categories.take(3).join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.white60,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const Icon(
                            LucideIcons.chevron_right,
                            color: Colors.white54,
                            size: 18,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (!compact && item.intro.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        item.intro,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          height: 1.6,
                          color: Colors.white70,
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      ValueListenableBuilder<int>(
                        valueListenable: ShelfStore.instance.listenable,
                        builder: (_, _, _) => _action(
                          ShelfStore.instance.containsItem(item) ? '已收藏' : '收藏',
                          LucideIcons.star,
                          () => unawaited(_toggleFollow()),
                        ),
                      ),
                      _action('下载', LucideIcons.download, widget.onDownload),
                      _action('听剧', LucideIcons.headphones, widget.onListen),
                      _action('更多', LucideIcons.ellipsis, widget.onMore),
                    ],
                  ),
                  const Divider(height: 20, color: Colors.white12),
                  Row(
                    children: [
                      TextButton(
                        key: const Key('tablet-drama-episodes-tab'),
                        onPressed: () {
                          setState(() => _comments = false);
                          _revealCurrentEpisode();
                        },
                        child: Text(
                          '选集',
                          style: TextStyle(
                            color: _comments ? Colors.white60 : Colors.white,
                            fontWeight: _comments
                                ? FontWeight.normal
                                : FontWeight.bold,
                          ),
                        ),
                      ),
                      TextButton(
                        key: const Key('tablet-drama-comments-tab'),
                        onPressed: () => setState(() => _comments = true),
                        child: Text(
                          '剧评',
                          style: TextStyle(
                            color: _comments ? Colors.white : Colors.white60,
                            fontWeight: _comments
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: _comments
                  ? PlayletCommentPanel(
                      key: ValueKey('tablet-drama-comments-${item.id}'),
                      seriesId: item.seriesId ?? item.id,
                      embedded: true,
                      loader: widget.commentsLoader == null
                          ? null
                          : ({
                              required sort,
                              required count,
                              required cursor,
                              required tag,
                            }) => widget.commentsLoader!(
                              item.seriesId ?? item.id,
                            ),
                    )
                  : _episodes(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _episodes() {
    if (widget.episodes.isEmpty) {
      return Center(
        child: widget.error == null
            ? const CircularProgressIndicator()
            : TextButton(
                onPressed: widget.onRetry,
                child: const Text('加载选集失败，点击重试'),
              ),
      );
    }
    final complete = hasCompleteEpisodeCatalogue(widget.episodes);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  complete ? '共 ${widget.episodes.length} 集' : '完整目录暂不可用',
                  style: const TextStyle(color: Colors.white60, fontSize: 12),
                ),
              ),
              if (complete)
                TextButton(
                  key: const Key('tablet-drama-sort'),
                  onPressed: () {
                    setState(() => _descending = !_descending);
                    _revealCurrentEpisode();
                  },
                  child: Text(
                    _descending ? '正序' : '倒序',
                    style: const TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
              final columns =
                  ((constraints.maxWidth - 32) / (46 * scale.clamp(1, 1.8)))
                      .floor()
                      .clamp(3, 6);
              _columns = columns;
              _rowExtent = math.max(44, 32 * scale) + 8;
              return CustomScrollView(
                key: const Key('tablet-drama-episode-grid'),
                controller: _episodeScroll,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                    sliver: SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        crossAxisSpacing: 8,
                        mainAxisSpacing: 8,
                        mainAxisExtent: math.max(44, 32 * scale),
                      ),
                      itemCount: widget.episodes.length,
                      itemBuilder: (context, position) {
                        final index = _descending
                            ? widget.episodes.length - 1 - position
                            : position;
                        final episode = widget.episodes[index];
                        final selected = index == widget.currentIndex;
                        return Tooltip(
                          message: episode.title,
                          child: TextButton(
                            key: ValueKey('tablet-drama-episode-$index'),
                            onPressed:
                                episode.disabled || !episode.hasKnownIndex
                                ? null
                                : () => widget.onSelectEpisode(index),
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              foregroundColor: selected
                                  ? const Color(0xffff624e)
                                  : Colors.white,
                              backgroundColor: selected
                                  ? const Color(0xff3b2928)
                                  : const Color(0xff29292d),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(7),
                                side: BorderSide(
                                  color: selected
                                      ? const Color(0xffa7483b)
                                      : Colors.transparent,
                                ),
                              ),
                            ),
                            child: Text(
                              episode.hasKnownIndex ? '${index + 1}' : '当前',
                              maxLines: 1,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  if (_detail != null)
                    SliverToBoxAdapter(
                      child: FutureBuilder<SeriesDetail>(
                        future: _detail,
                        builder: (context, snapshot) {
                          final book = snapshot.data?.originalBook;
                          if (book == null || book.id.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          return SeriesDetailBookSection(
                            book: book,
                            onOpen: () => widget.onOpenBook(
                              MediaItem(
                                id: book.id,
                                title: book.title,
                                cover: book.cover,
                                author: '',
                                badge: '原著小说',
                                ep: '',
                                kind: 'book',
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
