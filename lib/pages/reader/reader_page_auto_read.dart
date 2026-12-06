part of '../reader_page.dart';

extension _ReaderPageAutoRead on _ReaderPageState {
  void _trackAutoReadPanelRoute(TransitionRoute<dynamic> route) {
    if (!_autoReadPanelRoutes.add(route)) return;
    // A route becomes current before the sheet finishes its reverse animation.
    // Keep the bar hidden until that sheet's overlay entries are removed.
    unawaited(
      route.completed.then((_) {
        if (!mounted || _autoReadDisposed) return;
        _setState(() => _autoReadPanelRoutes.remove(route));
      }),
    );
  }

  void _toggleAutoTurn({bool keepControls = false}) {
    if (_autoRead.isActive) {
      _stopAutoTurn();
      return;
    }
    _closeSelectionBar(clearSelection: true);
    _clearLocationHighlight();
    if (!keepControls) _setControlsVisible(false);
    _resetAutoRead();
    _autoRead.secondsPerPage = _preferences.autoTurnSeconds;
    _autoRead.eink = einkModeNotifier.value;
    _autoRead.start(paused: keepControls);
  }

  void _stopAutoTurn() {
    _autoRead.stop();
    _resetAutoRead();
  }

  void _pauseAutoTurn() => _autoRead.pause();

  void _toggleAutoReadPaused() {
    if (!_autoRead.isActive) return;
    if (_autoRead.isPaused) {
      _closeSelectionBar(clearSelection: true);
      _setControlsVisible(false);
      _autoRead.resume();
    } else {
      _autoRead.pause();
    }
  }

  void _onAutoReadChanged() {
    if (!mounted || _autoReadDisposed) return;
    if (!_autoRead.isActive) _autoReadProgress.value = 0;
    _setState(() {});
  }

  void _onAutoReadEinkChanged() {
    if (!mounted || _autoReadDisposed) return;
    _resetAutoRead();
    _autoRead.eink = einkModeNotifier.value;
    _setState(() {});
  }

  void _resetAutoRead() {
    ++_autoReadRevision;
    _autoReadProgress.value = 0;
    _autoReadNextLayout = null;
    _autoReadNextIndex = null;
    _autoReadNextRequest = null;
    _autoRead.reset();
  }

  void _changeAutoReadSpeed(int seconds, {bool save = false}) {
    final value = seconds.clamp(1, 120);
    _autoRead.secondsPerPage = value;
    _preferencesDirty = true;
    _setState(() {
      _preferences = _preferences.copyWith(autoTurnSeconds: value);
    });
    if (save) unawaited(_savePreferences());
  }

  void _changeAutoReadMode(ReaderAutoReadPageMode mode) {
    if (mode == _preferences.autoReadPageMode) return;
    _resetAutoRead();
    _preferencesDirty = true;
    _setState(() {
      _preferences = _preferences.copyWith(autoReadPageMode: mode);
    });
    unawaited(_savePreferences());
  }

  bool _canAutoReadAdvance() {
    if (!mounted ||
        !_routeCurrent ||
        !_appActive ||
        _controlsVisible ||
        _readerPanelOpen ||
        _selection != null ||
        _loading ||
        !_progressReady ||
        _changingChapter ||
        _error != null) {
      return false;
    }
    if (!_paged || einkModeNotifier.value) return true;
    final layout = _chapterLayout;
    if (layout == null || (_pagedKey.currentState?.isTurning ?? true)) {
      return false;
    }
    if (_pageIndex < layout.pages.length - 1 ||
        _index >= widget.chapters.length - 1) {
      return true;
    }
    if (_autoReadNextIndex == _index + 1 && _autoReadNextLayout != null) {
      return true;
    }
    _prepareAutoReadNextPage(layout.spec);
    return false;
  }

  double _autoReadViewportHeight() {
    if (_paged) return _chapterLayout?.spec.viewport.height ?? 0;
    if (_scrollController.hasClients) {
      return _scrollController.position.viewportDimension;
    }
    return _chapterLayout?.spec.viewport.height ?? 0;
  }

  void _prepareAutoReadNextPage(ReaderLayoutSpec spec) {
    if (_autoReadNextRequest != null) return;
    final revision = _autoReadRevision;
    final next = _index + 1;
    _autoReadNextRequest = () async {
      try {
        final chapter = await _loadJoinedChapter(next, spec);
        if (!mounted || revision != _autoReadRevision) return;
        _setState(() {
          _autoReadNextIndex = next;
          _autoReadNextLayout = chapter.layout;
        });
      } catch (_) {
        if (mounted && revision == _autoReadRevision) {
          _stopAutoTurn();
          _showMessage('下一章暂时无法读取，自动阅读已停止');
        }
      } finally {
        if (revision == _autoReadRevision) _autoReadNextRequest = null;
      }
    }();
  }

  Future<bool> _advanceAutoRead(double pixels) async {
    if (!_canAutoReadAdvance()) return true;
    if (!_paged) {
      if (!_scrollController.hasClients) return true;
      final position = _scrollController.position;
      if (position.pixels >= position.maxScrollExtent - .01) {
        if (_index >= widget.chapters.length - 1) return false;
        // Joined scrolling extends its existing window as offset approaches
        // the edge. Let that loader finish instead of opening a second route.
        if (_joined) {
          return _joinedKey.currentState?.nextChapterLoadFailed != true;
        }
        return _autoReadDiscretePage();
      }
      _scrollController.jumpTo(
        (position.pixels + pixels).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      return true;
    }
    var pending = _autoReadProgress.value + pixels;
    final height = _chapterLayout!.spec.viewport.height;
    if (height <= 0) return true;
    while (pending >= height && _autoRead.isActive && !_autoRead.isPaused) {
      _autoReadProgress.value = height;
      final revision = _autoReadRevision;
      if (!await _autoReadDiscretePage()) return false;
      if (!mounted || !_autoRead.isActive) return false;
      if (revision != _autoReadRevision) return true;
      pending -= height;
      _autoReadProgress.value = 0;
      if (!_canAutoReadAdvance()) {
        _autoReadProgress.value = pending;
        return true;
      }
    }
    _autoReadProgress.value = pending;
    return true;
  }

  Future<bool> _autoReadDiscretePage() async {
    if (!mounted) return false;
    final previousIndex = _index;
    final previousPage = _pageIndex;
    final previousOffset = _scrollController.hasClients
        ? _scrollController.offset
        : null;
    if (_paged && _pagedKey.currentState?.isAtEndPage == true) return false;
    if (!_paged &&
        _index >= widget.chapters.length - 1 &&
        _scrollController.hasClients &&
        _scrollController.offset >=
            _scrollController.position.maxScrollExtent - .01) {
      return false;
    }
    _autoReadCommitting = true;
    try {
      await _turnPage(1, automatic: true);
    } finally {
      _autoReadCommitting = false;
    }
    return mounted &&
        _error == null &&
        (_index != previousIndex ||
            _pageIndex != previousPage ||
            (_scrollController.hasClients &&
                _scrollController.offset != previousOffset));
  }

  Widget _buildAutoReadBar(ReaderThemePreset preset) => ReaderAutoReadBar(
    preset: preset,
    paused: _autoRead.isPaused,
    secondsPerPage: _autoRead.secondsPerPage,
    pageMode: _preferences.autoReadPageMode,
    showPageMode: _paged && !einkModeNotifier.value,
    onStop: _stopAutoTurn,
    onTogglePaused: _toggleAutoReadPaused,
    onSpeedChanged: _changeAutoReadSpeed,
    onSpeedChangeEnd: (seconds) => _changeAutoReadSpeed(seconds, save: true),
    onPageModeChanged: _changeAutoReadMode,
  );
}
