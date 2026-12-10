part of 'player_page.dart';

/// 播放页的 Android 画中画（PiP）与后台悬浮窗生命周期。
extension _PlayerPageWindowing on _PlayerPageState {
  void _onPictureInPictureChanged() {
    if (PipService.instance.inPictureInPicture.value) {
      _pipEntryPending = false;
      if (_externalPanelOpen) unawaited(Navigator.maybePop(context));
    }
    if (mounted) _setState(() {});
  }

  Future<void> _loadPictureInPictureSupport() async {
    final supported = await PipService.instance.supported();
    if (!mounted || _pipSupported == supported) return;
    _setState(() => _pipSupported = supported);
  }

  /// 是否满足进悬浮窗的条件：开关开 + 正在播 + 播放器就绪。
  bool _canFloat() =>
      !isWindowsDesktop &&
      !_floating &&
      !_externalPanelOpen &&
      !_switchingSeries &&
      !_pipEntryPending &&
      !PipService.instance.inPictureInPicture.value &&
      !PlayerPreferences.pictureInPictureAutoEnter &&
      PlayerPreferences.floatingWindow &&
      _player != null &&
      _playing &&
      _error == null;

  // Install attempt identity synchronously, before allocation or permissions.
  Future<void> _startFloating() {
    final pending = _pendingFloating;
    if (pending != null) return pending.settled.future;
    final player = _player;
    final playerId = player?.playerId;
    if (!_canFloat() ||
        _lastLifecycleState != AppLifecycleState.inactive ||
        player == null ||
        playerId == null) {
      return Future<void>.value();
    }
    final attempt = _FloatingAttempt(player, playerId);
    _pendingFloating = attempt;
    unawaited(_runFloatingStart(attempt));
    return attempt.settled.future;
  }

  bool _currentFloatingStart(_FloatingAttempt attempt) =>
      mounted &&
      identical(_pendingFloating, attempt) &&
      !attempt.retired &&
      identical(_player, attempt.player) &&
      attempt.player.playerId == attempt.playerId &&
      _canFloat() &&
      _lastLifecycleState != AppLifecycleState.resumed &&
      _lastLifecycleState != AppLifecycleState.detached;

  Future<void> _runFloatingStart(_FloatingAttempt attempt) async {
    var accepted = false;
    try {
      final owner = await NativePlayer.allocateFloatingOwner();
      attempt.owner = owner;
      if (!_currentFloatingStart(attempt)) return;
      final allowed = await NativePlayer.canDrawOverlays();
      // A permission result is not authority to start an FGS from hidden/paused.
      if (!allowed ||
          !_currentFloatingStart(attempt) ||
          _lastLifecycleState != AppLifecycleState.inactive) {
        return;
      }
      await NativePlayer.startFloating(
        owner: owner,
        playerId: attempt.playerId,
        title: _seriesTitle.isNotEmpty ? _seriesTitle : widget.title,
        episode: _episodeTitle(),
        playing: _playing,
        hasPrev: _index > 0,
        hasNext: _index + 1 < widget.eps.length,
        positionMs: attempt.player.position.inMilliseconds,
        durationMs: attempt.player.duration.inMilliseconds,
        videoWidth: attempt.player.videoWidth,
        videoHeight: attempt.player.videoHeight,
      );
      if (!_currentFloatingStart(attempt)) return;
      _floatingOwner = owner;
      _pendingFloating = null;
      accepted = true;
      NativePlayer.setFloatingCommandHandler(
        owner: owner,
        onAction: (action) => _handleFloatingRemoteAction(owner, action),
      );
      if (_lastLifecycleState == AppLifecycleState.hidden ||
          _lastLifecycleState == AppLifecycleState.paused) {
        await NativePlayer.showFloating(owner);
        if (!mounted ||
            _floatingOwner != owner ||
            _lastLifecycleState == AppLifecycleState.resumed ||
            _lastLifecycleState == AppLifecycleState.detached) {
          NativePlayer.clearFloatingCommandHandler(owner);
          await NativePlayer.stopFloating(owner);
        }
      }
    } catch (_) {
      // Unsuccessful/late starts compensate their own allocation in finally.
    } finally {
      final pauseOnFailure =
          !accepted &&
          _currentFloatingStart(attempt) &&
          (_lastLifecycleState == AppLifecycleState.hidden ||
              _lastLifecycleState == AppLifecycleState.paused);
      if (pauseOnFailure) {
        try {
          await attempt.player.pause();
        } catch (_) {}
      }
      if (identical(_pendingFloating, attempt)) _pendingFloating = null;
      if (attempt.owner case final int owner when !accepted) {
        await NativePlayer.stopFloating(owner);
      }
      attempt.settled.complete();
    }
  }

  Future<void> _retirePendingFloating() {
    final attempt = _pendingFloating;
    _pendingFloating = null;
    if (attempt == null) return Future<void>.value();
    attempt.retired = true;
    final owner = attempt.owner;
    return owner == null
        ? Future<void>.value()
        : NativePlayer.stopFloating(owner);
  }

  Future<void> _stopFloating() {
    final pending = _retirePendingFloating();
    final owner = _floatingOwner;
    _floatingOwner = null;
    if (owner != null) NativePlayer.clearFloatingCommandHandler(owner);
    return Future.wait<void>([
      pending,
      if (owner != null) NativePlayer.stopFloating(owner),
    ]).then<void>((_) {});
  }

  // Established episode swaps retain the same service/focus owner.
  Future<void> _swapFloatingPlayer(NativePlayer player) async {
    final owner = _floatingOwner;
    final playerId = player.playerId;
    if (owner == null || playerId == null) return;
    try {
      await NativePlayer.swapFloatingPlayer(owner: owner, playerId: playerId);
    } catch (_) {
      if (_floatingOwner == owner) await _stopFloating();
      return;
    }
    if (!mounted || _floatingOwner != owner || !identical(_player, player)) {
      return;
    }
    await NativePlayer.updateFloating(
      owner: owner,
      episode: _episodeTitle(),
      playing: _playing,
      hasPrev: _index > 0,
      hasNext: _index + 1 < widget.eps.length,
      positionMs: player.position.inMilliseconds,
      durationMs: player.duration.inMilliseconds,
    );
  }

  void _handleFloatingRemoteAction(int owner, String action) {
    if (!mounted || _floatingOwner != owner) return;
    final player = _player;
    switch (action) {
      case 'playPause':
        if (player == null) return;
        if (_playing) {
          unawaited(player.pause());
        } else {
          unawaited(player.play());
        }
      case 'prev':
        if (_index > 0) unawaited(_selectEpisode(_index - 1));
      case 'next':
        if (_index + 1 < widget.eps.length) {
          unawaited(_selectEpisode(_index + 1));
        }
      case 'stop':
        if (player != null) unawaited(player.pause());
        unawaited(_stopFloating());
      case 'fullscreen':
        unawaited(_stopFloating());
    }
  }

  Future<void> _enterPictureInPicture() async {
    if (_pipEntryPending || PipService.instance.inPictureInPicture.value) {
      return;
    }
    _pipEntryPending = true;
    final pip = PipService.instance;
    try {
      if (!await pip.supported()) {
        if (mounted) PlayerToast.show(context, '此设备不支持画中画');
        return;
      }
      var player = _player;
      if (player == null || player.videoWidth <= 0 || player.videoHeight <= 0) {
        if (mounted) PlayerToast.show(context, '视频尚未就绪，暂时无法进入小窗');
        return;
      }

      await _stopFloating();
      if (!mounted) return;
      player = _player;
      if (player == null || player.videoWidth <= 0 || player.videoHeight <= 0) {
        PlayerToast.show(context, '视频尚未就绪，暂时无法进入小窗');
        return;
      }
      final dimensions = pipDisplayDimensions(
        player.videoWidth,
        player.videoHeight,
        player.videoRotationCorrection,
      );
      final entered = await pip.enter(
        auto: PlayerPreferences.pictureInPictureAutoEnter,
        width: dimensions.width,
        height: dimensions.height,
        sourceRect: _pictureInPictureSourceRect(),
      );
      if (!entered && mounted) {
        PlayerToast.show(context, '无法进入画中画，请稍后重试');
      }
    } catch (_) {
      if (mounted) PlayerToast.show(context, '无法进入画中画，请稍后重试');
    } finally {
      if (!PipService.instance.inPictureInPicture.value) {
        _pipEntryPending = false;
      }
    }
  }

  void _schedulePictureInPictureUpdate() {
    if (!isAndroidPlatform || _pipSupported != true || _pipUpdateScheduled) {
      return;
    }
    _pipUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pipUpdateScheduled = false;
      if (!mounted) return;
      final player = _player;
      if (player == null || player.videoWidth <= 0 || player.videoHeight <= 0) {
        return;
      }
      final dimensions = pipDisplayDimensions(
        player.videoWidth,
        player.videoHeight,
        player.videoRotationCorrection,
      );
      final auto = PlayerPreferences.pictureInPictureAutoEnter;
      final sourceRect = _pictureInPictureSourceRect();
      final update = (
        width: dimensions.width,
        height: dimensions.height,
        auto: auto,
        sourceRect: sourceRect,
      );
      if (_lastPipUpdate == update) return;
      _lastPipUpdate = update;
      unawaited(
        PipService.instance
            .update(
              auto: update.auto,
              width: update.width,
              height: update.height,
              sourceRect: update.sourceRect,
            )
            .then((ok) {
              if (!ok && _lastPipUpdate == update) _lastPipUpdate = null;
            }),
      );
    });
  }

  Rect? _pictureInPictureSourceRect() {
    final context = _pipVideoRectKey.currentContext;
    if (context == null) return null;
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return null;
    final logicalRect =
        renderObject.localToGlobal(Offset.zero) & renderObject.size;
    final scale = MediaQuery.devicePixelRatioOf(context);
    return Rect.fromLTRB(
      logicalRect.left * scale,
      logicalRect.top * scale,
      logicalRect.right * scale,
      logicalRect.bottom * scale,
    );
  }
}

class _FloatingAttempt {
  _FloatingAttempt(this.player, this.playerId);
  final NativePlayer player;
  final int playerId;
  final Completer<void> settled = Completer<void>();
  int? owner;
  bool retired = false;
}
