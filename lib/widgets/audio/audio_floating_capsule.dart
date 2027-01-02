part of '../../pages/audio_page.dart';

/// A manual resume request. Never creates an idle player at startup.
class RecentListen {
  const RecentListen({this.request, this.narration})
    : assert((request == null) != (narration == null));

  /// Builds the listening request; loading the directory may fail.
  final Future<AudioPage> Function()? request;
  final Map<String, dynamic>? narration;
}

typedef RecentListenLoader = Future<RecentListen?> Function();

Future<RecentListen?> loadRecentListen() async {
  final history = await LibraryStore.instance.history();
  final saved = await NarrationCheckpointStore.instance.load();
  // An unrelated reading/video record must not hide the last listening
  // position. Only use a checkpoint while its book remains in history.
  final audio = history.where((entry) => entry['kind'] == 'audio').firstOrNull;
  if (saved != null && NarrationCheckpointStore.shouldOffer(saved, history)) {
    return RecentListen(narration: saved);
  }
  return audio == null
      ? null
      : audioHistoryRequest(audio, HiveAudioDownloadStore.instance);
}

RecentListen? audioHistoryRequest(
  Map<String, dynamic> entry,
  HiveAudioDownloadStore store,
) {
  final bookId = historyContentId(entry);
  if (bookId.isEmpty) return null;
  final title = entry['title']?.toString() ?? '';
  final cover = entry['cover']?.toString() ?? '';
  return RecentListen(
    request: () async {
      final tone = entry['toneId'];
      final chapter = entry['chapterId'] ?? entry['episodeId'];
      if (tone is String &&
          tone.isNotEmpty &&
          chapter is String &&
          chapter.isNotEmpty) {
        if (!store.isReady) await store.warmUp();
        final book = await store
            .resumeBook(bookId, tone, chapter)
            .catchError((Object _) => null);
        if (book != null) {
          return AudioPage(
            bookId: bookId,
            title: title,
            cover: cover,
            chapters: book.chapters,
            startIndex: book.chapters.indexWhere((c) => c.itemId == chapter),
            initialToneId: tone,
            preferDownloadedStart: true,
            downloadStore: store,
          );
        }
      }
      final volumes = await ApiClient.instance.directoryChapters(
        bookId,
        tab: '听书',
      );
      final chapters = [for (final volume in volumes) ...volume];
      if (chapters.isEmpty) throw const FormatException('暂无听书目录');
      await ReaderChapterOrder.instance.load();
      final startIndex =
          ReaderChapterOrder.instance.resolveResumeSourceIndex(
            bookId,
            chapters,
            entry,
            audioOnly: true,
          ) ??
          ReaderChapterOrder.instance.defaultStartIndex(bookId, chapters);
      return AudioPage(
        bookId: bookId,
        title: title,
        cover: cover,
        chapters: chapters,
        startIndex: startIndex,
      );
    },
  );
}

/// The capsule half of [_AudioPlaybackScopeState]: it lives in the
/// Navigator's Overlay, while the state owns sessions and their queue.
extension _AudioCapsule on _AudioPlaybackScopeState {
  Future<void> _resumeRecent() async {
    if (_resuming) return;
    if (_session case final session?) return _openAudio(session);
    if (_tts case final tts?) return _openTts(tts);
    _resuming = true;
    final revision = ++_revision;
    try {
      final recent = await widget.recentListen();
      if (!_available(revision)) return;
      if (recent == null) {
        _toast('暂无可恢复的听书记录');
        return;
      }
      if (recent.narration case final checkpoint?) {
        if (await _restoreNarration(checkpoint, revision, paused: false) &&
            mounted &&
            _tts != null &&
            _revision == revision + 1) {
          _openTts(_tts!);
        }
      } else {
        final request = await recent.request!();
        if (!_available(revision)) return;
        final session = await acquire(request, expectedRevision: revision);
        if (mounted && session != null && _revision == revision + 1) {
          _openAudio(session);
        }
      }
    } catch (_) {
      if (_available(revision)) _toast('暂时无法继续收听，请稍后重试');
    } finally {
      _resuming = false;
    }
  }

  /// A listening page left in the back stack can't restart a closed session.
  /// Officially closing the capsule exits AudioPlayActivity too, so drop
  /// those pages; the page the user is looking at stays put.
  void _retireViews(_AudioPlaybackController session) {
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null) return;
    for (final view in _views.toList()) {
      if (!view.mounted || !identical(view._session, session)) continue;
      final route = ModalRoute.of(view.context);
      if (route == null ||
          route.isCurrent ||
          !route.isActive ||
          route.navigator != navigator) {
        continue;
      }
      navigator.removeRoute(route);
    }
  }

  void _openAudio(_AudioPlaybackController session) {
    if (!identical(_session, session) || session._closed) return;
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null) return;
    for (final view in _views.toList().reversed) {
      if (!view.mounted || !identical(view._session, session)) continue;
      final route = ModalRoute.of(view.context);
      if (route == null || !route.isActive || route.navigator != navigator) {
        continue;
      }
      navigator.popUntil((candidate) => identical(candidate, route));
      return;
    }
    if (identical(_openingAudio, session)) return;
    _openingAudio = session;
    Route<void> route(WidgetBuilder builder) {
      // Platform transitions own the Cupertino edge swipe and Android predictive back.
      final platform = Theme.of(navigator.context).platform;
      if ((platform != TargetPlatform.windows &&
              platform != TargetPlatform.linux) ||
          !expressiveControls(navigator.context)) {
        return MaterialPageRoute<void>(builder: builder);
      }
      return PageRouteBuilder<void>(
        pageBuilder: (context, _, _) => builder(context),
        transitionDuration: const Duration(milliseconds: 360),
        transitionsBuilder: (context, animation, _, child) {
          final curved = animation.drive(
            CurveTween(curve: Curves.easeOutCubic),
          );
          return FadeTransition(
            opacity: curved,
            child: ScaleTransition(
              alignment: Alignment.bottomCenter,
              scale: Tween<double>(begin: .84, end: 1).animate(curved),
              child: child,
            ),
          );
        },
      );
    }

    unawaited(
      navigator.push<void>(route((_) => session.reopenPage())).whenComplete(() {
        if (identical(_openingAudio, session)) _openingAudio = null;
      }),
    );
  }

  Object? get _playbackError {
    final session = _session;
    return session != null && !session._closed ? session._error : _tts?.error;
  }

  /// Officially a playback error is a toast; the capsule falls back to its
  /// play icon (`pn2/i.java` `b.i`). The listening page shows errors inline.
  void _toastNewError({String? readerBookId}) {
    final error = _playbackError;
    if (error == null) {
      _toastedError = null;
      return;
    }
    final readerMatches =
        readerBookId != null && _switchBookMatches(readerBookId);
    if (error == _toastedError ||
        (!readerMatches && !(_routes?.visible ?? false))) {
      return;
    }
    _toastedError = error;
    _toast(error.toString());
  }

  void _toast(String message) {
    final context = widget.navigatorKey.currentContext;
    if (context == null) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 112),
      ),
    );
  }

  Future<void> _showReaderVoices(BuildContext context, String bookId) async {
    VoicePickerOutcome outcome;
    try {
      outcome = await ReaderAudioBridge.openVoiceSettings(context, bookId);
    } catch (_) {
      outcome = VoicePickerOutcome.failed;
    }
    if (!mounted || !context.mounted) return;
    switch (outcome) {
      case VoicePickerOutcome.changed:
        _toast('已切换声音');
      case VoicePickerOutcome.unavailable:
        _toast('暂时无法获取音色列表');
      case VoicePickerOutcome.failed:
        _toast('切换失败，请稍后重试');
      case VoicePickerOutcome.dismissed:
        break;
    }
  }

  /// 胶囊三点的分派：播放中换音色，没在播就选引擎。
  ///
  /// 「没在播」按用户口径含暂停——暂停时多半是要换一套来源重听，挑音色
  /// 反而是次要动作。
  Future<void> _showCapsuleMore(
    BuildContext context,
    _AudioPlaybackController session,
  ) async {
    final playing = (session._player?.playing ?? false) && session._wantPlay;
    if (playing) {
      final action = await showHomeSheet<String>(
        context: context,
        title: '朗读选项',
        children: [
          ListTile(
            key: const ValueKey('capsule-more-voices'),
            leading: const Icon(LucideIcons.audio_lines),
            title: const Text('切换音色'),
            onTap: () => Navigator.pop(context, 'voices'),
          ),
          ListTile(
            key: const ValueKey('capsule-more-engine'),
            leading: const Icon(LucideIcons.headphones),
            title: const Text('切换播放引擎'),
            onTap: () => Navigator.pop(context, 'engine'),
          ),
        ],
      );
      if (!mounted || !context.mounted) return;
      if (action == 'voices') {
        await _showReaderVoices(context, session._bookId);
      } else if (action == 'engine') {
        await _showListenEngineSheet(context);
      }
      return;
    }
    await _showListenEngineSheet(context);
  }

  Widget _playerEntry(VoidCallback onTap) => ListTile(
    key: const ValueKey('capsule-tts-player'),
    leading: const Icon(LucideIcons.maximize_2),
    title: const Text('全屏朗读'),
    subtitle: const Text('点悬浮封面或长按阅读菜单封面进入'),
    onTap: onTap,
  );

  void _expandTts(BuildContext context, SystemTtsPlayback tts) {
    if (!context.mounted || tts.closed || tts != _tts) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (playerContext) => TtsPlayerPage(
          tts: tts,
          switchEngine: () => _showListenEngineSheet(playerContext),
        ),
      ),
    );
  }

  /// 暂停时仍然直接显示引擎选择，同时保留进入全屏朗读的入口。
  Future<void> _showTtsMore(BuildContext context, SystemTtsPlayback tts) async {
    if (tts.wantPlay && !tts.closed) {
      final timerText = sleepTimerLabel(
        chapters: tts.sleepChoice.chapters,
        remaining: tts.sleepRemaining,
      );
      final action = await showHomeSheet<String>(
        context: context,
        title: '朗读选项',
        children: [
          _playerEntry(() => Navigator.pop(context, 'player')),
          ListTile(
            key: const ValueKey('capsule-more-tts-live'),
            leading: const Icon(LucideIcons.gauge),
            title: Text(tts.isHttpTts ? '调速与定时' : '调速、音调与定时'),
            subtitle: Text(
              tts.isHttpTts
                  ? '语速 ${tts.rate.toStringAsFixed(1)}× · $timerText'
                  : '语速 ${tts.rate.toStringAsFixed(1)}× · 音调 ${tts.pitch.toStringAsFixed(1)}× · $timerText',
            ),
            onTap: () => Navigator.pop(context, 'live'),
          ),
          ListTile(
            key: const ValueKey('capsule-more-tts-settings'),
            leading: const Icon(LucideIcons.sliders_horizontal),
            title: const Text('朗读设置'),
            onTap: () => Navigator.pop(context, 'settings'),
          ),
          ListTile(
            key: const ValueKey('capsule-more-engine'),
            leading: const Icon(LucideIcons.headphones),
            title: const Text('切换播放引擎'),
            onTap: () => Navigator.pop(context, 'engine'),
          ),
        ],
      );
      if (!mounted || !context.mounted) return;
      if (action == 'player') {
        _expandTts(context, tts);
      } else if (action == 'live') {
        await showTtsLiveControlSheet(context, tts);
      } else if (action == 'settings') {
        _openTtsSettings(context);
      } else if (action == 'engine') {
        await _showListenEngineSheet(context);
      }
      return;
    }
    await _showListenEngineSheet(context, pausedTts: tts);
  }

  /// 「选择播放引擎」：智能朗读（作品音频）或系统朗读（手机本地 TTS）。
  ///
  /// 选完写进 [AudioPreferences]，之后所有听书入口起播都按它走——阅读页
  /// 的听书按钮、胶囊的播放键都算。
  Future<void> _showListenEngineSheet(
    BuildContext context, {
    SystemTtsPlayback? pausedTts,
    Future<void> Function(ListenEngine)? onReadAloudEngine,
  }) async {
    final current = onReadAloudEngine == null
        ? AudioPreferences.instance.listenEngine.value
        : _tts?.isHttpTts == true
        ? ListenEngine.http
        : ListenEngine.system;
    var expand = false;
    Future<Object?>? sheetClosed;
    final previous = _tts;
    final picked = await showHomeSheet<ListenEngine>(
      context: context,
      title: '选择播放引擎',
      children: [
        if (pausedTts != null)
          _playerEntry(() {
            expand = true;
            Navigator.pop(context);
          }),
        for (final engine in ListenEngine.values.where(
          (engine) =>
              (engine != ListenEngine.system || supportsSystemTts) &&
              (engine != ListenEngine.smart || onReadAloudEngine == null),
        ))
          Builder(
            builder: (tileContext) {
              final palette = HomePalette.of(tileContext);
              final (icon, title, subtitle) = switch (engine) {
                ListenEngine.smart => (
                  LucideIcons.headphones,
                  '智能朗读',
                  '作品自带朗读音频，音色可换，需要联网',
                ),
                ListenEngine.system => (
                  LucideIcons.mic,
                  '系统朗读',
                  '手机已装的 TTS 引擎，离线可用，音色由系统决定',
                ),
                ListenEngine.http => (
                  LucideIcons.globe,
                  'HTTP 朗读',
                  '使用自定义的 Legado JSON 在线朗读规则',
                ),
              };
              return ListTile(
                key: ValueKey('listen-engine-${engine.name}'),
                leading: Icon(icon, color: palette.muted),
                title: Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                    color: palette.ink,
                  ),
                ),
                subtitle: Text(
                  subtitle,
                  style: TextStyle(fontSize: 12.5, color: palette.muted),
                ),
                trailing: engine == current
                    ? Icon(LucideIcons.check, color: palette.accentText)
                    : null,
                onTap: () {
                  sheetClosed = ModalRoute.of(tileContext)?.completed;
                  Navigator.pop(tileContext, engine);
                },
              );
            },
          ),
      ],
    );
    if (expand && pausedTts != null && mounted && context.mounted) {
      _expandTts(context, pausedTts);
      return;
    }
    if (picked == null || !mounted) return;
    // Switching closes the old player route. Let the sheet detach from its
    // overlay first so its accessibility tree cannot outlive that route.
    if (previous != null) await sheetClosed;
    if (!mounted || !context.mounted || previous != _tts) return;
    if (onReadAloudEngine != null) {
      await onReadAloudEngine(picked);
      return;
    }
    await AudioPreferences.instance.setListenEngine(picked);
    if (!mounted || !context.mounted) return;
    // 暂停态换引擎要立刻接上：以前只记偏好，当前会话还挂着旧引擎，用户
    // 得关掉胶囊再重进才生效。接不上（音频切系统/HTTP 朗读时不在书页）就只记
    // 偏好，提示下一步怎么走。
    final resumed = await ReaderAudioBridge.resumeWithEngine(context, picked);
    if (!mounted) return;
    _toast(
      resumed
          ? switch (picked) {
              ListenEngine.smart => '播放引擎：智能朗读',
              ListenEngine.system => '播放引擎：系统朗读',
              ListenEngine.http => '播放引擎：HTTP 朗读',
            }
          : switch (picked) {
              ListenEngine.smart => '已切换到智能朗读，点「听书」继续',
              ListenEngine.system => '已切换到系统朗读，回书页点「听书」继续',
              ListenEngine.http => '已切换到 HTTP 朗读，确认已配置规则后回书页点「听书」继续',
            },
    );
  }

  void _openTtsSettings(BuildContext context) {
    if (_tts?.isHttpTts ??
        (AudioPreferences.instance.listenEngine.value == ListenEngine.http)) {
      Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => const LegadoHttpTtsPage()),
      );
      return;
    }
    if (!supportsSystemTts) {
      _toast(windowsSystemTtsUnavailableMessage);
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const SystemTtsSettingsPage()),
    );
  }

  /// The overlay and reader menu borrow the same session and control path.
  Widget _buildCapsule(
    BuildContext context, {
    bool inReaderMenu = false,
    bool monochrome = false,
    VoidCallback? onOpenBook,
  }) {
    final routes = _routes;
    if (routes == null && !inReaderMenu) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: routes == null ? _tick : Listenable.merge([routes, _tick]),
      builder: (context, _) {
        final session = _session;
        final tts = _tts;
        if (!inReaderMenu &&
            routes?.atRoot == true &&
            !AudioPreferences.instance.showHomeCapsule.value) {
          return const SizedBox.shrink();
        }
        // The reader's menu/route owns visibility; popup sheets cover it.
        final visible = inReaderMenu || (routes?.visible ?? false);
        Widget? player;
        if (session != null && !session._closed) {
          final error = session._error != null;
          player = AudioFloatingPlayer(
            key: ObjectKey(session),
            inReaderMenu: inReaderMenu,
            monochrome: monochrome,
            keyPrefix: inReaderMenu ? 'reader-menu' : 'audio-floating',
            title: session._title,
            cover: session._cover,
            progress: session._position,
            readProgress: () {
              final duration = session._duration.inMilliseconds;
              return duration <= 0
                  ? 0
                  : session._position.value.inMilliseconds / duration;
            },
            playing:
                (session._player?.playing ?? false) &&
                session._wantPlay &&
                !session._completed,
            loading: session._loading || (session._player?.buffering ?? false),
            // Buffering still pauses; an error retries like the page's button.
            canToggle: error || session._ready,
            visible: visible,
            bottomInset: routes?.bottomInset ?? 0,
            onOpen: () => _openAudio(session),
            onToggle: () => unawaited(
              error
                  ? session._openChapter(session._index, restoreHistory: true)
                  : session._togglePlayback(),
            ),
            onMore: inReaderMenu
                ? () => unawaited(_showCapsuleMore(context, session))
                : null,
            canMore: !session._switchingVersion && !_readerVoicePickerOpen,
            onClose: () => unawaited(stop(session)),
          );
        } else if (tts != null && !tts.closed) {
          player = AudioFloatingPlayer(
            key: ObjectKey(tts),
            readAloud: true,
            outputStarted: tts.outputStarted,
            inReaderMenu: inReaderMenu,
            monochrome: monochrome,
            keyPrefix: inReaderMenu ? 'reader-menu' : 'audio-floating',
            title: tts.book.title,
            cover: tts.book.coverUrl,
            progress: tts,
            readProgress: () => tts.progress,
            playing: tts.wantPlay,
            loading: tts.loading,
            canToggle: true,
            visible: visible,
            bottomInset: routes?.bottomInset ?? 0,
            onOpen: () => _openTts(tts, onOpenBook: onOpenBook),
            onExpand: () => _expandTts(context, tts),
            onToggle: () => unawaited(tts.toggle()),
            // 播放中给朗读设置（语速等），暂停时给「选择播放引擎」。
            onMore: inReaderMenu
                ? () => unawaited(_showTtsMore(context, tts))
                : null,
            onClose: () => unawaited(stopTts(tts)),
          );
        }
        if (player == null) return const SizedBox.shrink();
        if (!inReaderMenu) return player;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Semantics(
              container: true,
              explicitChildNodes: true,
              label: '听书控制',
              child: player,
            ),
          ),
        );
      },
    );
  }
}
