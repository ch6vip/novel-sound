import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/desktop_platform.dart' show isAndroidPlatform;
import '../services/music/music_models.dart';
import '../services/music/music_online_controller.dart';
import '../services/music/music_providers.dart';
import '../services/narration_mix.dart';
import '../services/read_aloud_music.dart';
import '../services/read_aloud_online_music.dart';
import '../services/system_tts.dart';
import '../widgets/audio/tts_mix_sheet.dart';
import '../widgets/home/home_design.dart';
import 'audio_read_aloud_background.dart';
import 'audio_read_aloud_music_import.dart';
import 'audio_read_aloud_music_online.dart';
import 'read_aloud_surface.dart';

Future<void> showReadAloudMusic(
  BuildContext context,
  SystemTtsPlayback tts, {
  bool liquid = true,
}) => !tts.supportsMix && tts.supportsNativeMix
    ? showTtsMixSheet(context, tts)
    : showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (context) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: ReadAloudGlassSurface(
            eink: HomePalette.of(context).eink,
            liquid: liquid,
            child: FractionallySizedBox(
              heightFactor: .88,
              child: ReadAloudMusicPanel(tts: tts),
            ),
          ),
        ),
      );

/// Music is an auxiliary layer of the active reading session. Opening this
/// panel and importing a file never start playback on their own.
class ReadAloudMusicPanel extends StatefulWidget {
  const ReadAloudMusicPanel({super.key, required this.tts, this.library});
  final SystemTtsPlayback tts;
  final ReadAloudMusicLibrary? library;

  @override
  State<ReadAloudMusicPanel> createState() => _ReadAloudMusicPanelState();
}

class _ReadAloudMusicPanelState extends State<ReadAloudMusicPanel>
    with WidgetsBindingObserver {
  ReadAloudMusicLibrary get library =>
      widget.library ?? ReadAloudMusicLibrary.instance;
  SystemTtsPlayback get tts => widget.tts;
  NarrationMix get mix => tts.mix;
  bool get localSupported =>
      isAndroidPlatform && tts.supportsMix && !tts.closed;
  bool get supported => tts.supportsMix && !tts.closed;
  bool _busy = false, _readingProgress = false, _libraryTab = true;
  String _search = '';
  String? _message;
  Timer? _timer;
  double? _musicVolume, _effectVolume, _seek;
  final _progressUpdates = ValueNotifier(const ReadAloudMusicProgress());
  ReadAloudMusicProgress get _progress => _progressUpdates.value;
  ReadAloudMusicProgress? _seekTarget;
  final _pageToken = 'music-${DateTime.now().microsecondsSinceEpoch}';
  bool _visible = false;
  int _controlRevision = 0;
  ({String owner, String track, bool sessionActive, int visibility})?
  _controlSelection;
  bool get _controlBusy => _controlSelection != null;
  bool _volumePopup = false;
  int _visibilityRevision = 0;
  Object? _preparedSelection;
  bool _managing = false, _sortByName = false;
  final Set<String> _selected = {};
  Map<String, LocalNarrationTrack> _librarySnapshot = {};
  Future<void> _queueSync = Future<void>.value();
  MusicPlatform _source = MusicPlatform.local;
  final Map<MusicPlatform, MusicOnlineController> _online = {};
  LocalNarrationTrack? _previewTrack;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _librarySnapshot = {for (final track in library.tracks) track.id: track};
    library.addListener(_libraryChanged);
    tts.addListener(_changed);
    unawaited(library.load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncVisibility();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _syncVisibility();

  void _syncVisibility() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final next =
        localSupported &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
        (_volumePopup || ModalRoute.of(context)?.isCurrent != false);
    if (next == _visible) return;
    _visible = next;
    final revision = ++_visibilityRevision;
    if (!next) {
      _timer?.cancel();
      setState(_cancelMusicControl);
    }
    unawaited(() async {
      try {
        await ReadAloudMusicControl.visible(tts.musicOwner, _pageToken, next);
        if (mounted && _visible && revision == _visibilityRevision) {
          _preparedSelection = null;
          await _prepare();
          await _poll();
        }
      } catch (_) {
        if (mounted && next) setState(() => _message = '未能连接配乐控制，请重试。');
      }
    }());
  }

  MusicOnlineController _controller(MusicPlatform platform) =>
      _online.putIfAbsent(
        platform,
        () => MusicOnlineController(
          platform: platform,
          provider: MusicProviders.instance.forPlatform(platform)!,
        ),
      );

  void _selectSource(MusicPlatform source) {
    setState(() {
      _source = source;
      _libraryTab = true;
    });
    if (source != MusicPlatform.local) {
      final controller = _controller(source);
      if (!controller.accountLoaded && !controller.busy) {
        unawaited(controller.refreshAccount());
      }
    }
  }

  String _musicError(Object error) =>
      error is MusicProviderException ? error.message : '在线配乐暂不可用，请检查登录或网络后重试。';

  Future<void> _prepare() async {
    if (!_visible || !localSupported || mix.localTrack == null) return;
    final track = mix.localTrack!;
    final owner = tts.musicOwner;
    final visibility = _visibilityRevision;
    MusicPlaybackSource? source;
    if (track.isOnline) {
      if (!mix.localEnabled) return;
      try {
        source = await ReadAloudOnlineMusic.instance.resolve(track);
      } catch (error) {
        if (_selectionCurrent(owner, track.queueKey, visibility) &&
            mix.localEnabled) {
          setState(() => _message = _musicError(error));
        }
        return;
      }
      if (!_selectionCurrent(owner, track.queueKey, visibility) ||
          !mix.localEnabled) {
        return;
      }
    }
    final selection = (
      track.queueKey,
      source?.url ?? track.source,
      mix.localEnabled,
      mix.musicVolume,
      mix.musicMode,
      tts.wantPlay,
    );
    if (_preparedSelection == selection) return;
    _preparedSelection = selection;
    try {
      await ReadAloudMusicControl.prepare(
        owner,
        _pageToken,
        mix,
        sessionActive: tts.wantPlay,
        source: source,
      );
    } catch (_) {
      if (_preparedSelection == selection) _preparedSelection = null;
      rethrow;
    }
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (_controlSelection != null &&
          !_musicControlCurrent(_controlRevision)) {
        _cancelMusicControl();
      }
    });
    _syncVisibility();
    if (_visible) unawaited(_command(_prepare, reportError: false));
  }

  void _libraryChanged() {
    if (!mounted) return;
    final current = {for (final track in library.tracks) track.id: track};
    final removed = _librarySnapshot.keys
        .where((id) => !current.containsKey(id))
        .toSet();
    _librarySnapshot = current;
    _selected.removeWhere((id) => !current.containsKey(id));
    _changed();
    _queueSync = _queueSync
        .then((_) async {
          if (!mounted || !supported) return;
          final previous = mix.localQueue;
          final queue = [
            for (final track in previous)
              if (track.isOnline)
                track
              else if (!removed.contains(track.id))
                current[track.id] ?? track,
          ];
          if (queue.length == previous.length &&
              List.generate(
                queue.length,
                (i) => identical(queue[i], previous[i]),
              ).every((same) => same)) {
            return;
          }
          final selected = queue.indexWhere(
            (track) => track.queueKey == mix.localTrack?.queueKey,
          );
          await _apply(
            mix.copyWith(
              localQueue: queue,
              localIndex: selected >= 0
                  ? selected
                  : mix.localIndex.clamp(
                      0,
                      queue.isEmpty ? 0 : queue.length - 1,
                    ),
              localEnabled: queue.isNotEmpty && mix.localEnabled,
            ),
          );
        })
        .catchError((Object _) {
          if (mounted) setState(() => _message = '曲库已保存，当前队列同步失败，请重新选曲。');
        });
  }

  @override
  void dispose() {
    _cancelMusicControl();
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (isAndroidPlatform) {
      unawaited(
        ReadAloudMusicControl.visible(
          tts.musicOwner,
          _pageToken,
          false,
        ).catchError((Object _) {}),
      );
    }
    library.removeListener(_libraryChanged);
    tts.removeListener(_changed);
    for (final controller in _online.values) {
      controller.dispose();
    }
    _progressUpdates.dispose();
    super.dispose();
  }

  Future<void> _poll() async {
    if (_readingProgress || !mounted || !localSupported || !_visible) return;
    _timer?.cancel();
    _readingProgress = true;
    try {
      final next = await ReadAloudMusicProgress.read(owner: tts.musicOwner);
      if (mounted && _visible) {
        _progressUpdates.value = next;
        if (next.playing ||
            next.loading ||
            next.preview?.playing == true ||
            next.preview?.loading == true) {
          _timer = Timer(
            const Duration(milliseconds: 250),
            () => unawaited(_poll()),
          );
        }
      }
    } catch (_) {
      // The playback error is exposed by the session. A failed optional
      // progress query must not interrupt reading or reset the queue.
    } finally {
      _readingProgress = false;
    }
  }

  Future<void> _command(
    Future<void> Function() operation, {
    bool reportError = true,
  }) async {
    if (!mounted || !localSupported || !_visible) return;
    try {
      await operation();
      await _poll();
    } catch (error) {
      if (mounted && reportError) {
        setState(
          () => _message = error is MusicProviderException
              ? error.message
              : '配乐操作失败，请检查音频文件及音频焦点后重试。',
        );
      }
    }
  }

  bool _selectionCurrent(String owner, String track, int visibility) =>
      mounted &&
      _visible &&
      localSupported &&
      visibility == _visibilityRevision &&
      owner == tts.musicOwner &&
      track == mix.localTrack?.queueKey;

  bool _musicControlCurrent(int revision) {
    final selection = _controlSelection;
    return selection != null &&
        revision == _controlRevision &&
        _selectionCurrent(
          selection.owner,
          selection.track,
          selection.visibility,
        ) &&
        mix.localEnabled &&
        selection.sessionActive == tts.wantPlay;
  }

  void _cancelMusicControl() {
    // A completed URL request must never resume an invalidated user action.
    ++_controlRevision;
    _controlSelection = null;
  }

  Future<void> _toggleMusic() async {
    if (_controlBusy || mix.localTrack == null) return;
    final track = mix.localTrack!;
    final owner = tts.musicOwner;
    final sessionActive = tts.wantPlay;
    final revision = ++_controlRevision;
    setState(() {
      _controlSelection = (
        owner: owner,
        track: track.queueKey,
        sessionActive: sessionActive,
        visibility: _visibilityRevision,
      );
    });
    await _command(() async {
      try {
        if (_progress.trackId == track.nativeTrackId &&
            _progress.owner == owner &&
            (_progress.playing || _progress.loading) &&
            !_progress.manualPaused) {
          await ReadAloudMusicControl.pause(owner);
        } else {
          if (!mix.localEnabled) {
            await _apply(mix.copyWith(localEnabled: true, score: Score.off));
          }
          if (!_musicControlCurrent(revision)) return;
          MusicPlaybackSource? source;
          if (track.isOnline) {
            source = await ReadAloudOnlineMusic.instance.resolve(track);
          }
          if (!_musicControlCurrent(revision)) return;
          await ReadAloudMusicControl.play(
            owner,
            _pageToken,
            mix,
            sessionActive: sessionActive,
            source: source,
          );
        }
      } catch (_) {
        if (_musicControlCurrent(revision)) rethrow;
      }
    });
    if (mounted && revision == _controlRevision) {
      setState(() => _controlSelection = null);
    }
  }

  Future<bool> _apply(NarrationMix next) async {
    if (!supported) return false;
    setState(() => _message = null);
    try {
      await tts.setMix(next);
    } catch (_) {
      if (mounted) setState(() => _message = '本书配乐设置保存失败，请重试。');
      return false;
    }
    await _command(_prepare);
    return true;
  }

  Future<void> _import() async {
    if (_busy || !localSupported) return;
    setState(() => _busy = true);
    try {
      final files = await openFiles(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: '音频',
            extensions: ReadAloudMusicLibrary.extensions,
            mimeTypes: ['audio/*'],
          ),
        ],
      );
      var count = 0;
      for (final file in files) {
        await library.importFile(file);
        count++;
      }
      if (mounted && count > 0) {
        setState(() => _message = '已导入 $count 个音频，可在曲库中加入队列。');
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (_) {
      if (mounted) setState(() => _message = '导入未完成，请检查文件后重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openDirectory() async {
    final navigator = Navigator.of(context);
    final themes = InheritedTheme.capture(from: context, to: navigator.context);
    final importPage = ReadAloudMusicImportPage(
      library: library,
      owner: tts.musicOwner,
    );
    await navigator.push<void>(
      MaterialPageRoute(builder: (_) => themes.wrap(importPage)),
    );
    if (mounted) {
      _preparedSelection = null;
      _syncVisibility();
    }
  }

  Future<void> _edit(LocalNarrationTrack track) async {
    final title = TextEditingController(text: track.title),
        artist = TextEditingController(text: track.artist),
        album = TextEditingController(text: track.album);
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => ReadAloudDialog(
        title: const Text('编辑曲目信息'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('仅修改应用中的信息，原音频标签保持不变。'),
            const SizedBox(height: 16),
            TextField(
              controller: title,
              decoration: const InputDecoration(labelText: '歌曲名称'),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: artist,
              decoration: const InputDecoration(labelText: '歌手'),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: album,
              decoration: const InputDecoration(labelText: '专辑'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (saved == true) {
      try {
        await library.updateDetails(
          track.id,
          title: title.text,
          artist: artist.text,
          album: album.text,
        );
      } on FormatException catch (error) {
        if (mounted) setState(() => _message = error.message);
      } catch (_) {
        if (mounted) setState(() => _message = '信息保存失败，请重试。');
      }
    }
    title.dispose();
    artist.dispose();
    album.dispose();
  }

  Future<void> _relocate(LocalNarrationTrack track) async {
    setState(() => _busy = true);
    try {
      final sources = await library.sources.pickFiles();
      if (sources.isNotEmpty) {
        await library.relocate(track.id, sources.first);
        if (mounted) setState(() => _message = '已重新定位，原队列和曲目编号保留。');
      }
    } catch (_) {
      if (mounted) setState(() => _message = '定位未完成，请选择原来的同一音频并授予读取权限。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<LocalNarrationTrack> get _visibleTracks {
    final query = _search.trim().toLowerCase();
    final tracks = library.tracks
        .where(
          (track) => '${track.title} ${track.artist} ${track.album}'
              .toLowerCase()
              .contains(query),
        )
        .toList();
    if (_sortByName) {
      tracks.sort(
        (left, right) =>
            left.title.toLowerCase().compareTo(right.title.toLowerCase()),
      );
    } else {
      return tracks.reversed.toList();
    }
    return tracks;
  }

  Future<void> _manage(String action) async {
    final tracks = library.tracks
        .where((track) => _selected.contains(track.id))
        .toList();
    if (tracks.isEmpty) return;
    if (action == 'remove') {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => ReadAloudDialog(
          title: Text('从曲库移除 ${tracks.length} 首？'),
          content: const Text('同步从各书队列移除这些曲目，只清理应用条目及应用拥有的副本。外部原文件会保留。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('移除'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
      setState(() => _busy = true);
      try {
        await library.removeMany(tracks.map((track) => track.id).toSet());
      } catch (_) {
        if (mounted) setState(() => _message = '移除未完成，请重试。');
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    final queue = action == 'replace'
        ? tracks
        : [
            ...mix.localQueue,
            ...tracks.where(
              (track) => !mix.localQueue.any(
                (current) => current.queueKey == track.queueKey,
              ),
            ),
          ];
    await _apply(
      mix.copyWith(
        localQueue: queue,
        localIndex: action == 'replace' ? 0 : mix.localIndex,
        localEnabled: action == 'replace' ? true : mix.localEnabled,
        score: action == 'replace' ? Score.off : null,
      ),
    );
  }

  Future<bool> _addOnlineBatch(List<MusicTrack> tracks) async {
    if (!localSupported || tracks.isEmpty) return false;
    final queue = [...mix.localQueue];
    final keys = queue.map((t) => t.queueKey).toSet();
    for (final track in tracks) {
      final item = LocalNarrationTrack.fromMusicTrack(track);
      if (keys.add(item.queueKey)) queue.add(item);
    }
    final count = queue.length - mix.localQueue.length;
    if (count != 0 && !await _apply(mix.copyWith(localQueue: queue))) {
      return false;
    }
    if (mounted) {
      setState(() => _message = count == 0 ? '所选歌曲已在队列中' : '已加入播放队列 $count 首');
    }
    return true;
  }

  Future<void> _add(LocalNarrationTrack track, {bool choose = false}) async {
    final queue = [...mix.localQueue];
    var index = queue.indexWhere((t) => t.queueKey == track.queueKey);
    if (index < 0) {
      queue.add(track);
      index = queue.length - 1;
    }
    await _apply(
      mix.copyWith(
        localQueue: queue,
        localIndex: choose ? index : mix.localIndex,
        localEnabled: choose ? true : mix.localEnabled,
      ),
    );
  }

  Future<void> _removeFromQueue(int index) async {
    final selected = mix.localTrack?.queueKey;
    final queue = [...mix.localQueue]..removeAt(index);
    final previous = queue.indexWhere((t) => t.queueKey == selected);
    await _apply(
      mix.copyWith(
        localQueue: queue,
        localIndex: previous >= 0
            ? previous
            : index.clamp(0, queue.length - 1 < 0 ? 0 : queue.length - 1),
        localEnabled: queue.isNotEmpty && mix.localEnabled,
        score: queue.isEmpty && mix.localEnabled ? Score.off : null,
      ),
    );
  }

  Future<void> _move(int index, int delta) async {
    final next = index + delta;
    if (next < 0 || next >= mix.localQueue.length) return;
    final selected = mix.localTrack?.queueKey;
    final queue = [...mix.localQueue];
    final item = queue.removeAt(index);
    queue.insert(next, item);
    await _apply(
      mix.copyWith(
        localQueue: queue,
        localIndex: queue.indexWhere((t) => t.queueKey == selected),
      ),
    );
  }

  Future<void> _delete(LocalNarrationTrack track) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ReadAloudDialog(
        title: const Text('从曲库删除音频？'),
        content: Text('将移除「${track.title}」的应用条目及应用拥有的副本，并同步移出各书队列。外部原文件会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final index = mix.localQueue.indexWhere(
        (t) => t.queueKey == track.queueKey,
      );
      if (index >= 0) await _removeFromQueue(index);
      await library.remove(track.id);
    } catch (_) {
      if (mounted) setState(() => _message = '删除未完成，请重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _time(Duration duration) =>
      '${duration.inMinutes}:${(duration.inSeconds % 60).toString().padLeft(2, '0')}';

  Widget _volume(String title, bool music) {
    final colors = Theme.of(context).colorScheme;
    final value = music
        ? (_musicVolume ?? mix.musicVolume)
        : (_effectVolume ?? mix.effectVolume);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
            ),
            Text(
              '${(value * 100).round()}%',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ],
        ),
        Slider(
          key: ValueKey(
            'read-aloud-music-${music ? 'music' : 'effect'}-volume',
          ),
          value: value.clamp(0, .6),
          max: .6,
          divisions: 30,
          semanticFormatterCallback: (v) => '$title ${(v * 100).round()}%',
          onChanged: !supported
              ? null
              : (v) => setState(() {
                  if (music) {
                    _musicVolume = v;
                  } else {
                    _effectVolume = v;
                  }
                }),
          onChangeEnd: !supported
              ? null
              : (v) async {
                  await _apply(
                    music
                        ? mix.copyWith(musicVolume: v)
                        : mix.copyWith(effectVolume: v),
                  );
                  if (mounted) {
                    setState(() {
                      if (music) {
                        _musicVolume = null;
                      } else {
                        _effectVolume = null;
                      }
                    });
                  }
                },
        ),
      ],
    );
  }

  Widget _settings() {
    final colors = Theme.of(context).colorScheme;
    final track = mix.localTrack;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile.adaptive(
          key: const ValueKey('read-aloud-music-enabled'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(
            track?.isOnline == true ? '在线背景音乐' : '本地背景音乐',
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            track?.title ?? '从曲库选曲后启用',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
          ),
          value: mix.localEnabled && track != null,
          onChanged: !localSupported || track == null
              ? null
              : (v) => _apply(
                  mix.copyWith(localEnabled: v, score: v ? Score.off : null),
                ),
        ),
        ReadAloudSegments<NarrationMusicMode>(
          value: mix.musicMode,
          items: {
            for (final mode in NarrationMusicMode.values) mode: mode.label,
          },
          keyFor: (mode) => ValueKey('read-aloud-music-mode-${mode.name}'),
          onChanged: !localSupported
              ? null
              : (mode) => _apply(mix.copyWith(musicMode: mode)),
        ),
      ],
    );
  }

  Future<void> _showVolume() async {
    var volume = mix.musicVolume;
    _volumePopup = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, set) => ReadAloudDialog(
            title: const Text('配乐音量'),
            content: SizedBox(
              width: 280,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${(volume * 100).round()}%',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Slider(
                    key: const ValueKey('read-aloud-music-music-volume'),
                    value: volume.clamp(0, .6),
                    max: .6,
                    divisions: 30,
                    semanticFormatterCallback: (v) =>
                        '配乐音量 ${(v * 100).round()}%',
                    onChanged: (v) => set(() => volume = v),
                    onChangeEnd: (v) => _apply(mix.copyWith(musicVolume: v)),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('完成'),
              ),
            ],
          ),
        ),
      );
    } finally {
      _volumePopup = false;
      if (mounted) _syncVisibility();
    }
  }

  Widget _current() {
    final colors = Theme.of(context).colorScheme;
    final track = mix.localTrack;
    final same =
        _progress.trackId == track?.nativeTrackId &&
        _progress.owner == tts.musicOwner;
    final duration = same ? _progress.duration.inMilliseconds.toDouble() : 0.0;
    final position =
        _seek ?? (same ? _progress.position.inMilliseconds.toDouble() : 0.0);
    final canSeek =
        same && _progress.seekable && duration > 0 && localSupported;
    final active =
        same &&
        (_progress.playing || _progress.loading) &&
        !_progress.manualPaused;
    final status = !mix.localEnabled
        ? '配乐已关闭'
        : same && _progress.manualPaused
        ? '已单独暂停'
        : same && _progress.loading
        ? '正在加载'
        : same && _progress.playing
        ? (_progress.temporary ? '手动播放中' : '配乐播放中')
        : tts.wantPlay
        ? '等待正文出声'
        : '配乐已暂停';
    return DecoratedBox(
      key: const ValueKey('read-aloud-music-footer'),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        border: Border(top: BorderSide(color: colors.outline)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Semantics(
                  label: '查看播放队列',
                  button: true,
                  child: InkWell(
                    onTap: () => setState(() => _libraryTab = false),
                    borderRadius: BorderRadius.circular(20),
                    child: SizedBox(
                      width: 42,
                      height: 42,
                      child: Icon(
                        LucideIcons.list_music,
                        size: 20,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track?.title ?? '尚未选择配乐',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: colors.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        status,
                        key: const ValueKey('read-aloud-music-status'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: const ValueKey('read-aloud-music-previous'),
                  tooltip: '上一首',
                  iconSize: 22,
                  constraints: const BoxConstraints.tightFor(
                    width: 44,
                    height: 44,
                  ),
                  onPressed: !localSupported || track == null
                      ? null
                      : () => _apply(mix.nextLocalTrack(previous: true)),
                  icon: const Icon(Icons.skip_previous),
                ),
                IconButton(
                  key: const ValueKey('read-aloud-music-play-pause'),
                  tooltip: active ? '单独暂停配乐' : '播放或继续配乐',
                  iconSize: 22,
                  style: IconButton.styleFrom(
                    foregroundColor: colors.onSurface,
                    backgroundColor: colors.surfaceContainerHighest,
                    shape: const CircleBorder(),
                  ),
                  constraints: const BoxConstraints.tightFor(
                    width: 44,
                    height: 44,
                  ),
                  onPressed: !localSupported || track == null || _controlBusy
                      ? null
                      : _toggleMusic,
                  icon: Icon(active ? Icons.pause : Icons.play_arrow),
                ),
                IconButton(
                  key: const ValueKey('read-aloud-music-next'),
                  tooltip: '下一首',
                  iconSize: 22,
                  constraints: const BoxConstraints.tightFor(
                    width: 44,
                    height: 44,
                  ),
                  onPressed: !localSupported || track == null
                      ? null
                      : () => _apply(mix.nextLocalTrack()),
                  icon: const Icon(Icons.skip_next),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Slider(
                        key: const ValueKey('read-aloud-music-progress'),
                        semanticFormatterCallback: (v) =>
                            '配乐进度 ${_time(Duration(milliseconds: v.round()))}，'
                            '总时长 ${_time(Duration(milliseconds: duration.round()))}',
                        min: 0,
                        max: duration > 0 ? duration : 1,
                        value: position.clamp(0, duration > 0 ? duration : 1),
                        onChangeStart: !canSeek
                            ? null
                            : (_) => _seekTarget = _progress,
                        onChanged: !canSeek
                            ? null
                            : (v) => setState(() => _seek = v),
                        onChangeEnd: !canSeek
                            ? null
                            : (v) async {
                                final target = _seekTarget;
                                if (target?.trackId == null ||
                                    target?.owner == null) {
                                  return;
                                }
                                await _command(
                                  () => ReadAloudMusicProgress.seek(
                                    target!.trackId!,
                                    Duration(milliseconds: v.round()),
                                    owner: target.owner,
                                    revision: target.revision,
                                  ),
                                );
                                if (mounted) {
                                  setState(() {
                                    _seek = null;
                                    _seekTarget = null;
                                  });
                                }
                              },
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: Text(
                                _time(Duration(milliseconds: position.round())),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Flexible(
                              child: Text(
                                _time(Duration(milliseconds: duration.round())),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: const ValueKey('read-aloud-music-volume-popup'),
                  tooltip: '配乐音量',
                  onPressed: !supported ? null : _showVolume,
                  icon: const Icon(LucideIcons.volume_2, size: 20),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _togglePreview(LocalNarrationTrack track) async {
    if (!localSupported) return;
    if (_controlBusy) setState(_cancelMusicControl);
    await _command(() async {
      MusicPlaybackSource? source;
      if (track.isOnline) {
        source = await ReadAloudOnlineMusic.instance.resolve(
          track,
          preview: true,
        );
      }
      _previewTrack = track;
      await ReadAloudMusicControl.preview(
        tts.musicOwner,
        _pageToken,
        track,
        source: source,
      );
    });
  }

  LocalNarrationTrack? _findTrack(String? nativeId) {
    if (nativeId == null) return null;
    final candidates = <LocalNarrationTrack>[
      ?_previewTrack,
      ...library.tracks,
      ...mix.localQueue,
    ];
    for (final track in candidates) {
      if (track.nativeTrackId == nativeId) return track;
    }
    return null;
  }

  Future<void> _addToPlaylist(MusicTrack track) async {
    final controller = _controller(_source);
    if (!controller.loggedIn) {
      if (mounted) {
        setState(() => _message = '请先登录${controller.platform.label}后再添加歌单。');
      }
      return;
    }
    if (controller.playlists.isEmpty) {
      await controller.loadPlaylists();
    }
    if (!mounted) return;
    final editable = controller.playlists
        .where((playlist) => playlist.editable)
        .toList();
    final selected = await showDialog<MusicPlaylist>(
      context: context,
      builder: (context) => ReadAloudDialog(
        scrollable: false,
        title: const Text('加入歌单'),
        content: SizedBox(
          width: 320,
          child: editable.isEmpty
              ? const Text('没有可编辑的歌单，请先在“歌单”中新建歌单。')
              : SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final playlist in editable)
                        ListTile(
                          key: ValueKey('music-add-target-${playlist.key}'),
                          contentPadding: EdgeInsets.zero,
                          leading: _onlineCover(playlist.coverUrl),
                          title: Text(
                            playlist.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text('${playlist.trackCount} 首'),
                          onTap: () => Navigator.pop(context, playlist),
                        ),
                    ],
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    final ok = await controller.addToPlaylist(selected, [track]);
    if (mounted) {
      setState(
        () => _message = ok
            ? '已添加到「${selected.title}」。'
            : controller.errorText.isNotEmpty
            ? controller.errorText
            : '添加未完成，请重试。',
      );
    }
  }

  Widget _onlineCover(String url) {
    final placeholder = SizedBox(
      width: 40,
      height: 40,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
        ),
        child: const Icon(LucideIcons.audio_lines, size: 20),
      ),
    );
    if (url.isEmpty) return placeholder;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.network(
        url,
        width: 40,
        height: 40,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }

  Future<void> _openOnlineLogin() async {
    final controller = _controller(_source);
    if (!localSupported) {
      setState(() => _message = '在线配乐暂支持 Android 播放。');
      return;
    }
    final result = await showReadAloudMusicLoginDialog(context, controller);
    if (!mounted) return;
    if (result == true) {
      await controller.refreshAccount();
      if (mounted) {
        setState(() => _message = '已登录${controller.platform.label}。');
      }
    }
  }

  Future<void> _openOnlineAccount() async {
    final controller = _controller(_source);
    await showReadAloudMusicAccountDialog(context, controller);
  }

  Widget _previewBar() {
    final colors = Theme.of(context).colorScheme;
    final preview = _progress.preview;
    if (preview?.trackId == null) return const SizedBox.shrink();
    final track = _findTrack(preview!.trackId);
    return Material(
      color: colors.surfaceContainerLow,
      child: Padding(
        key: const ValueKey('read-aloud-music-preview-bar'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Icon(
              LucideIcons.headphones,
              size: 18,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '试听 ${track?.title ?? ''}  ${_time(preview.position)}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
            ),
            IconButton(
              tooltip: preview.playing
                  ? '暂停试听'
                  : preview.loading
                  ? '停止加载试听'
                  : '继续试听',
              onPressed: track == null ? null : () => _togglePreview(track),
              icon: Icon(preview.playing ? Icons.pause : Icons.play_arrow),
            ),
            IconButton(
              key: const ValueKey('read-aloud-music-preview-close'),
              tooltip: '关闭试听',
              onPressed: () => _command(
                () => ReadAloudMusicControl.stopPreview(tts.musicOwner),
              ),
              icon: const Icon(LucideIcons.x, size: 18),
            ),
          ],
        ),
      ),
    );
  }

  Widget _queue() {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (mix.localQueue.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text('队列为空，请从曲库加入音频。'),
          ),
        for (var i = 0; i < mix.localQueue.length; i++)
          ListTile(
            key: ValueKey(
              'read-aloud-music-queue-${mix.localQueue[i].queueKey}',
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 2,
            ),
            horizontalTitleGap: 12,
            minLeadingWidth: 24,
            selected: mix.localTrack?.queueKey == mix.localQueue[i].queueKey,
            selectedTileColor: colors.surfaceContainerHigh,
            selectedColor: colors.onSurface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            title: Text(
              mix.localQueue[i].title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            subtitle: Wrap(
              children: [
                TextButton(
                  onPressed: !localSupported || i == 0
                      ? null
                      : () => _move(i, -1),
                  child: const Text('上移'),
                ),
                TextButton(
                  onPressed: !localSupported || i + 1 == mix.localQueue.length
                      ? null
                      : () => _move(i, 1),
                  child: const Text('下移'),
                ),
                TextButton(
                  onPressed: !localSupported ? null : () => _removeFromQueue(i),
                  child: const Text('移出队列'),
                ),
              ],
            ),
            leading: Icon(
              mix.localTrack?.queueKey == mix.localQueue[i].queueKey
                  ? Icons.music_note
                  : Icons.queue_music,
              size: 22,
              color: mix.localTrack?.queueKey == mix.localQueue[i].queueKey
                  ? colors.primary
                  : colors.onSurfaceVariant,
            ),
            onTap: !localSupported
                ? null
                : () => _apply(
                    mix.copyWith(
                      localIndex: i,
                      localEnabled: true,
                      score: Score.off,
                    ),
                  ),
          ),
      ],
    );
  }

  Widget _library() {
    final colors = Theme.of(context).colorScheme;
    final query = _search.trim().toLowerCase();
    final tracks = _visibleTracks;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('read-aloud-music-search'),
          decoration: const InputDecoration(
            hintText: '搜索本地曲库',
            prefixIcon: Icon(LucideIcons.search, size: 18),
          ),
          onChanged: (v) => setState(() => _search = v),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '本地音乐 ${library.tracks.length} 首',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
            TextButton(
              onPressed: !localSupported || _busy
                  ? null
                  : () => setState(() => _managing = !_managing),
              child: Text(_managing ? '完成管理' : '批量管理'),
            ),
            PopupMenuButton<bool>(
              tooltip: '曲库排序',
              icon: const Icon(LucideIcons.arrow_up_down, size: 18),
              onSelected: (value) => setState(() => _sortByName = value),
              itemBuilder: (_) => [
                CheckedPopupMenuItem(
                  value: false,
                  checked: !_sortByName,
                  child: const Text('最近添加'),
                ),
                CheckedPopupMenuItem(
                  value: true,
                  checked: _sortByName,
                  child: const Text('歌曲名称'),
                ),
              ],
            ),
          ],
        ),
        if (tracks.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(query.isEmpty ? '导入你拥有或获授权使用的本地音频。' : '没有找到匹配的音频。'),
          ),
        for (final track in tracks)
          ListTile(
            key: ValueKey('read-aloud-music-library-${track.id}'),
            contentPadding: const EdgeInsets.symmetric(vertical: 4),
            horizontalTitleGap: 10,
            minLeadingWidth: 36,
            leading: !_managing
                ? _onlineCover('')
                : Checkbox(
                    semanticLabel: track.title,
                    value: _selected.contains(track.id),
                    onChanged: _busy
                        ? null
                        : (_) => setState(() {
                            if (!_selected.remove(track.id)) {
                              _selected.add(track.id);
                            }
                          }),
                  ),
            title: Text(
              track.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                color: colors.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
            trailing: PopupMenuButton<String>(
              tooltip: '曲目管理',
              icon: const Icon(LucideIcons.ellipsis, size: 20),
              enabled: localSupported && !_busy,
              onSelected: (action) {
                if (action == 'edit') unawaited(_edit(track));
                if (action == 'locate') unawaited(_relocate(track));
                if (action == 'remove') unawaited(_delete(track));
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'edit', child: Text('编辑信息')),
                const PopupMenuItem(value: 'locate', child: Text('重新定位')),
                const PopupMenuItem(value: 'remove', child: Text('从曲库移除')),
              ],
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  [
                    if (track.artist.isNotEmpty) track.artist,
                    if (track.album.isNotEmpty) track.album,
                    track.reference == null ? '应用副本' : '外部文件引用',
                    track.durationMs == null
                        ? '时长未知'
                        : _time(Duration(milliseconds: track.durationMs!)),
                  ].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                Wrap(
                  children: [
                    TextButton.icon(
                      key: ValueKey('read-aloud-music-preview-${track.id}'),
                      onPressed: !localSupported || _busy
                          ? null
                          : () => _togglePreview(track),
                      icon: ValueListenableBuilder<ReadAloudMusicProgress>(
                        valueListenable: _progressUpdates,
                        builder: (context, progress, _) => Icon(
                          progress.preview?.trackId == track.nativeTrackId &&
                                  progress.preview?.playing == true
                              ? Icons.pause
                              : Icons.play_arrow,
                          size: 18,
                        ),
                      ),
                      label: const Text('试听'),
                    ),
                    TextButton(
                      onPressed: !localSupported || _busy
                          ? null
                          : () => _add(track, choose: true),
                      child: const Text('选为配乐'),
                    ),
                    TextButton(
                      onPressed: !localSupported || _busy
                          ? null
                          : () => _add(track),
                      child: const Text('加入队列'),
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _managementBar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    child: Wrap(
      spacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('已选 ${_selected.length}', style: const TextStyle(fontSize: 12)),
        IconButton(
          tooltip: '全选当前结果',
          onPressed: _busy
              ? null
              : () => setState(
                  () =>
                      _selected.addAll(_visibleTracks.map((track) => track.id)),
                ),
          icon: const Icon(LucideIcons.list_checks, size: 20),
        ),
        IconButton(
          tooltip: '反选当前结果',
          onPressed: _busy
              ? null
              : () => setState(() {
                  for (final track in _visibleTracks) {
                    if (!_selected.remove(track.id)) _selected.add(track.id);
                  }
                }),
          icon: const Icon(LucideIcons.shuffle, size: 20),
        ),
        PopupMenuButton<String>(
          tooltip: '批量操作',
          icon: const Icon(LucideIcons.ellipsis, size: 20),
          enabled: !_busy && _selected.isNotEmpty,
          onSelected: (value) => unawaited(_manage(value)),
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'add', child: Text('加入播放队列')),
            const PopupMenuItem(value: 'replace', child: Text('替换播放队列')),
            const PopupMenuItem(value: 'remove', child: Text('从曲库移除')),
          ],
        ),
      ],
    ),
  );

  Widget _sectionTitle(String title, IconData icon) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Icon(icon, size: 17, color: colors.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 13,
                color: colors.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, bounds) => Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                key: const ValueKey('read-aloud-music-panel'),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '背景音乐与音效',
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w600,
                              color: colors.onSurface,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '关闭',
                          onPressed: () => Navigator.maybePop(context),
                          style: IconButton.styleFrom(
                            backgroundColor: colors.surfaceContainerHigh,
                          ),
                          icon: const Icon(LucideIcons.x, size: 20),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 8),
                      child: Text(
                        '配乐随朗读播放和暂停，按书保存。分钟定时结束前 30 秒渐弱。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (!localSupported)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          tts.closed
                              ? '朗读会话已结束。'
                              : supported
                              ? '此平台可用内置配乐和环境音，本地曲库播放暂支持 Android。'
                              : '此平台暂不支持背景声音输出。',
                        ),
                      ),
                    _settings(),
                    const Divider(height: 20),
                    ReadAloudSegments<MusicPlatform?>(
                      value: _libraryTab ? _source : null,
                      items: {
                        MusicPlatform.local: '本地曲库',
                        MusicPlatform.netease: '网易云',
                        MusicPlatform.qq: 'QQ 音乐',
                        null: '播放队列 ${mix.localQueue.length}',
                      },
                      onChanged: (source) {
                        if (source == null) {
                          setState(() => _libraryTab = false);
                        } else {
                          _selectSource(source);
                        }
                      },
                    ),
                    if (_libraryTab && _source == MusicPlatform.local)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 2,
                          children: [
                            TextButton.icon(
                              key: const ValueKey('read-aloud-music-import'),
                              onPressed: !localSupported || _busy
                                  ? null
                                  : _import,
                              icon: const Icon(LucideIcons.files, size: 17),
                              label: Text(_busy ? '正在处理' : '导入文件副本'),
                            ),
                            TextButton.icon(
                              key: const ValueKey(
                                'read-aloud-music-add-directory',
                              ),
                              onPressed: !localSupported || _busy
                                  ? null
                                  : _openDirectory,
                              icon: const Icon(
                                LucideIcons.folder_plus,
                                size: 17,
                              ),
                              label: const Text('添加本地音乐'),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 10),
                    if (!_libraryTab)
                      _queue()
                    else if (_source == MusicPlatform.local)
                      _library()
                    else
                      ReadAloudOnlinePanel(
                        controller: _controller(_source),
                        progress: _progressUpdates,
                        enabled: localSupported,
                        onPreview: _togglePreview,
                        onQueueBatch: _addOnlineBatch,
                        onQueue: (track, choose) => _add(
                          LocalNarrationTrack.fromMusicTrack(track),
                          choose: choose,
                        ),
                        onAddToPlaylist: _addToPlaylist,
                        onLogin: _openOnlineLogin,
                        onAccount: _openOnlineAccount,
                      ),
                    if (library.loadWarning != null) Text(library.loadWarning!),
                    const Divider(height: 20),
                    _sectionTitle('内置背景音乐', LucideIcons.audio_lines),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final score in Score.values)
                          ChoiceChip(
                            key: ValueKey(
                              'read-aloud-music-score-${score.name}',
                            ),
                            label: Text(score.label),
                            selected: !mix.localEnabled && mix.score == score,
                            onSelected: !supported
                                ? null
                                : (_) => _apply(mix.copyWith(score: score)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _sectionTitle('环境音效', LucideIcons.headphones),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final effect in Ambience.values)
                          ChoiceChip(
                            key: ValueKey(
                              'read-aloud-music-ambience-${effect.name}',
                            ),
                            label: Text(effect.label),
                            selected: mix.effect == effect,
                            onSelected: !supported
                                ? null
                                : (_) => _apply(mix.copyWith(effect: effect)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _volume('环境音效音量', false),
                    if (_message != null)
                      Text(
                        _message!,
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    if (tts.mixError != null)
                      Text(
                        tts.mixError!,
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    TextButton.icon(
                      key: const ValueKey('read-aloud-music-ai'),
                      onPressed: !supported
                          ? null
                          : () => showTtsMixSheet(context, tts),
                      icon: const Icon(LucideIcons.sparkles, size: 17),
                      label: const Text('AI 匹配当前场景'),
                    ),
                  ],
                ),
              ),
            ),
            // Keep the library reachable with an IME, a preview and large text.
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: bounds.maxHeight * .55),
              child: SingleChildScrollView(
                primary: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_managing &&
                        _libraryTab &&
                        _source == MusicPlatform.local)
                      _managementBar(),
                    ValueListenableBuilder<ReadAloudMusicProgress>(
                      valueListenable: _progressUpdates,
                      builder: (context, progress, _) => Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (progress.previewError != null)
                            Text(progress.previewError!),
                          _previewBar(),
                          _current(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
