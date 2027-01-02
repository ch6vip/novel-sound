part of 'audio_page.dart';

/// Reuse the exact source (including offline-only loaders) after a handoff.
extension _AudioPageRequest on _AudioPlaybackController {
  AudioPage reopenPage({
    int? index,
    Duration? position,
    bool autoplay = true,
  }) => AudioPage(
    pluginMedia: request.pluginMedia,
    bookId: _bookId,
    title: _title,
    cover: _cover,
    chapters: _sourceChapters,
    startIndex: index ?? _canonicalIndex,
    startPosition: position,
    initialToneId: position == null ? null : _toneId,
    initialRate: position == null ? null : _rate,
    autoplay: autoplay,
    historyStore: request.historyStore,
    playerFactory: request.playerFactory,
    sourceLoader: request.sourceLoader,
    sourceLoaderToneId: request.sourceLoaderToneId,
    sourcePreferences: request.sourcePreferences,
    voicesLoader: request.voicesLoader,
    extrasLoader: request.extrasLoader,
    subtitleLoader: request.subtitleLoader,
    timePointLoader: request.timePointLoader,
    contentLoader: request.contentLoader,
    offlineTextCache: request.offlineTextCache,
    excerptLoader: request.excerptLoader,
    directoryLoader: request.directoryLoader,
    downloadStore: request.downloadStore,
  );
}

extension _AudioReadAloudSwitch on _AudioPageState {
  Widget _modeTabs(AudioPageTheme theme, {required bool readAloud}) =>
      AudioPlaybackModeTabs(
        readAloud: readAloud,
        ink: theme.ink,
        muted: theme.muted,
        onChanged: (next) {
          if (!next && !readAloud) _cancelTextPreparation();
          if (next == readAloud || _changingMode) return;
          unawaited(_changeMode(next ? _startReading : _returnToAudio));
        },
      );

  void _cancelTextPreparation() {
    final pending = _preparingText;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  Future<void> _changeMode(Future<void> Function() change) async {
    if (_changingMode || !mounted) return;
    _changingMode = true;
    _changed();
    try {
      await change();
    } on AudioReadAloudUnavailable catch (error) {
      if (mounted) showAppNotice(context, error.message);
    } catch (error, stack) {
      AppLog.w('audio', '切换朗读模式失败', error: error, stack: stack);
      if (mounted) showAppNotice(context, '切换失败，请稍后重试');
    } finally {
      _changingMode = false;
      if (mounted) _changed();
    }
  }

  Future<LegadoHttpTtsRule?> _httpRule() async {
    final store = LegadoHttpTtsStore.instance;
    await store.load();
    if (!mounted) return null;
    if (store.selectedRule == null) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => const LegadoHttpTtsPage()),
      );
    }
    if (mounted && store.selectedRule == null) {
      showAppNotice(context, '请先选择 HTTP 朗读引擎');
    }
    return store.selectedRule;
  }

  Future<void> _startReading() async {
    final owner = _owner!;
    final audio = c;
    final generation = audio._generation;
    bool live() =>
        mounted &&
        owner._session == audio &&
        audio._current(generation) &&
        !audio._switchingVersion &&
        ModalRoute.of(context)?.isCurrent != false;
    if (audio._loading || !live()) {
      showAppNotice(context, '正在准备听书，请稍后切换');
      return;
    }

    final useHttp =
        (_preferredReadAloudEngine ??
                AudioPreferences.instance.listenEngine.value) ==
            ListenEngine.http ||
        !supportsSystemTts;
    final rule = useHttp ? await _httpRule() : null;
    if (!live() || (useHttp && rule == null)) return;

    final play = audio._wantPlay && !audio._completed;
    final cancel = _preparingText = Completer<void>();
    final pauseRevision = audio._pauseRevision + (play ? 1 : 0);
    final seek = audio._seekGeneration;
    bool unchanged() =>
        live() &&
        audio._pauseRevision == pauseRevision &&
        !audio._wantPlay &&
        audio._seekGeneration == seek;
    bool canSwitch() => unchanged() && !cancel.isCompleted;

    try {
      if (play) await audio._pauseForOtherMedia();
      if (!canSwitch()) return;
      _audioCheckpoint = audio._resumePosition;
      final result = await Future.any<AudioReadAloudPreparation?>([
        audio.prepareReadAloudBook().timeout(const Duration(seconds: 30)),
        cancel.future.then((_) => null),
      ]);
      if (!canSwitch() || result == null) return;
      final accepted = await owner.startSystemTts(
        result.book,
        httpRule: rule,
        autoplay: play,
        canSwitch: canSwitch,
      );
      if (!mounted || !accepted) return;
      _unbindSession();
      _mapping = result.mapping;
      _transcriptExpanded = false;
      _bindReadAloud(owner._tts!);
      if (result.notice case final message?) showAppNotice(context, message);
    } finally {
      _preparingText = null;
      // A failed or cancelled lookup keeps the same decoder and checkpoint.
      if (play && unchanged() && audio._ready && audio._appActive) {
        await audio._togglePlayback();
      }
    }
  }

  void _bindReadAloud(SystemTtsPlayback tts) {
    _readAloud?.removeListener(_readAloudChanged);
    _readAloud = tts;
    tts.addListener(_readAloudChanged);
  }

  Future<void> _openReadAloudBookInfo(SystemTtsPlayback tts) async {
    if (!mounted ||
        tts.closed ||
        !identical(_readAloud, tts) ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final book = tts.book;
    // This is an explicit details action. Do not apply the shelf's direct-reader
    // preference or replace/pause the playback session when opening the route.
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: 'read-aloud-book-info'),
        builder: (_) => DetailPage(
          item: MediaItem(
            id: book.bookId,
            title: book.title,
            cover: book.coverUrl,
            author: '',
            badge: '',
            ep: '',
            kind: 'book',
          ),
          readerStore: book.historyStore,
          chapterCache: book.cache,
          chapterLoader: book.textLoader,
          detailLoader: book.localOnly
              ? (id, {String tab = '小说'}) async => {
                  'data': {
                    'book_id': book.bookId,
                    'book_name': book.title,
                    'thumb_url': book.coverUrl,
                  },
                }
              : null,
          directoryLoader: book.localOnly
              ? (id, {String tab = '小说'}) async => [book.chapters]
              : null,
        ),
      ),
    );
  }

  Future<void> _returnToAudio() async {
    final owner = _owner!;
    final tts = _readAloud!;
    final play = tts.wantPlay && !tts.completed;
    final mapped = _mapping!.positionFor(tts);
    // Freeze the anchor before releasing focus and stopping queued speech.
    if (play) await tts.pause();
    if (!mounted || tts.closed || owner._tts != tts) return;
    final index = mapped == null
        ? -1
        : c._sourceChapters.indexWhere((e) => e.itemId == mapped.chapterId);
    final session = await owner.acquire(
      c.reopenPage(
        index: index < 0 ? null : index,
        position: index < 0 ? _audioCheckpoint : mapped!.position,
        autoplay: play,
      ),
      replacing: tts,
    );
    if (!mounted || session == null) return;
    tts.removeListener(_readAloudChanged);
    _readAloud = null;
    _mapping = null;
    _bindSession(session);
    if (index < 0) showAppNotice(context, '未匹配到对应音频，已恢复原听书进度');
  }

  Future<void> _switchReadAloudEngine(ListenEngine engine) async {
    final tts = _readAloud!;
    final http = engine == ListenEngine.http;
    final rule = http ? await _httpRule() : null;
    if (!mounted || tts.closed || (http && rule == null)) return;
    if (tts.isHttpTts == http && tts.httpRule == rule) return;
    final owner = _owner!;
    final accepted = await owner.startSystemTts(
      tts.book,
      httpRule: rule,
      replacing: tts,
      autoplay: tts.wantPlay,
    );
    if (!mounted || !accepted) return;
    _preferredReadAloudEngine = engine;
    _bindReadAloud(owner._tts!);
    await AudioPreferences.instance.setListenEngine(engine);
  }

  Future<void> _selectVoice(
    SystemTtsPlayback playback,
    ReadAloudVoiceSelection choice,
  ) async {
    final owner = _owner!;
    final roles = playback.roles;
    bool active() =>
        mounted &&
        _readAloud == playback &&
        owner._tts == playback &&
        !playback.closed &&
        playback.roles == roles;
    if (!active()) return;
    final rule = choice.httpRule;
    final params = choice.parameters;
    if (rule != null &&
        !LegadoHttpTtsStore.instance.rules.any((r) => identical(r, rule))) {
      throw StateError('朗读音源已改变，请重新选择');
    }
    final crossEngine =
        !identical(playback.httpRule, rule) ||
        (rule == null && playback.engine != choice.systemEngine);
    final wasPlaying = playback.wantPlay;
    try {
      if (crossEngine && wasPlaying) await playback.pause();
      if (!active()) return;
      final saved = await SystemTtsPreferences.load();
      if (!active()) return;
      final next = rule != null
          ? saved.copyWith(rate: params?.safeRate)
          : saved.copyWith(
              engine: choice.systemEngine,
              voice: choice.voiceId.isEmpty ? null : choice.voiceId,
              rate: params?.safeRate,
              pitch: params?.safePitch,
            );
      if (rule != null && crossEngine) {
        await playback.saveBookHttpVoice(rule, choice.voiceId);
      }
      if (!active()) return;
      if (rule == null || params != null) await next.save();
      if (!active()) return;
      if (!crossEngine) {
        if (rule != null) await playback.setLiveHttpVoice(choice.voiceId);
        if (rule == null || params != null) {
          await playback.applyPreferences(next);
        }
        return;
      }
      final accepted = await owner.startSystemTts(
        playback.book,
        replacing: playback,
        httpRule: rule,
        selectConfirmedSource: rule != null,
        autoplay: wasPlaying,
        canSwitch: active,
      );
      if (!mounted || !accepted) return;
      _preferredReadAloudEngine = choice.engine;
      _bindReadAloud(owner._tts!);
      await AudioPreferences.instance.setListenEngine(choice.engine);
    } finally {
      if (crossEngine &&
          wasPlaying &&
          active() &&
          !playback.wantPlay &&
          playback.error == null &&
          !playback.completed &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        await playback.resume();
      }
    }
  }

  Widget _readAloudScaffold(SystemTtsPlayback tts) {
    final palette = HomePalette.of(context);
    return Scaffold(
      backgroundColor: palette.eink ? Colors.white : Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          AbsorbPointer(
            absorbing: _changingMode,
            child: ReadAloudCoverScope(
              child: AudioReadAloudView(
                key: ObjectKey(tts),
                tts: tts,
                onListen: () => unawaited(_changeMode(_returnToAudio)),
                onOriginal: () => _owner!._openTts(tts),
                onBookInfo: () => unawaited(_openReadAloudBookInfo(tts)),
                onSettings: () => _owner!._openTtsSettings(context),
                onVoice: (choice) =>
                    _changeMode(() => _selectVoice(tts, choice)),
                onSwitchEngine: () => _owner!._showListenEngineSheet(
                  context,
                  onReadAloudEngine: (engine) =>
                      _changeMode(() => _switchReadAloudEngine(engine)),
                ),
              ),
            ),
          ),
          if (_changingMode)
            const SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: LinearProgressIndicator(minHeight: 2),
              ),
            ),
        ],
      ),
    );
  }
}
