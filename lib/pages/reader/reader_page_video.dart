part of '../reader_page.dart';

extension _ReaderPageVideo on _ReaderPageState {
  // Callers rebuild the menu after invalidating its pending navigation.
  void _cancelVideoOpen() {
    _videoOpenRequest?.cancel();
    _videoOpenRequest = null;
  }

  Future<void> _loadVideoMatch() async {
    if (!DramaFeaturePreferences.visible ||
        !supportsVideoPlayback ||
        widget.localOnly ||
        !_usesCore ||
        _chapters.isEmpty ||
        !_preferencesReady ||
        !_preferences.showVideoButton ||
        _videoMatch != null ||
        _videoMatchRequest != null) {
      return;
    }
    final now = DateTime.now();
    if (_videoMatchAttempt != null &&
        now.difference(_videoMatchAttempt!) < const Duration(seconds: 15)) {
      return;
    }
    _videoMatchAttempt = now;
    final request = _videoMatchRequest = BackendRequest();
    try {
      var match = await ApiClient.instance.withCancellation(
        request,
        () => ApiClient.instance.readerVideoMatch(_shelfEntry.id),
      );
      // Books can have confirmed adaptations without any timed chapters.
      if (!match.available && mounted && !request.isCancelled) {
        final result = await _readerAdaptations(match);
        final items = result.items.where((item) => !item.unavailable);
        if (items.isNotEmpty) {
          match = ReaderVideoMatch(
            seriesId: items.first.id,
            chapters: match.chapters,
            bySeries: match.bySeries,
            lastMatchedChapterId: match.lastMatchedChapterId,
            covers: {for (final item in items) item.id: item.cover},
          );
        }
      }
      if (mounted && !request.isCancelled) {
        _setState(() => _videoMatch = match);
      }
    } catch (_) {
      // An optional entry must not interrupt reading; retry on a later menu open.
    } finally {
      if (identical(_videoMatchRequest, request)) _videoMatchRequest = null;
    }
  }

  Future<BookAdaptationsResult> _readerAdaptations(
    ReaderVideoMatch match,
  ) async {
    final id = _shelfEntry.id;
    if (_shelfEntry.source != 'fanqie' ||
        !RegExp(r'^[1-9][0-9]{0,19}$').hasMatch(id)) {
      return const BookAdaptationsResult(items: []);
    }
    return BookAdaptationsService.instance.load(id, match: match);
  }

  Future<void> _openReaderVideo() async {
    final match = _videoMatch;
    if (!DramaFeaturePreferences.visible ||
        !supportsVideoPlayback ||
        _openingVideo ||
        match == null ||
        !match.available ||
        _loading ||
        _error != null ||
        !_controlsVisible ||
        !_preferences.showVideoButton ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final chapterId = _chapter.itemId;
    final sync = _preferences.videoChapterSync;
    final defaultId =
        (sync ? match.chapters[chapterId]?.seriesId : null) ?? match.seriesId;
    var request = BackendRequest();
    _setState(() => _videoOpenRequest = request);
    bool current() =>
        mounted &&
        !request.isCancelled &&
        identical(match, _videoMatch) &&
        DramaFeaturePreferences.visible &&
        _controlsVisible &&
        _preferences.showVideoButton &&
        chapterId == _chapter.itemId &&
        ModalRoute.of(context)?.isCurrent == true;
    try {
      BookAdaptationsResult result;
      try {
        result = await _readerAdaptations(
          match,
        ).timeout(const Duration(seconds: 5));
      } on Exception {
        // A failed optional list must not block the existing video-match entry.
        result = const BookAdaptationsResult(items: []);
      }
      if (!mounted || !current()) return;
      // A transient failure for the original video-match entry must not
      // force a switch to a different adaptation that happened to load.
      final choices = result.failedSeriesIds.contains(defaultId)
          ? const <RelatedSeries>[]
          : result.items.where((item) => !item.unavailable).toList();
      if (choices.isEmpty &&
          result.items.any(
            (item) => item.id == defaultId && item.unavailable,
          )) {
        _showMessage('该改编剧暂不可播放');
        return;
      }
      RelatedSeries? chosen;
      if (choices.length > 1 ||
          (choices.length == 1 && choices.single.id != defaultId)) {
        // The reader cancels in-flight navigation when another route opens.
        // Hand off to the picker before starting the directory request.
        _videoOpenRequest = null;
        _readerPanelOpen = true;
        try {
          chosen = await showBookAdaptations(
            context,
            choices,
            matchedSeriesIds: {
              if (sync)
                for (final item in choices)
                  if (match.chapterFor(chapterId, item.id) != null) item.id,
            },
          );
        } finally {
          _releaseReaderPanelIfCurrent();
        }
        if (chosen == null || !current()) return;
        request = BackendRequest();
        _setState(() => _videoOpenRequest = request);
      } else if (choices.length == 1 && choices.single.id == defaultId) {
        chosen = choices.single;
      }
      final seriesId = chosen?.id ?? defaultId;
      final mapped = sync ? match.chapterFor(chapterId, seriesId) : null;
      final tab = chosen?.kind == 'manju' ? '漫剧' : '短剧';
      final api = ApiClient.instance;
      final (directory, detail) = await api.withCancellation(request, () async {
        return (
          await api.directory(seriesId, tab: tab),
          await api.seriesDetail(seriesId),
        );
      });
      final episodes = await loadVideoCatalogue(
        seriesId: seriesId,
        tab: tab,
        loader: () => parseDirectoryAsync(directory),
      );
      if (episodes.isEmpty) throw const ApiException('暂无可播放的改编剧集');
      Map<String, dynamic>? saved;
      try {
        saved = await PlayerHistory(_readerStore).load(seriesId);
      } catch (_) {
        // Local history is optional; never synthesize a progress record.
      }
      if (!mounted ||
          request.isCancelled ||
          !DramaFeaturePreferences.visible ||
          !_controlsVisible ||
          chapterId != _chapter.itemId) {
        return;
      }
      final mappedIndex = mapped == null
          ? -1
          : episodes.indexWhere((episode) => episode.itemId == mapped.videoId);
      final resumeIndex = resumeEpisodeIndex(saved, episodes);
      final index = mappedIndex >= 0 ? mappedIndex : resumeIndex ?? 0;
      if (episodes[index].disabled) {
        throw const ApiException('该剧集暂不可播放');
      }
      String? message;
      if (sync) {
        final maxIndex = _sourceChapters.indexWhere(
          (chapter) => chapter.itemId == match.lastMatchedChapterId,
        );
        message = mappedIndex >= 0
            ? '已定位在读章节剧情'
            : resumeIndex == null
            ? '暂无本章剧情，将从首集播放'
            : maxIndex >= 0 &&
                  _sourceChapters.indexWhere((c) => c.itemId == chapterId) >
                      maxIndex
            ? '暂无后续章节剧情，已定位上次在看'
            : '暂无本章剧情，已定位上次在看';
      }
      _captureScrollProgress();
      await _persistProgress();
      if (!mounted ||
          request.isCancelled ||
          !DramaFeaturePreferences.visible ||
          !_controlsVisible ||
          !_preferences.showVideoButton ||
          ModalRoute.of(context)?.isCurrent != true ||
          chapterId != _chapter.itemId) {
        return;
      }
      // Hand navigation off before closing the menu cancels pending actions.
      _videoOpenRequest = null;
      _releaseSystemBarsForChildRoute(closeControls: true);
      try {
        if (message != null) _showMessage(message);
        await Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => PlayerPage(
              bookId: seriesId,
              kind:
                  chosen?.kind ??
                  (parseMediaIdResult(directory, seriesId)?.kind == 'manju'
                      ? 'manju'
                      : 'video'),
              title: detail.title.isEmpty
                  ? chosen?.title ?? widget.title
                  : detail.title,
              cover: detail.cover.isNotEmpty
                  ? detail.cover
                  : chosen?.cover ?? match.covers[seriesId] ?? '',
              eps: episodes,
              startIndex: index,
              shortSeries: true,
              initialSeriesDetail: detail,
              historyStore: _readerStore,
              // Chapter synchronization targets the episode beginning, not an
              // unrelated saved position inside that same episode.
              startPosition: mappedIndex >= 0 ? Duration.zero : null,
            ),
          ),
        );
      } finally {
        _finishChildRouteNavigation();
      }
    } catch (_) {
      if (mounted && !request.isCancelled) {
        _showMessage('改编剧暂时无法打开，请稍后重试');
      }
    } finally {
      if (mounted && identical(_videoOpenRequest, request)) {
        _setState(() => _videoOpenRequest = null);
      }
    }
  }
}
