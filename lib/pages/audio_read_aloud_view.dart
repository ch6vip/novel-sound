import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/rendering.dart'
    show ScrollDirection, RenderParagraph, RenderBox;
import 'package:flutter/services.dart'
    show
        SystemUiOverlayStyle,
        MethodChannel,
        MissingPluginException,
        PlatformException;
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import 'audio_read_aloud_art.dart';
import 'audio_read_aloud_background.dart';
import 'audio_read_aloud_cache.dart';
import 'audio_read_aloud_controls.dart';
import 'audio_read_aloud_more.dart';
import 'audio_read_aloud_storyboard.dart';
import 'read_aloud_roles.dart';
import 'read_aloud_character_art.dart';
import 'read_aloud_engine_manager.dart';
import 'read_aloud_player_panel.dart';
import 'read_aloud_dialogue_text.dart';
import 'read_aloud_caption.dart';
import 'read_aloud_color_picker.dart';
import '../services/read_aloud_character_art.dart';
import '../services/read_aloud_dialogue_layout.dart';
import '../services/read_aloud_storyboard.dart' show SpeechKind;
import '../services/read_aloud_display.dart';
import '../services/read_aloud_page_layout.dart';
import 'audio_read_aloud_voices.dart';
import '../services/narration_roles.dart';
import '../services/audio_page_theme.dart';
import '../services/system_tts.dart';
import '../services/volume_key.dart';
import '../widgets/audio/audio_quick_rows.dart' show sleepTimerLabel;
import '../widgets/audio/audio_floating_glyphs.dart'
    show
        ReadAloudLoadingBars,
        ReadAloudPlaybackGlyph,
        ReadAloudControlGlyph,
        ReadAloudControl;
import '../widgets/audio/tts_live_control_sheet.dart';
import 'audio_read_aloud_music.dart';
import '../widgets/home/home_design.dart';

/// Presentation switching stays independent of the active playback session.
class AudioPlaybackModeTabs extends StatelessWidget {
  const AudioPlaybackModeTabs({
    super.key,
    required this.readAloud,
    required this.onChanged,
    this.ink,
    this.muted,
  });

  final bool readAloud;
  final ValueChanged<bool> onChanged;
  final Color? ink, muted;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    Widget tab(String label, bool value) {
      final selected = readAloud == value;
      return Semantics(
        selected: selected,
        button: true,
        child: InkWell(
          key: ValueKey(value ? 'audio-mode-read-aloud' : 'audio-mode-listen'),
          borderRadius: BorderRadius.circular(8),
          onTap: () => onChanged(value),
          child: Padding(
            padding: readAloud
                ? const EdgeInsets.symmetric(horizontal: 10, vertical: 3)
                : const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: selected
                        ? ink ?? palette.ink
                        : muted ?? palette.muted,
                    fontSize: readAloud ? 15 : 18,
                    height: readAloud ? 1.15 : null,
                    fontWeight: selected
                        ? (readAloud ? FontWeight.w600 : FontWeight.w700)
                        : (readAloud ? FontWeight.w400 : FontWeight.w500),
                  ),
                ),
                if (!readAloud) ...[
                  const SizedBox(height: 4),
                  Container(
                    width: 24,
                    height: 3,
                    decoration: BoxDecoration(
                      color: selected ? ink ?? palette.ink : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [tab('听书', false), tab('朗读', true)],
    );
  }
}

typedef _ReadAloudCue = ({int start, int end, int? line});

enum _Page { cover, text, dialogue }

class _ReadAloudPagePhysics extends PageScrollPhysics {
  const _ReadAloudPagePhysics({required this.origin, super.parent});

  final double Function() origin;

  @override
  _ReadAloudPagePhysics applyTo(ScrollPhysics? ancestor) =>
      _ReadAloudPagePhysics(origin: origin, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (position is! PageMetrics ||
        position.page == null ||
        position.viewportDimension <= 0 ||
        (velocity <= 0 && position.pixels <= position.minScrollExtent) ||
        (velocity >= 0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    final page = position.page!;
    if (velocity.abs() < minFlingVelocity &&
        (page - page.roundToDouble()).abs() * position.viewportDimension <=
            toleranceFor(position).distance) {
      return null;
    }
    final start = origin();
    final threshold = math.min(64.0 / position.viewportDimension, .5);
    final delta = page - start;
    final double targetPage;
    if (velocity.abs() >= minFlingVelocity) {
      targetPage = velocity > 0
          ? page.floorToDouble() + 1
          : page.ceilToDouble() - 1;
    } else {
      targetPage = delta.abs() >= threshold ? start + delta.sign : start;
    }
    final target = (targetPage * position.viewportDimension)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if (target == position.pixels) return null;
    return ScrollSpringSimulation(
      spring,
      position.pixels,
      target,
      velocity,
      tolerance: toleranceFor(position),
    );
  }
}

const _night = AudioPageTheme(
  canvas: Color(0xff070605),
  card: Color(0x66372e27),
  ink: Color(0xfffaf6fa),
  muted: Color(0xffc9c2c5),
  line: Color(0xff753a07),
  accent: Color(0xffb6671a),
);

/// Body for the audio page's read-aloud mode. The parent owns the session and
/// engine changes, so switching modes never creates another audio owner here.
class AudioReadAloudView extends StatefulWidget {
  const AudioReadAloudView({
    super.key,
    required this.tts,
    required this.onSwitchEngine,
    required this.onSettings,
    required this.onListen,
    required this.onOriginal,
    required this.onBookInfo,
    required this.onVoice,
  });

  final SystemTtsPlayback tts;
  final VoidCallback onSwitchEngine;
  final VoidCallback onSettings;
  final VoidCallback onListen;
  final VoidCallback onOriginal;
  final VoidCallback onBookInfo;
  final Future<void> Function(ReadAloudVoiceSelection) onVoice;

  @override
  State<AudioReadAloudView> createState() => _AudioReadAloudViewState();
}

class _AudioReadAloudViewState extends State<AudioReadAloudView>
    with WidgetsBindingObserver {
  SystemTtsPlayback get tts => widget.tts;
  (String, String, int, Object?)? _source;
  List<_ReadAloudCue> _cues = const [];
  int? _preview;
  final _pages = PageController(keepPage: false);
  double _dragStartPage = 0;
  _Page _page = _Page.cover;
  final _display = ReadAloudDisplay();
  Timer? _hideTimer;
  Timer? _expandFeedbackTimer;
  IconData? _expandFeedback;
  Duration _hideDelay = const Duration(seconds: 5);

  Future<void> _recommendedTimeout() async {
    if (!tts.supportsReadAloudAndroidPolicy) return;
    try {
      final ms = await const MethodChannel(
        'fqapp/read_aloud_background',
      ).invokeMethod<int>('recommendedTimeout');
      if (!mounted) return;
      final delay = Duration(milliseconds: math.max(ms ?? 5000, 5000));
      if (delay == _hideDelay) return;
      _hideDelay = delay;
      _scheduleHide(restart: true);
    } on MissingPluginException {
      // Older hosts use the default player timeout.
    } on PlatformException {
      // Leave the last known accessibility preference in effect.
    }
  }

  int _touches = 0;
  bool _expanded = true, _appActive = true, _visible = true, _assistive = false;
  double _dialoguePreview = 0;
  String? _rightSpeaker;
  ReadAloudCharacterArtStore? _characterArt;

  CharacterSilhouetteStyle get _silhouetteStyle {
    final style = _characterArt?.style ?? CharacterSilhouetteStyle.auto;
    return style == CharacterSilhouetteStyle.auto
        ? bookCharacterSilhouetteStyle(
            bookId: tts.book.bookId,
            title: tts.book.title,
          )
        : style;
  }

  void _syncCharacterArt() {
    if (_characterArt?.bookId == tts.book.bookId) return;
    _characterArt?.removeListener(_characterArtChanged);
    final store = ReadAloudCharacterArtStore.forBook(tts.book.bookId);
    _characterArt = store;
    _rightSpeaker = null;
    store.addListener(_characterArtChanged);
    unawaited(
      store
          .load()
          .then((_) {
            if (mounted && identical(_characterArt, store)) {
              _characterArtChanged();
            }
          })
          .catchError((Object error) {
            if (mounted && identical(_characterArt, store)) _showError(error);
          }),
    );
  }

  void _chooseRightSpeaker() {
    final roles = tts.roles;
    if (roles == null || !roles.enabled) return;
    final lead = _characterArt?.lead;
    if (lead != null && roles.cast.contains(roles.canonical(lead))) {
      _rightSpeaker = roles.canonical(lead);
      return;
    }
    if (_rightSpeaker != null) return;
    for (var i = 0; i < roles.lines.length; i++) {
      final name = roles.speaker(i);
      if (name != NarrationRoles.fallback && name != NarrationRoles.narrator) {
        _rightSpeaker = name;
        return;
      }
    }
  }

  void _characterArtChanged() {
    if (!mounted) return;
    setState(_chooseRightSpeaker);
  }

  (String?, String?)? _systemIdentity;
  String? _systemLabel;

  void _updateSystemLabel() {
    final identity = (tts.engine, tts.voice);
    if (_systemIdentity == identity) return;
    _systemIdentity = identity;
    _systemLabel = null;
    if (tts.isHttpTts || identity.$2 == null || identity.$2!.isEmpty) return;
    unawaited(
      SystemTts.voices(engine: identity.$1).then((voices) {
        if (!mounted || identity != _systemIdentity) return;
        final label = voices
            .where((v) => v.name == identity.$2)
            .firstOrNull
            ?.label
            .trim();
        if (label != null && label.isNotEmpty) {
          setState(() => _systemLabel = label);
        }
      }),
    );
  }

  List<_Page> _lastPages = const [_Page.cover, _Page.text];
  bool _restoringPage = false;
  bool _volumeKeys = false;
  Object? _pageLayout;

  void _syncVolumeKeys() {
    final enabled =
        _visible &&
        _appActive &&
        tts.playbackSettings.volumeKeyPage &&
        tts.supportsReadAloudAndroidPolicy &&
        !tts.closed &&
        tts.canSeekSentence;
    if (_volumeKeys == enabled) return;
    _volumeKeys = enabled;
    final service = VolumeKeyService.instance;
    if (enabled) {
      service.setOnVolumeKey(_volume);
      unawaited(service.setEnabled(true));
    } else if (service.releaseHandler(_volume)) {
      unawaited(service.setEnabled(false));
    }
  }

  void _volume(int direction) {
    if (mounted && _volumeKeys && _visible) {
      tts.handleReadAloudVolumeKey(direction > 0);
    }
  }

  void _playbackChanged() {
    _pageLayout = null;
    _source = null;
    _changed();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = ModalRoute.isCurrentOf(context) ?? true;
    _assistive = MediaQuery.accessibleNavigationOf(context);
    _syncVolumeKeys();
    _scheduleHide();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    if (_appActive) unawaited(_recommendedTimeout());
    _syncVolumeKeys();
    _scheduleHide();
  }

  void _displayChanged() {
    if (!mounted) return;
    setState(() {
      if (!_display[ReadAloudOption.autoHide] || _assistive) _expanded = true;
    });
    _scheduleHide(restart: true);
  }

  void _scheduleHide({bool restart = false}) {
    final canHide =
        _display[ReadAloudOption.autoHide] &&
        _appActive &&
        _visible &&
        !_assistive &&
        _touches == 0 &&
        _expanded &&
        _dialoguePreview == 0 &&
        !tts.closed &&
        tts.wantPlay &&
        !tts.loading &&
        tts.error == null;
    if (!canHide || restart) {
      _hideTimer?.cancel();
      _hideTimer = null;
    }
    if (canHide) {
      _hideTimer ??= Timer(_hideDelay, () {
        _hideTimer = null;
        if (mounted) setState(() => _expanded = false);
      });
    }
  }

  void _toggleControls() {
    if (!_display[ReadAloudOption.autoHide] || _assistive) return;
    setState(() => _expanded = !_expanded);
    _scheduleHide(restart: true);
  }

  void _toggleFromCollapsed() {
    _expandFeedbackTimer?.cancel();
    setState(() {
      _expandFeedback = tts.wantPlay ? Icons.pause : Icons.play_arrow;
    });
    _expandFeedbackTimer = Timer(const Duration(milliseconds: 800), () {
      _expandFeedbackTimer = null;
      if (!mounted) return;
      setState(() {
        _expandFeedback = null;
        if (!tts.wantPlay || tts.error != null) _expanded = true;
      });
      _scheduleHide(restart: true);
    });
    tts.toggle();
  }

  void _releasePointer(PointerEvent _) {
    _touches = math.max(0, _touches - 1);
    _scheduleHide(restart: true);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_recommendedTimeout());
    _display.addListener(_displayChanged);
    unawaited(
      _display.load().catchError((Object e) {
        if (mounted) _showError(e);
      }),
    );
    tts.addListener(_changed);
    tts.playbackSettings.addListener(_playbackChanged);
    _readChapter();
  }

  @override
  void didUpdateWidget(AudioReadAloudView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tts != tts) {
      _expandFeedbackTimer?.cancel();
      _expandFeedbackTimer = null;
      _expandFeedback = null;
      oldWidget.tts.removeListener(_changed);
      oldWidget.tts.playbackSettings.removeListener(_playbackChanged);
      tts.addListener(_changed);
      tts.playbackSettings.addListener(_playbackChanged);
      _pageLayout = null;
      _syncVolumeKeys();
      _source = null;
      _readChapter();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _visible = false;
    _syncVolumeKeys();
    tts.playbackSettings.removeListener(_playbackChanged);
    _hideTimer?.cancel();
    _expandFeedbackTimer?.cancel();
    _display.dispose();
    _pages.dispose();
    _characterArt?.removeListener(_characterArtChanged);
    tts.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (!tts.wantPlay && _expandFeedback == null || tts.error != null) {
        _expanded = true;
      }
      _readChapter();
    });
    _syncVolumeKeys();
    _scheduleHide();
  }

  void _layoutPages(BuildContext context, BoxConstraints bounds) {
    if (_dialoguePreview > 0) return;
    final settings = tts.playbackSettings;
    final scaler = MediaQuery.textScalerOf(context);
    final style = DefaultTextStyle.of(context).style;
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final bold = MediaQuery.boldTextOf(context);
    final size = MediaQuery.sizeOf(context);
    final short = size.height < 605;
    final compact = short || size.width < 360 || size.height < 720;
    final current = (_preview ?? _current)
        .clamp(0, math.max(0, _cues.length - 1))
        .toInt();
    final activeOffset = _cues.isEmpty ? 0 : _cues[current].start;
    final signature = (
      _source,
      bounds.biggest,
      scaler,
      style,
      direction,
      locale,
      bold,
      short,
      compact,
      activeOffset,
    );
    if (signature == _pageLayout) return;
    _pageLayout = signature;
    final changed = tts.updateReadAloudPageLayout(
      ReadAloudPageLayout(
        viewport: bounds.biggest,
        scaler: scaler,
        style: style,
        direction: direction,
        locale: locale,
        bold: bold,
        compact: compact,
        short: short,
        activeOffset: activeOffset,
      ),
    );
    if (settings.readByPage && changed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || signature != _pageLayout) return;
        _source = null;
        setState(_readChapter);
      });
    }
  }

  void _readChapter() {
    _syncCharacterArt();
    _updateSystemLabel();
    final source = (tts.speechId, tts.spokenText, tts.speechLimit, tts.roles);
    if (_source == source) return;
    _source = source;
    _chooseRightSpeaker();
    _preview = null;
    final cues = <_ReadAloudCue>[];
    var cursor = 0;
    while (true) {
      final cue = tts.nextCue(cursor);
      if (cue == null || cue.end <= cursor) break;
      cues.add((start: cue.start, end: cue.end, line: cue.line));
      cursor = cue.end;
    }
    _cues = cues;
  }

  int get _current {
    var lo = 0, hi = _cues.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (_cues[mid].start <= tts.spokenOffset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return math.max(0, lo - 1);
  }

  void _seek(int target) {
    if (!tts.canSeekSentence || target < 0 || target >= _cues.length) return;
    tts.seekToSentence(tts.speechId, _cues[target].start);
  }

  Future<void> _directory() async {
    final playback = tts;
    final chosen = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (context) =>
          ReadAloudCatalog(tts: playback, liquid: _display.liquid),
    );
    if (chosen == null || !mounted || tts != playback || playback.closed) {
      return;
    }
    final target = playback.directory.indexWhere(
      (entry) => entry.itemId == chosen,
    );
    if (target >= 0 && target != playback.directoryIndex) {
      await playback.openDirectoryEntry(target, autoplay: playback.wantPlay);
    }
  }

  Future<void> _timer() =>
      showReadAloudSlider(context, tts, timer: true, liquid: _display.liquid);

  String get _voiceLabel {
    final rule = tts.effectiveHttpRule;
    if (rule != null) return rule.activeSpeaker?.name ?? rule.name;
    return tts.voice?.trim().isNotEmpty == true
        ? _systemLabel ?? tts.roleVoiceLabel(tts.voice)
        : '系统默认';
  }

  Future<void> _voice() async {
    final playback = tts;
    final roles = playback.roles;
    if (playback.closed || roles == null) return;
    try {
      if (roles.enabled) {
        await showReadAloudRoles(context, playback, liquid: _display.liquid);
        return;
      }
      final choice = await showReadAloudVoicePicker(
        context,
        playback,
        liquid: _display.liquid,
      );
      if (choice == null || !_sameChapter(playback, roles)) return;
      await widget.onVoice(choice);
    } catch (error) {
      if (_sameChapter(playback, roles)) _showError(error);
    }
  }

  bool _sameChapter(SystemTtsPlayback playback, NarrationRoles roles) =>
      mounted && playback == tts && !playback.closed && playback.roles == roles;

  void _showError(Object error) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          error is FormatException
              ? error.message
              : SystemTts.errorMessage(error),
        ),
      ),
    );
  }

  Future<void> _refresh() async {
    if (tts.closed || tts.loading) return;
    final at = tts.physicalSpokenOffset;
    await tts.openChapter(
      tts.index,
      offset: at,
      autoplay: tts.wantPlay,
      refresh: true,
    );
  }

  Future<void> _more() async {
    final playback = tts;
    final action = await showReadAloudMore(
      context,
      playback: playback,
      display: _display,
      dialogue: _page == _Page.dialogue,
      previewHeight: (height) {
        if (mounted && _dialoguePreview != height) {
          setState(() => _dialoguePreview = height);
          _scheduleHide();
        }
      },
    );
    if (!mounted || tts != playback || tts.closed) return;
    switch (action) {
      case ReadAloudAction.speed:
        await showTtsLiveControlSheet(context, tts);
      case ReadAloudAction.music:
        await showReadAloudMusic(context, tts, liquid: _display.liquid);
      case ReadAloudAction.engine:
        await showReadAloudEngineManager(context, liquid: _display.liquid);
      case ReadAloudAction.stop:
        tts.onStop();
        await Navigator.maybePop(context);
      case null:
        break;
    }
  }

  Future<void> _mode() async {
    final playback = tts;
    bool engineSettings = false, saving = false;
    String? message;
    Future<void> configure(
      StateSetter refresh,
      BuildContext sheet,
      Future<void> Function() change,
    ) async {
      if (saving || playback.closed) return;
      refresh(() {
        saving = true;
        message = null;
      });
      try {
        await change();
      } catch (_) {
        message = '未能应用设置，请检查当前章节与朗读引擎';
      } finally {
        if (sheet.mounted) refresh(() => saving = false);
      }
    }

    final eink = HomePalette.of(context).eink;
    Widget modeCard(
      ColorScheme colors,
      bool multi,
      BuildContext sheet,
      StateSetter refresh,
    ) {
      final roles = playback.roles;
      final active = roles?.enabled == multi;
      final accent = colors.primary;
      return Expanded(
        child: Semantics(
          selected: active,
          button: true,
          child: Material(
            color: active && !eink
                ? colors.primaryContainer
                : colors.surfaceContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(17),
              side: BorderSide(
                color: active
                    ? accent
                    : eink
                    ? colors.onSurface
                    : Colors.transparent,
                width: 1,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: ValueKey(
                multi ? 'audio-read-aloud-multi' : 'audio-read-aloud-single',
              ),
              onTap: roles == null || saving
                  ? null
                  : () {
                      if (active || !_sameChapter(playback, roles)) return;
                      unawaited(
                        configure(refresh, sheet, () async {
                          final draft = roles.draft()..enabled = multi;
                          await playback.applyRoles(draft);
                          if (playback.closed ||
                              playback != tts ||
                              playback.speechId != roles.chapterId ||
                              playback.engine != roles.engine ||
                              playback.roles?.enabled != multi) {
                            throw StateError('章节或朗读引擎已改变');
                          }
                        }),
                      );
                    },
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 124),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        multi ? Icons.groups_rounded : Icons.person_rounded,
                        size: 28,
                        color: active ? accent : colors.onSurfaceVariant,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        multi ? '多人模式' : '单人模式',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: colors.onSurface,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        multi ? '多角色朗读' : '单一音色朗读',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget option(
      ColorScheme colors,
      IconData? icon,
      String label,
      VoidCallback action, {
      String? value,
      Key? key,
    }) => InkWell(
      key: key,
      onTap: () => Navigator.pop<VoidCallback>(context, action),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 14),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 22, color: colors.primary),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(fontSize: 14, color: colors.onSurface),
                    ),
                    if (value != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        value,
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 7),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
    Widget group(ColorScheme colors, List<Widget> children) => Material(
      color: eink
          ? Colors.white
          : colors.surfaceContainer.withValues(alpha: .84),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: eink ? const BorderSide() : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (final (index, row) in children.indexed) ...[
            if (index > 0)
              Divider(
                height: 1,
                indent: 12,
                endIndent: 12,
                color: eink
                    ? Colors.black
                    : colors.outlineVariant.withValues(alpha: .22),
              ),
            row,
          ],
        ],
      ),
    );
    final action = await showModalBottomSheet<VoidCallback>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .8,
      ),
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => ReadAloudGlassSurface(
        eink: eink,
        liquid: _display.liquid,
        child: StatefulBuilder(
          builder: (sheet, refresh) => ListenableBuilder(
            listenable: playback,
            builder: (context, _) {
              final colors = Theme.of(context).colorScheme;
              final roles = playback.roles;
              return PopScope<VoidCallback>(
                canPop: !engineSettings,
                onPopInvokedWithResult: (popped, _) {
                  if (!popped && engineSettings) {
                    refresh(() => engineSettings = false);
                  }
                },
                child: SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    key: PageStorageKey('read-aloud-mode-$engineSettings'),
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 36,
                          height: 4,
                          decoration: BoxDecoration(
                            color: colors.onSurfaceVariant.withValues(
                              alpha: .45,
                            ),
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            IconButton(
                              constraints: const BoxConstraints.tightFor(
                                width: 40,
                                height: 40,
                              ),
                              iconSize: 22,
                              tooltip: engineSettings ? '返回朗读模式' : '关闭朗读模式',
                              onPressed: () => engineSettings
                                  ? refresh(() => engineSettings = false)
                                  : Navigator.pop(sheetContext),
                              icon: Icon(
                                engineSettings ? Icons.arrow_back : Icons.close,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                engineSettings ? '引擎设置' : '朗读模式',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w400,
                                  color: colors.onSurface,
                                ),
                              ),
                            ),
                            if (engineSettings)
                              const SizedBox(width: 40)
                            else
                              IconButton(
                                constraints: const BoxConstraints.tightFor(
                                  width: 40,
                                  height: 40,
                                ),
                                iconSize: 22,
                                tooltip: '引擎设置',
                                icon: Icon(
                                  Icons.settings_outlined,
                                  color: colors.onSurfaceVariant,
                                ),
                                onPressed: () =>
                                    refresh(() => engineSettings = true),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        if (engineSettings) ...[
                          group(colors, [
                            option(
                              colors,
                              null,
                              '切换朗读引擎',
                              widget.onSwitchEngine,
                              value: playback.httpRule?.name ?? '系统朗读',
                            ),
                            option(
                              colors,
                              null,
                              '引擎管理',
                              () => showReadAloudEngineManager(
                                this.context,
                                liquid: _display.liquid,
                              ),
                            ),
                            option(colors, null, '朗读设置', widget.onSettings),
                            ReadAloudPrefetchConcurrencyControl(tts: playback),
                          ]),
                        ] else ...[
                          IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                modeCard(colors, false, sheet, refresh),
                                const SizedBox(width: 10),
                                modeCard(colors, true, sheet, refresh),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          if (saving)
                            Semantics(
                              liveRegion: true,
                              child: const Text('正在保存朗读设置…'),
                            ),
                          if (message != null)
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                message!,
                                style: TextStyle(color: colors.error),
                              ),
                            ),
                          if (roles != null && roles.enabled)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  0,
                                  14,
                                  6,
                                ),
                                child: Text(
                                  '多人朗读',
                                  style: TextStyle(
                                    color: colors.primary,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                          group(colors, [
                            if (roles != null && !roles.enabled)
                              option(
                                colors,
                                null,
                                '发音人',
                                _voice,
                                value: _voiceLabel,
                              ),
                            option(
                              colors,
                              null,
                              '朗读引擎',
                              widget.onSwitchEngine,
                              value: tts.httpRule?.name ?? '系统朗读',
                              key: const ValueKey('audio-read-aloud-engine'),
                            ),
                            if (roles != null && roles.enabled)
                              option(
                                colors,
                                null,
                                '角色配音',
                                _voice,
                                value: '本章 ${roles.lines.length} 句对白',
                              ),
                          ]),
                          if (roles != null && roles.enabled) ...[
                            const SizedBox(height: 10),
                            group(colors, [
                              SwitchListTile(
                                key: const ValueKey('read-aloud-stage-voices'),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 4,
                                ),
                                dense: true,
                                activeThumbColor: colors.primary,
                                activeTrackColor: colors.primary.withValues(
                                  alpha: .45,
                                ),
                                title: Text(
                                  '分阶段配音',
                                  style: TextStyle(
                                    color: colors.onSurface,
                                    fontSize: 14,
                                  ),
                                ),
                                subtitle: Text(
                                  '自动配音随人物年龄变化，手选声音全书固定',
                                  style: TextStyle(
                                    color: colors.onSurfaceVariant,
                                    fontSize: 11,
                                  ),
                                ),
                                value: roles.stagedVoices,
                                onChanged: saving
                                    ? null
                                    : (enabled) => configure(
                                        refresh,
                                        sheet,
                                        () => playback.applyRoles(
                                          roles.draft()..stagedVoices = enabled,
                                        ),
                                      ),
                              ),
                              if (playback.supportsThought)
                                SwitchListTile(
                                  key: const ValueKey(
                                    'read-aloud-thought-effect',
                                  ),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 4,
                                  ),
                                  dense: true,
                                  activeThumbColor: colors.primary,
                                  activeTrackColor: colors.primary.withValues(
                                    alpha: .45,
                                  ),
                                  title: Text(
                                    '心声音效',
                                    style: TextStyle(
                                      color: colors.onSurface,
                                      fontSize: 14,
                                    ),
                                  ),
                                  subtitle: Text(
                                    '为角色的内心独白加上轻混响',
                                    style: TextStyle(
                                      color: colors.onSurfaceVariant,
                                      fontSize: 11,
                                    ),
                                  ),
                                  value: playback.thoughtEnabled,
                                  onChanged: saving
                                      ? null
                                      : (enabled) => configure(
                                          refresh,
                                          sheet,
                                          () => playback.setThoughtEnabled(
                                            enabled,
                                          ),
                                        ),
                                ),
                            ]),
                            const SizedBox(height: 10),
                            group(colors, [
                              option(
                                colors,
                                Icons.movie_rounded,
                                '分镜结果',
                                () => showReadAloudStoryboard(
                                  this.context,
                                  playback,
                                  openCatalog: true,
                                  liquid: _display.liquid,
                                ),
                                value: '查看当前书的分镜缓存与片段路由',
                                key: const ValueKey(
                                  'read-aloud-storyboard-result',
                                ),
                              ),
                            ]),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    if (action != null && mounted && tts == playback && !playback.closed) {
      action();
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final theme = palette.eink ? AudioPageTheme.eink : _night;
    final animate = !palette.eink && !MediaQuery.disableAnimationsOf(context);
    final size = MediaQuery.sizeOf(context);
    final paging = _display[ReadAloudOption.pages];
    final wide =
        paging &&
        size.width >= 840 &&
        size.height >= 480 &&
        size.width > size.height;
    final pages = [
      if (paging && tts.roles?.enabled == true) _Page.dialogue,
      _Page.cover,
      if (paging && !wide) _Page.text,
    ];
    if (_lastPages.length != pages.length ||
        !_lastPages.every(pages.contains)) {
      _lastPages = pages;
      if (!pages.contains(_page)) _page = _Page.cover;
      _restoringPage = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _lastPages != pages) return;
        if (_pages.hasClients) _pages.jumpToPage(pages.indexOf(_page));
        _restoringPage = false;
      });
    }
    final previewing = _dialoguePreview > 0;
    final controls = (_expanded || _assistive) && !previewing;
    final canHide = _display[ReadAloudOption.autoHide] && !_assistive;
    final expandingText = !wide && _page == _Page.text;

    void jump(_Page page) {
      final index = pages.indexOf(page);
      if (index < 0 || !_pages.hasClients) return;
      if (animate && (index - pages.indexOf(_page)).abs() == 1) {
        _pages.animateToPage(
          index,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      } else {
        _pages.jumpToPage(index);
      }
    }

    Widget toolbar(Widget child, {required bool top}) => previewing
        ? const SizedBox.shrink()
        : IgnorePointer(
            ignoring: !controls,
            child: ExcludeSemantics(
              excluding: !controls,
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: controls ? 1 : 0),
                duration: animate && !previewing
                    ? Duration(
                        milliseconds: controls || expandingText ? 210 : 160,
                      )
                    : Duration.zero,
                curve: Curves.easeOutCubic,
                builder: (context, value, child) {
                  final content = FractionalTranslation(
                    translation: Offset(0, (1 - value) * (top ? -.1 : 1 / 12)),
                    child: Opacity(opacity: value, child: child),
                  );
                  // Only the transcript reclaims the hidden controls' space.
                  // Cover and caption geometry stays stable in cover mode.
                  if (!expandingText) return content;
                  return ClipRect(
                    child: ConstrainedBox(
                      key: ValueKey(
                        top
                            ? 'read-aloud-transcript-top-inset'
                            : 'read-aloud-transcript-bottom-inset',
                      ),
                      constraints: BoxConstraints(minHeight: top ? 0 : 48),
                      child: Align(
                        alignment: top
                            ? Alignment.topCenter
                            : Alignment.bottomCenter,
                        heightFactor: value,
                        child: content,
                      ),
                    ),
                  );
                },
                child: child,
              ),
            ),
          );

    Widget controlsPane(BoxConstraints bounds) {
      final height = bounds.maxHeight;
      final scale = (height / 940).clamp(.78, 1.08);
      final compact = height < 720 || bounds.maxWidth < 360;
      final gap = compact ? 5.0 : 13.0;
      final extra = (MediaQuery.textScalerOf(context).scale(16) - 16).clamp(
        0.0,
        28.0,
      );
      final minHeight = 605.0 + extra * 16;
      return SingleChildScrollView(
        key: const ValueKey('audio-read-aloud-body'),
        child: Center(
          child: SizedBox(
            width: math.min(520.0, bounds.maxWidth),
            height: previewing
                ? math.max(160, height - _dialoguePreview)
                : math.max(height, minHeight),
            child: Column(
              children: [
                toolbar(_header(theme, pages, _page, jump), top: true),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, viewport) {
                      return Listener(
                        // pointerScroll changes pixels before ScrollStart is
                        // dispatched. Snapshot the page before the resolver runs.
                        onPointerSignal: (event) {
                          if (event is PointerScrollEvent &&
                              event.scrollDelta.dx != 0 &&
                              _pages.hasClients) {
                            _dragStartPage = _pages.page!.roundToDouble();
                          }
                        },
                        child: NotificationListener<ScrollStartNotification>(
                          onNotification: (notification) {
                            final metrics = notification.metrics;
                            if (notification.depth == 0 &&
                                notification.dragDetails != null &&
                                metrics is PageMetrics &&
                                metrics.page != null) {
                              _dragStartPage = metrics.page!.roundToDouble();
                            }
                            return false;
                          },
                          child: PageView(
                            key: const ValueKey('read-aloud-pages'),
                            controller: _pages,
                            pageSnapping: false,
                            physics: pages.length == 1 || previewing
                                ? const NeverScrollableScrollPhysics()
                                : _ReadAloudPagePhysics(
                                    origin: () => _dragStartPage,
                                  ),
                            onPageChanged: (index) {
                              if (!_restoringPage && index < pages.length) {
                                setState(() => _page = pages[index]);
                                _scheduleHide(restart: true);
                              }
                            },
                            children: [
                              for (final page in pages)
                                KeyedSubtree(
                                  key: ValueKey(page),
                                  child: switch (page) {
                                    _Page.cover => Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        _coverPage(
                                          theme,
                                          canHide
                                              ? _toggleControls
                                              : () => jump(_Page.text),
                                          compact: compact,
                                          short: height < 605,
                                        ),
                                        if (!wide)
                                          Positioned.fill(
                                            child: Offstage(
                                              offstage: true,
                                              child: _textPage(
                                                theme,
                                                dialogue: false,
                                                measureOnly: true,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    _Page.text => _textPage(
                                      theme,
                                      dialogue: false,
                                    ),
                                    _Page.dialogue => _textPage(
                                      theme,
                                      dialogue: true,
                                    ),
                                  },
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                toolbar(
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(height: compact ? 12 : 24),
                      SizedBox(
                        height: 56 + extra,
                        child: _tools(theme, compact),
                      ),
                      SizedBox(height: gap),
                      SizedBox(height: 48, child: _progress(theme, compact)),
                      SizedBox(height: gap),
                      _transport(theme, compact),
                      SizedBox(height: compact ? 8 : 14),
                      _speaker(theme),
                      SizedBox(height: 24 * scale),
                    ],
                  ),
                  top: false,
                ),
              ],
            ),
          ),
        ),
      );
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: palette.eink
          ? SystemUiOverlayStyle.dark
          : SystemUiOverlayStyle.light,
      child: Listener(
        onPointerDown: (_) {
          _touches++;
          _scheduleHide();
        },
        onPointerCancel: _releasePointer,
        onPointerUp: _releasePointer,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: canHide ? _toggleControls : null,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ReadAloudBackgroundCapture(
                bookId: tts.book.bookId,
                child: ReadAloudBackdrop(
                  book: tts.book,
                  eink: palette.eink,
                  oled: palette.oled,
                  backgroundOnly:
                      !wide &&
                      !controls &&
                      !previewing &&
                      _page == _Page.cover &&
                      !_display[ReadAloudOption.cover] &&
                      !_display[ReadAloudOption.bookName] &&
                      !_display[ReadAloudOption.subtitle],
                  animationAllowed:
                      tts.outputStarted &&
                      tts.wantPlay &&
                      !tts.loading &&
                      tts.error == null,
                ),
              ),
              Material(
                type: MaterialType.transparency,
                child: SafeArea(
                  child: wide
                      ? Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 28),
                          child: Row(
                            children: [
                              Expanded(
                                flex: 2,
                                child: LayoutBuilder(
                                  builder: (_, bounds) => controlsPane(bounds),
                                ),
                              ),
                              const SizedBox(width: 24),
                              Expanded(
                                flex: 3,
                                child: LayoutBuilder(
                                  builder: (context, viewport) {
                                    return AnimatedPadding(
                                      duration: animate
                                          ? const Duration(milliseconds: 210)
                                          : Duration.zero,
                                      padding: EdgeInsets.only(
                                        top: controls || previewing ? 48 : 0,
                                      ),
                                      child: _textPage(theme, dialogue: false),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        )
                      : LayoutBuilder(
                          builder: (_, bounds) => controlsPane(bounds),
                        ),
                ),
              ),
              if (!controls && !previewing)
                Positioned(
                  bottom: 16,
                  right: 22,
                  child: SafeArea(
                    child: Material(
                      color: theme == _night
                          ? const Color(0xcc322920)
                          : theme.canvas,
                      shape: CircleBorder(
                        side: BorderSide(
                          color: theme.muted.withValues(
                            alpha: palette.eink ? 1 : .35,
                          ),
                        ),
                      ),
                      child: Tooltip(
                        message: '展开控制栏，长按播放或暂停',
                        child: InkWell(
                          key: const ValueKey('read-aloud-expand'),
                          customBorder: const CircleBorder(),
                          onTap: _toggleControls,
                          onLongPress: _toggleFromCollapsed,
                          child: SizedBox.square(
                            dimension: 48,
                            child: Icon(
                              _expandFeedback ?? Icons.expand_less,
                              color: theme.ink,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(
    AudioPageTheme theme,
    List<_Page> pages,
    _Page selected,
    ValueChanged<_Page> jump,
  ) {
    Widget circle(
      String tooltip,
      IconData icon,
      VoidCallback action, {
      Key? key,
      bool active = false,
    }) => IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: action,
      icon: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: theme.card,
          border: theme == AudioPageTheme.eink
              ? Border.all(color: theme.ink)
              : null,
        ),
        child: SizedBox.square(
          dimension: 42,
          child: Icon(icon, size: 24, color: active ? theme.accent : theme.ink),
        ),
      ),
      padding: const EdgeInsets.all(3),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          circle(
            '收起',
            LucideIcons.chevron_down,
            () => Navigator.maybePop(context),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: AudioPlaybackModeTabs(
                    readAloud: true,
                    ink: theme.ink,
                    muted: theme.muted,
                    onChanged: (readAloud) =>
                        readAloud ? jump(_Page.cover) : widget.onListen(),
                  ),
                ),
                if (pages.length > 1)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final page in pages)
                        Semantics(
                          label: switch (page) {
                            _Page.cover => '封面',
                            _Page.text => '正文',
                            _Page.dialogue => '对白',
                          },
                          selected: page == selected,
                          button: true,
                          child: InkWell(
                            key: ValueKey('audio-read-aloud-page-${page.name}'),
                            onTap: () => jump(page),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(7, 8, 7, 9),
                              child: Container(
                                width: page == selected ? 25 : 6,
                                height: 5.5,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(6),
                                  color: page == selected
                                      ? theme.ink.withValues(alpha: .83)
                                      : theme.muted.withValues(alpha: .42),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
          if (tts.supportsMix || tts.supportsNativeMix)
            circle(
              '配乐',
              Icons.music_note_rounded,
              () => showReadAloudMusic(context, tts, liquid: _display.liquid),
              key: const ValueKey('audio-read-aloud-music'),
              active: tts.mix.enabled,
            )
          else
            const SizedBox(width: 48),
        ],
      ),
    );
  }

  Widget _coverPage(
    AudioPageTheme theme,
    VoidCallback showText, {
    required bool compact,
    required bool short,
  }) {
    final current = _cues.isEmpty ? null : _cues[_preview ?? _current];
    final raw = current == null
        ? ''
        : tts.spokenText.substring(current.start, current.end);
    final leading = raw.length - raw.trimLeft().length;
    final text =
        tts.error ??
        (current == null ? (tts.loading ? '正在准备朗读…' : '暂无可朗读正文') : raw.trim());
    final cover = _display[ReadAloudOption.cover];
    final bookName = _display[ReadAloudOption.bookName];
    final subtitle = _display[ReadAloudOption.subtitle] || tts.error != null;
    final simple = _display[ReadAloudOption.simple];
    final scaler = MediaQuery.textScalerOf(context);
    final lineHeight = simple
        ? (compact ? 24.0 : 29.0)
        : (compact ? 23.0 : 26.0);
    final fontSize = simple ? (compact ? 16.0 : 18.0) : (compact ? 15.0 : 16.0);
    final cardPadding = short ? 9.0 : (compact ? 13.0 : 17.0);
    final cardGap = short ? 6.0 : (compact ? 10.0 : 14.0);
    double scaledLine(double font, double height) =>
        scaler.scale(font) * height / font;
    final cardCaptionHeight =
        (compact ? scaledLine(15, 23) : scaledLine(16, 26)) *
        (short ? 2 : (compact ? 3 : 4));
    final simpleCaptionHeight =
        (compact ? scaledLine(16, 24) : scaledLine(18, 29)) * 2;
    final simpleGap = compact ? 8.0 : 13.0;
    TextStyle chapterStyle(bool plain) => TextStyle(
      fontSize: plain ? 13 : (compact ? 16 : 17),
      height: plain ? 21 / 13 : (compact ? 21 / 16 : 24 / 17),
      color: plain && theme == _night ? const Color(0xffacddfb) : theme.ink,
      fontWeight: plain ? FontWeight.w400 : FontWeight.w500,
      shadows: theme == AudioPageTheme.eink
          ? null
          : [
              plain
                  ? const Shadow(
                      color: Color(0xf0001328),
                      offset: Offset(0, 2),
                      blurRadius: 12,
                    )
                  : const Shadow(
                      color: Color(0x66002245),
                      offset: Offset(0, 1),
                      blurRadius: 8,
                    ),
            ],
    );
    final titleStyle = TextStyle(
      color: theme.ink,
      fontWeight: FontWeight.w500,
      fontSize: compact ? 17 : 19,
      height: compact ? 24 / 17 : 27 / 19,
      shadows: theme == AudioPageTheme.eink
          ? null
          : const [
              Shadow(
                color: Color(0xff00102d),
                offset: Offset(0, 3),
                blurRadius: 16,
              ),
            ],
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 22 : 28),
      child: LayoutBuilder(
        builder: (context, bounds) {
          double chapterHeight(bool plain) {
            var style = DefaultTextStyle.of(
              context,
            ).style.merge(chapterStyle(plain));
            if (MediaQuery.boldTextOf(context)) {
              style = style.copyWith(fontWeight: FontWeight.bold);
            }
            final heading =
                TextPainter(
                  text: TextSpan(text: tts.chapterTitle, style: style),
                  textDirection: Directionality.of(context),
                  textAlign: TextAlign.center,
                  textScaler: scaler,
                  locale: Localizations.maybeLocaleOf(context),
                  maxLines: 1,
                  ellipsis: '…',
                )..layout(
                  maxWidth: math.max(
                    1.0,
                    bounds.maxWidth - (plain ? 22 : (compact ? 26 : 34)),
                  ),
                );
            final height = heading.height;
            heading.dispose();
            return plain ? math.max(16.0, height) : height;
          }

          // Paragraph layout rounds fractional scaled line heights. Reserve its
          // measured height so the caption Column uses the same geometry.
          final cardHeight =
              chapterHeight(false) +
              cardGap +
              cardCaptionHeight +
              cardPadding * 2;
          final simpleHeight =
              chapterHeight(true) + simpleGap + simpleCaptionHeight;
          final captionSpace = subtitle
              ? math.max(cardHeight, simpleHeight)
              : 0.0;
          var resolvedTitle = DefaultTextStyle.of(
            context,
          ).style.merge(titleStyle);
          if (MediaQuery.boldTextOf(context)) {
            resolvedTitle = resolvedTitle.copyWith(fontWeight: FontWeight.bold);
          }
          final title = TextPainter(
            text: TextSpan(text: tts.book.title, style: resolvedTitle),
            textDirection: Directionality.of(context),
            textScaler: scaler,
            locale: Localizations.maybeLocaleOf(context),
            maxLines: 2,
            ellipsis: '…',
          )..layout(maxWidth: bounds.maxWidth);
          final titleHeight = bookName ? title.height : 0.0;
          title.dispose();
          final hasBook = cover || bookName;
          final gap = !hasBook || !subtitle
              ? 0.0
              : short
              ? 8.0
              : (bounds.maxHeight * .04).clamp(12.0, 24.0);
          final titleGap = !cover || !bookName
              ? 0.0
              : short
              ? 6.0
              : (bounds.maxHeight * .032).clamp(9.0, 18.0);
          final bookHeight = math.max(
            titleHeight + titleGap + (cover ? 68 : 0),
            bounds.maxHeight - captionSpace - gap,
          );
          final coverHeight = math.min(
            (bounds.maxHeight * .48).clamp(68.0, 216.0),
            math.min(
              math.max(0.0, bookHeight - titleHeight - titleGap),
              bounds.maxWidth * .65 * 216 / 152,
            ),
          );
          final titleOnly = !cover && subtitle;
          final titleTop = titleOnly
              ? math.min(
                  (bounds.maxHeight * .1).clamp(12.0, 58.0),
                  math.max(0.0, bookHeight - titleHeight),
                )
              : 0.0;
          return SingleChildScrollView(
            child: SizedBox(
              height: bookHeight + gap + captionSpace,
              child: Stack(
                children: [
                  if (hasBook)
                    SizedBox(
                      width: double.infinity,
                      height: bookHeight,
                      child: Padding(
                        padding: EdgeInsets.only(top: titleTop),
                        child: Column(
                          mainAxisAlignment: titleOnly
                              ? MainAxisAlignment.start
                              : MainAxisAlignment.center,
                          children: [
                            if (cover)
                              Semantics(
                                button: true,
                                label: '查看${tts.book.title}的书籍详情',
                                child: InkWell(
                                  key: const ValueKey(
                                    'audio-read-aloud-book-info',
                                  ),
                                  borderRadius: BorderRadius.circular(10),
                                  onTap: widget.onBookInfo,
                                  child: SizedBox(
                                    width: coverHeight * 152 / 216,
                                    height: coverHeight,
                                    child: RepaintBoundary(
                                      child: ReadAloudCover(
                                        key: const ValueKey(
                                          'audio-read-aloud-cover',
                                        ),
                                        book: tts.book,
                                        showFallbackTitle: bookName,
                                        eink: theme == AudioPageTheme.eink,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            if (titleGap > 0) SizedBox(height: titleGap),
                            if (bookName)
                              SizedBox(
                                width: double.infinity,
                                child: Text(
                                  tts.book.title,
                                  key: const ValueKey(
                                    'audio-read-aloud-book-title',
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: titleStyle,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  if (subtitle)
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: SizedBox(
                        width: double.infinity,
                        height: simple ? simpleHeight : cardHeight,
                        child: ReadAloudPlayerPanel(
                          key: ValueKey(
                            simple ? 'read-aloud-simple' : 'read-aloud-card',
                          ),
                          plain: simple,
                          subtitle: true,
                          eink: theme == AudioPageTheme.eink,
                          liquid: _display.liquid,
                          child: InkWell(
                            onTap: showText,
                            child: SizedBox.expand(
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: simple ? 0 : (compact ? 13 : 17),
                                  vertical: simple ? 0 : cardPadding,
                                ),
                                child: Column(
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        if (simple) ...[
                                          _DialoguePlaybackIndicator(
                                            key: const ValueKey(
                                              'read-aloud-chapter-indicator',
                                            ),
                                            chapter: true,
                                            playing:
                                                tts.outputStarted &&
                                                tts.wantPlay &&
                                                !tts.loading,
                                            color: theme == _night
                                                ? const Color(0xff78d5ff)
                                                : theme.accent,
                                            eink: theme == AudioPageTheme.eink,
                                          ),
                                          const SizedBox(width: 8),
                                        ],
                                        Flexible(
                                          child: Text(
                                            tts.chapterTitle,
                                            maxLines: 1,
                                            textAlign: TextAlign.center,
                                            overflow: TextOverflow.ellipsis,
                                            style: chapterStyle(simple),
                                          ),
                                        ),
                                      ],
                                    ),
                                    SizedBox(
                                      height: simple ? simpleGap : cardGap,
                                    ),
                                    SizedBox(
                                      height: simple
                                          ? simpleCaptionHeight
                                          : cardCaptionHeight,
                                      child: ReadAloudFollowingCaption(
                                        key: ValueKey((
                                          tts.speechId,
                                          current?.start,
                                        )),
                                        text: text,
                                        offset:
                                            current == null || _preview != null
                                            ? 0
                                            : tts.spokenOffset -
                                                  current.start -
                                                  leading,
                                        eink: theme == AudioPageTheme.eink,
                                        linesPerStep: simple ? 2 : null,
                                        style: TextStyle(
                                          fontSize: fontSize,
                                          height: lineHeight / fontSize,
                                          fontWeight: FontWeight.w400,
                                          color: theme.ink.withValues(
                                            alpha: .92,
                                          ),
                                          shadows: theme == AudioPageTheme.eink
                                              ? null
                                              : const [
                                                  Shadow(
                                                    color: Color(0xf0001328),
                                                    offset: Offset(0, 2),
                                                    blurRadius: 12,
                                                  ),
                                                ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _characterLines(String name, AudioPageTheme theme) async {
    final playback = tts;
    final roles = playback.roles;
    if (roles == null || !roles.enabled) return;
    final cues = _cues;
    final indices = [
      for (var i = 0; i < cues.length; i++)
        if (roles.roleFor(cues[i].line) == name) i,
    ];
    final target = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheet) => ReadAloudGlassSurface(
        liquid: _display.liquid,
        eink: theme == AudioPageTheme.eink,
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheet).height * .7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
                  child: Row(
                    children: [
                      ReadAloudCharacterAvatar(
                        name: name,
                        initialsFallback: true,
                        art:
                            _characterArt?[name] ??
                            const ReadAloudCharacterArt(),
                        style: _silhouetteStyle,
                        eink: theme == AudioPageTheme.eink,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          '$name · 本章台词',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: theme.ink,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭角色台词',
                        onPressed: () => Navigator.pop(sheet),
                        icon: Icon(LucideIcons.x, color: theme.ink),
                      ),
                    ],
                  ),
                ),
                if (_characterArt?[name].portraitPath != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: SizedBox(
                      height: math.min(
                        160,
                        MediaQuery.sizeOf(sheet).height * .2,
                      ),
                      child: ReadAloudCharacterPortrait(
                        art: _characterArt![name],
                        style: _silhouetteStyle,
                        eink: theme == AudioPageTheme.eink,
                      ),
                    ),
                  ),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: indices.length,
                    itemBuilder: (_, i) {
                      final index = indices[i];
                      final cue = cues[index];
                      return ListTile(
                        key: ValueKey('audio-read-aloud-line-$i'),
                        leading: Icon(
                          Icons.play_circle_outline,
                          color: theme.muted,
                        ),
                        title: Text(
                          roles.text.substring(cue.start, cue.end).trim(),
                          style: DefaultTextStyle.of(
                            sheet,
                          ).style.copyWith(color: theme.ink),
                        ),
                        subtitle: Text(
                          '第 ${roles.text.substring(0, cue.start).split('\n').length} 段',
                          style: TextStyle(color: theme.muted),
                        ),
                        onTap: () => Navigator.pop(sheet, index),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (target != null && _sameChapter(playback, roles) && cues == _cues) {
      _seek(target);
    }
  }

  Widget _textPage(
    AudioPageTheme theme, {
    required bool dialogue,
    bool measureOnly = false,
  }) {
    final current = _preview ?? _current;
    final roles = tts.roles;
    final enabled = tts.canSeekSentence && _cues.isNotEmpty;
    Widget step(bool next) {
      final target = current + (next ? 1 : -1);
      return TextButton(
        key: ValueKey(
          next
              ? 'audio-read-aloud-next-sentence'
              : 'audio-read-aloud-previous-sentence',
        ),
        onPressed:
            !measureOnly && enabled && target >= 0 && target < _cues.length
            ? () => _seek(target)
            : null,
        style: TextButton.styleFrom(
          foregroundColor: theme.ink,
          disabledForegroundColor: theme.muted.withValues(alpha: .45),
        ),
        child: Text(next ? '下句' : '上句'),
      );
    }

    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 360 || size.height < 720;
    final side = dialogue
        ? 22.0
        : compact
        ? 18.0
        : 28.0;
    final cover = _display[ReadAloudOption.cover];
    final name = _display[ReadAloudOption.bookName];
    final coverHeight = size.height < 605 ? 44.0 : 58.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(side, dialogue ? 12 : 0, side, 0),
      child: Column(
        children: [
          if (!dialogue)
            Semantics(
              key: const ValueKey('audio-read-aloud-text-header'),
              header: true,
              button: true,
              child: InkWell(
                onTap: widget.onBookInfo,
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  constraints: BoxConstraints(
                    minHeight: !cover && !name ? 42 : coverHeight + 14,
                  ),
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 13 : 18,
                    vertical: 7,
                  ),
                  child: Row(
                    children: [
                      if (cover) ...[
                        ExcludeSemantics(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: SizedBox(
                              width: coverHeight * .72,
                              height: coverHeight,
                              child: ReadAloudCover(
                                book: tts.book,
                                eink: theme == AudioPageTheme.eink,
                                showFallbackTitle: name,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (name) ...[
                              Text(
                                tts.book.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: theme.ink,
                                  fontSize: 16,
                                  height: 20 / 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                            ],
                            Text(
                              tts.chapterTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: theme.muted,
                                fontSize: 13,
                                height: 17 / 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Expanded(
            child: LayoutBuilder(
              key: ValueKey(
                measureOnly
                    ? 'read-aloud-measured-transcript-viewport'
                    : 'read-aloud-transcript-viewport',
              ),
              builder: (context, bodyBounds) {
                if (!dialogue) _layoutPages(context, bodyBounds);
                if (measureOnly) return const SizedBox.expand();
                return _cues.isEmpty
                    ? Center(
                        child: Text(
                          tts.error ?? '正在准备朗读…',
                          style: TextStyle(color: theme.muted),
                        ),
                      )
                    : _ReadAloudTranscript(
                        key: ValueKey((tts, tts.speechId, dialogue)),
                        text: tts.spokenText,
                        cues: _cues,
                        current: current,
                        theme: theme,
                        onSeek: enabled ? _seek : null,
                        speaker: dialogue && roles != null
                            ? roles.roleFor
                            : null,
                        display: _display,
                        rightSpeaker: _rightSpeaker,
                        spokenOffset: tts.spokenOffset,
                        precise: tts.preciseSpeechProgress,
                        onCharacter: (name) => _characterLines(name, theme),
                        characterArt: (name) =>
                            _characterArt?[name] ??
                            const ReadAloudCharacterArt(),
                        silhouetteStyle: _silhouetteStyle,
                        thought: (line) =>
                            roles?.kindAt(line) == SpeechKind.thought,
                        playing: tts.wantPlay && !tts.loading,
                        onCorrect: (line) => showReadAloudRoles(
                          context,
                          tts,
                          liquid: _display.liquid,
                          correctLine: line,
                        ),
                      );
              },
            ),
          ),
          if (_dialoguePreview == 0 && _expanded)
            Row(
              children: [
                step(false),
                Expanded(
                  child: Center(
                    child: Text(
                      _cues.isEmpty
                          ? ''
                          : '第 ${current + 1} / ${_cues.length} 句',
                      key: const ValueKey('audio-read-aloud-position'),
                      style: TextStyle(color: theme.muted, fontSize: 13),
                    ),
                  ),
                ),
                step(true),
              ],
            ),
        ],
      ),
    );
  }

  Widget _tools(AudioPageTheme theme, bool compact) {
    Widget tool(
      String label,
      IconData icon,
      VoidCallback? action, {
      Key? key,
    }) => Expanded(
      child: InkWell(
        key: key,
        onTap: action,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              color: theme.ink,
              size: icon == LucideIcons.ellipsis ? 21 : 23,
            ),
            const SizedBox(height: 5),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: TextStyle(
                  color: theme.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  height: 16 / 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    final timer = sleepTimerLabel(
      chapters: tts.sleepChoice.chapters,
      remaining: tts.sleepRemaining,
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 20 : 24),
      child: Row(
        children: [
          tool(
            tts.hasSleepTimer ? timer : '定时',
            LucideIcons.alarm_clock,
            _timer,
          ),
          tool(
            '${tts.rate.toStringAsFixed(1)}x',
            LucideIcons.gauge,
            () => showReadAloudSlider(
              context,
              tts,
              timer: false,
              liquid: _display.liquid,
            ),
          ),
          tool(
            '刷新',
            LucideIcons.rotate_cw,
            tts.loading ? null : _refresh,
            key: const ValueKey('audio-read-aloud-refresh'),
          ),
          tool('原文', LucideIcons.square_menu, widget.onOriginal),
          tool('更多', LucideIcons.ellipsis, _more),
        ],
      ),
    );
  }

  Widget _progress(AudioPageTheme theme, bool compact) {
    final eink = theme == AudioPageTheme.eink;
    final classic = !eink && !MediaQuery.highContrastOf(context);
    final accent = classic ? const Color(0xff78d5ff) : theme.ink;
    final track = classic ? const Color(0x47c8e5ff) : theme.line;
    final seekable = tts.canSeekSentence && _cues.length > 1;
    final current = _preview ?? _current;
    final end = tts.bufferedSpeechOffset;
    var buffered = current;
    while (buffered + 1 < _cues.length && _cues[buffered + 1].end <= end) {
      buffered++;
    }
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 21 : 25),
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 4,
          trackShape: classic
              ? const _NarrationTrack()
              : const RoundedRectSliderTrackShape(),
          thumbShape: _NarrationThumb(classic),
          overlayColor: accent.withValues(alpha: .16),
          inactiveTrackColor: track,
          activeTrackColor: accent,
          secondaryActiveTrackColor: classic
              ? const Color(0x50edfaff)
              : theme.muted,
          thumbColor: accent,
          disabledInactiveTrackColor: track,
          disabledThumbColor: accent,
        ),
        child: Listener(
          key: ObjectKey(_cues),
          // Flutter also sends onChangeEnd for a cancelled drag. Discard its
          // preview before the gesture recognizer can commit a seek.
          onPointerCancel: (_) {
            if (_preview != null) setState(() => _preview = null);
          },
          child: Slider(
            key: const ValueKey('audio-read-aloud-progress'),
            padding: classic
                ? EdgeInsets.zero
                : const EdgeInsets.symmetric(horizontal: 12),
            min: 0,
            max: math.max(1, _cues.length - 1).toDouble(),
            value: current.toDouble(),
            secondaryTrackValue: buffered.toDouble(),
            semanticFormatterCallback: (v) => '第 ${v.round() + 1} 句',
            onChanged: seekable
                ? (v) => setState(() => _preview = v.round())
                : null,
            onChangeEnd: seekable
                ? (v) {
                    if (_preview == null) return;
                    setState(() => _preview = null);
                    _seek(v.round());
                  }
                : null,
          ),
        ),
      ),
    );
  }

  Widget _transport(AudioPageTheme theme, bool compact) {
    final eink = theme == AudioPageTheme.eink;
    final playInk = eink ? Colors.white : const Color(0xff0b3355);
    Widget edge(
      String label,
      ReadAloudControl control,
      VoidCallback action, {
      Key? key,
    }) => Expanded(
      child: InkWell(
        key: key,
        onTap: action,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ReadAloudControlGlyph(control: control, color: theme.ink),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.15,
                  color: theme.muted,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    Widget chapter(bool next) {
      final target = tts.directoryIndex + (next ? 1 : -1);
      return Expanded(
        child: IconButton(
          key: ValueKey(
            next
                ? 'audio-read-aloud-next-chapter'
                : 'audio-read-aloud-previous-chapter',
          ),
          tooltip: next ? '下一章' : '上一章',
          onPressed:
              !tts.loading && target >= 0 && target < tts.directory.length
              ? () => tts.openDirectoryEntry(target, autoplay: tts.wantPlay)
              : null,
          color: theme.ink,
          disabledColor: theme.muted.withValues(alpha: .55),
          iconSize: 32,
          icon: ReadAloudControlGlyph(
            control: next ? ReadAloudControl.next : ReadAloudControl.previous,
            color: !tts.loading && target >= 0 && target < tts.directory.length
                ? theme.ink
                : theme.muted.withValues(alpha: .55),
            size: 32,
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 20 : 24),
      child: ReadAloudPlayerPanel(
        liquid: _display.liquid,
        eink: eink,
        child: SizedBox(
          height:
              (compact ? 58.0 : 66.0) +
              math.max(0, MediaQuery.textScalerOf(context).scale(12) - 12),
          child: Row(
            children: [
              edge(
                '模式',
                ReadAloudControl.voices,
                _mode,
                key: const ValueKey('audio-read-aloud-mode'),
              ),
              chapter(false),
              Expanded(
                child: ReadAloudPlayButtonSurface(
                  compact: compact,
                  eink: eink,
                  child: IconButton(
                    key: const ValueKey('audio-read-aloud-toggle'),
                    tooltip: tts.wantPlay ? '暂停朗读' : '继续朗读',
                    onPressed: tts.toggle,
                    padding: EdgeInsets.zero,
                    iconSize: tts.loading ? 32 : 29,
                    icon: tts.loading
                        ? ReadAloudLoadingBars(color: playInk, animate: !eink)
                        : ReadAloudPlaybackGlyph(
                            playing: tts.wantPlay,
                            size: 29,
                            color: playInk,
                          ),
                  ),
                ),
              ),
              chapter(true),
              edge('目录', ReadAloudControl.contents, _directory),
            ],
          ),
        ),
      ),
    );
  }

  Widget _speaker(AudioPageTheme theme) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 42),
    child: TextButton.icon(
      key: const ValueKey('audio-read-aloud-speaker'),
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 36),
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
        backgroundColor: theme == _night ? const Color(0x9927201b) : theme.card,
        foregroundColor: theme.ink,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(9),
          side: theme == AudioPageTheme.eink
              ? BorderSide(color: theme.ink)
              : BorderSide.none,
        ),
      ),
      onPressed: tts.roles == null ? null : _voice,
      icon: Icon(LucideIcons.user_round, size: 15, color: theme.muted),
      label: Text(
        tts.roles?.enabled == true ? '角色配音' : '发音人 · $_voiceLabel',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          letterSpacing: .3,
        ),
      ),
    ),
  );
}

// Legado NG ReadAloudProgressSlider, CLASSIC. Keep Slider as the gesture and
// semantics owner so keyboard, screen readers and the 48dp hit area still work.
class _NarrationTrack extends RoundedRectSliderTrackShape {
  const _NarrationTrack();
  // Keep both thumb radii inside the hit target. External Slider.padding
  // would discard taps at the very start and end of the seek bar.
  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final rect = super.getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final inset = math.min(7.0, rect.width / 2);
    return Rect.fromLTRB(
      rect.left + inset,
      rect.top,
      rect.right - inset,
      rect.bottom,
    );
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 0,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final rtl = textDirection == TextDirection.rtl;
    final start = rtl ? rect.right : rect.left;
    Rect segment(double end) => Rect.fromLTRB(
      math.min(start, end) - 2,
      rect.top,
      math.max(start, end) + 2,
      rect.bottom,
    );
    void draw(Rect bounds, Paint paint) => context.canvas.drawRRect(
      RRect.fromRectAndRadius(bounds, const Radius.circular(2)),
      paint,
    );
    draw(
      segment(rtl ? rect.left : rect.right),
      Paint()..color = sliderTheme.inactiveTrackColor!,
    );
    final buffer = secondaryOffset?.dx ?? thumbCenter.dx;
    draw(
      segment(
        rtl
            ? math.min(buffer, thumbCenter.dx)
            : math.max(buffer, thumbCenter.dx),
      ),
      Paint()..color = sliderTheme.secondaryActiveTrackColor!,
    );
    final played = segment(thumbCenter.dx);
    const gradient = LinearGradient(
      begin: AlignmentDirectional.centerStart,
      end: AlignmentDirectional.centerEnd,
      colors: [Color(0xff4ebaff), Color(0xff80e1ff)],
    );
    draw(
      played,
      Paint()
        ..shader = gradient.createShader(played, textDirection: textDirection),
    );
  }
}

class _NarrationThumb extends SliderComponentShape {
  const _NarrationThumb(this.classic);
  final bool classic;
  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      Size.square(classic ? 14 : 24);
  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    if (classic) {
      const glow = RadialGradient(
        colors: [Color(0xb061d4ff), Color(0x0061d4ff)],
      );
      context.canvas
        ..drawCircle(
          center,
          17,
          Paint()
            ..shader = glow.createShader(
              Rect.fromCircle(center: center, radius: 17),
            ),
        )
        ..drawCircle(
          center,
          10,
          Paint()..color = sliderTheme.thumbColor!.withValues(alpha: .23),
        )
        ..drawCircle(center, 7, Paint()..color = const Color(0xffe8f8ff));
      return;
    }
    context.canvas.drawCircle(center, 12, Paint()..color = Colors.white);
    context.canvas.drawCircle(
      center,
      8,
      Paint()..color = sliderTheme.thumbColor!,
    );
  }
}

class _DialoguePlaybackIndicator extends StatefulWidget {
  const _DialoguePlaybackIndicator({
    super.key,
    this.chapter = false,
    required this.playing,
    required this.color,
    required this.eink,
  });
  final bool playing, eink, chapter;
  final Color color;
  @override
  State<_DialoguePlaybackIndicator> createState() =>
      _DialoguePlaybackIndicatorState();
}

class _DialoguePlaybackIndicatorState extends State<_DialoguePlaybackIndicator>
    with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: widget.chapter ? 1400 : 850),
  );
  void _sync() {
    if (widget.playing &&
        !widget.eink &&
        !MediaQuery.disableAnimationsOf(context)) {
      if (!_animation.isAnimating) _animation.repeat(reverse: !widget.chapter);
    } else {
      _animation.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_DialoguePlaybackIndicator old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: widget.playing
        ? '正在朗读'
        : widget.chapter
        ? '当前章'
        : '当前句',
    child: ExcludeSemantics(
      child: SizedBox(
        width: 14,
        height: widget.chapter ? 16 : 18,
        child: AnimatedBuilder(
          animation: _animation,
          builder: (context, _) => widget.chapter
              ? Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final (i, fraction) in const [
                      .42,
                      .94,
                      .70,
                      .42,
                    ].indexed)
                      Container(
                        width: 2,
                        height:
                            16 *
                            fraction *
                            (_animation.isAnimating
                                ? .72 +
                                      .28 *
                                          math.sin(
                                            _animation.value * math.pi * 2 +
                                                i * 1.8,
                                          )
                                : 1),
                        decoration: BoxDecoration(
                          color: widget.color,
                          borderRadius: BorderRadius.circular(1),
                        ),
                      ),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (var i = 0; i < 3; i++)
                      Container(
                        width: 2,
                        height: widget.playing
                            ? 4 +
                                  (math.sin(
                                            _animation.value * math.pi * 2 +
                                                i * 1.8,
                                          ) +
                                          1) *
                                      5
                            : 4 + i * 3,
                        decoration: BoxDecoration(
                          color: widget.color,
                          borderRadius: BorderRadius.circular(1),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    ),
  );
}

class _ReadAloudTranscript extends StatefulWidget {
  const _ReadAloudTranscript({
    super.key,
    required this.text,
    required this.cues,
    required this.current,
    required this.theme,
    required this.onSeek,
    required this.speaker,
    required this.display,
    required this.rightSpeaker,
    required this.spokenOffset,
    required this.precise,
    required this.onCharacter,
    required this.onCorrect,
    required this.characterArt,
    required this.silhouetteStyle,
    required this.thought,
    required this.playing,
  });

  final String text;
  final List<_ReadAloudCue> cues;
  final int current;
  final AudioPageTheme theme;
  final ValueChanged<int>? onSeek;
  final String Function(int?)? speaker;
  final ReadAloudDisplay display;
  final String? rightSpeaker;
  final int spokenOffset;
  final bool precise;
  final ValueChanged<String> onCharacter;
  final ValueChanged<int> onCorrect;
  final ReadAloudCharacterArt Function(String) characterArt;
  final CharacterSilhouetteStyle silhouetteStyle;
  final bool Function(int?) thought;
  final bool playing;

  @override
  State<_ReadAloudTranscript> createState() => _ReadAloudTranscriptState();
}

class _ReadAloudTranscriptState extends State<_ReadAloudTranscript> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _center = UniqueKey();
  final _activeText = GlobalKey();
  final _activeRow = GlobalKey();
  int? _browsing;
  int _seek = 0;
  double? _followTarget;

  void _trackActiveLine() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_scroll.hasClients ||
          _browsing != null ||
          widget.cues.isEmpty) {
        return;
      }
      final p = _activeText.currentContext?.findRenderObject();
      if (p is! RenderParagraph || !p.hasSize) return;
      final cue = widget.cues[widget.current];
      final raw = widget.text.substring(cue.start, cue.end);
      final leading = widget.speaker == null
          ? 0
          : raw.length - raw.trimLeft().length;
      final pos = (widget.spokenOffset - cue.start - leading).clamp(
        0,
        p.text.toPlainText().length,
      );
      final caret = p.getOffsetForCaret(TextPosition(offset: pos), Rect.zero);
      final viewport = _scroll.position.viewportDimension;
      final allowed =
          viewport *
          (widget.speaker == null
              ? 0.50
              : widget.display[ReadAloudOption.reveal]
              ? 0.18
              : 0.34);
      var target = (caret.dy - allowed)
          .clamp(0.0, math.max(0.0, _scroll.position.maxScrollExtent))
          .toDouble();
      final row = _activeRow.currentContext?.findRenderObject();
      if (widget.speaker != null && row is RenderBox && row.hasSize) {
        final boxes = p.getBoxesForSelection(
          TextSelection(
            baseOffset: pos,
            extentOffset: math.min(pos + 1, p.text.toPlainText().length),
          ),
        );
        final lineHeight = boxes.isEmpty ? 0.0 : boxes.first.toRect().height;
        final center = p.localToGlobal(
          Offset(0, caret.dy + lineHeight / 2),
          ancestor: row,
        );
        final reveal = widget.display[ReadAloudOption.reveal];
        target =
            dialogueScrollOffset(
                  viewport: viewport,
                  padding: viewport * (reveal ? .61 : .5),
                  rowHeight: row.size.height,
                  lineCenter: center.dy,
                  reveal: reveal,
                )
                .clamp(
                  _scroll.position.minScrollExtent,
                  _scroll.position.maxScrollExtent,
                )
                .toDouble();
      }
      if (widget.speaker != null) {
        if (_followTarget != null && (_followTarget! - target).abs() < 1) {
          return;
        }
        _followTarget = target;
      }
      if ((_scroll.offset - target).abs() < 1) return;
      if (widget.theme == AudioPageTheme.eink ||
          MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(target);
      } else {
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _followTarget = null;
    _trackActiveLine();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_ReadAloudTranscript oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text ||
        widget.cues.length != oldWidget.cues.length ||
        _browsing == null && widget.current != oldWidget.current) {
      _browsing = null;
      _followTarget = null;
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
    if (_browsing == null &&
        (widget.spokenOffset != oldWidget.spokenOffset ||
            widget.current != oldWidget.current)) {
      _trackActiveLine();
    }
  }

  void _follow() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _followTarget = null;
    setState(() => _browsing = null);
    _trackActiveLine();
  }

  @override
  Widget build(BuildContext context) {
    final display = widget.display;
    final isDialogue = widget.speaker != null;
    final size = MediaQuery.sizeOf(context);
    final short = size.height < 605;
    final compact = short || size.width < 360 || size.height < 720;
    final highContrast = MediaQuery.highContrastOf(context);
    final reveal = isDialogue && display[ReadAloudOption.reveal];
    final count = reveal ? widget.current + 1 : widget.cues.length;
    final center = (_browsing ?? widget.current).clamp(0, count - 1);
    final avatarSize = display.scale(DialogueScale.avatar).toDouble();
    final opacity = 1 - display.scale(DialogueScale.transparency) / 100;
    Widget row(int i) {
      final cue = widget.cues[i];
      final active = i == widget.current;
      final name = widget.speaker?.call(cue.line);
      final dialogue =
          name != null && cue.line != null && name != NarrationRoles.narrator;
      final right =
          dialogue &&
          display[ReadAloudOption.separateSides] &&
          name == widget.rightSpeaker;
      final rawText = widget.text.substring(cue.start, cue.end);
      final text = rawText.trim();
      final leading = rawText.length - rawText.trimLeft().length;
      final end = (widget.spokenOffset - cue.start - leading + 1).clamp(
        0,
        text.length,
      );
      final accent = widget.theme == _night
          ? active
                ? const Color(0xffa1e4ff)
                : const Color(0xffe5f3ff)
          : widget.theme.ink;
      final eink = widget.theme == AudioPageTheme.eink;
      final alpha = eink || active || highContrast
          ? 1.0
          : !isDialogue
          ? .36
          : i < widget.current
          ? .73
          : .63;
      final textStyle = isDialogue
          ? TextStyle(
              fontSize: display.scale(DialogueScale.font).toDouble(),
              height: dialogue ? 1.61 : 1.72,
              fontWeight: FontWeight.w400,
              color: widget.theme.ink.withValues(alpha: alpha),
            )
          : readAloudTranscriptStyle(
              active: active,
              short: short,
            ).copyWith(color: widget.theme.ink.withValues(alpha: alpha));
      final bubble = Semantics(
        selected: active,
        button: widget.onSeek != null,
        child: InkWell(
          key: ValueKey('audio-read-aloud-cue-$i'),
          onTap: widget.onSeek == null
              ? null
              : () {
                  if (_browsing != null) _follow();
                  if (isDialogue) setState(() => _seek++);
                  widget.onSeek!(i);
                },
          onLongPress: cue.line == null
              ? null
              : () => widget.onCorrect(cue.line!),
          borderRadius: BorderRadius.circular(8),
          child: LayoutBuilder(
            builder: (context, bounds) {
              final fit = dialogue
                  ? fitReadAloudDialogueBubble(
                      text: text,
                      style: DefaultTextStyle.of(context).style
                          .merge(textStyle)
                          .merge(
                            MediaQuery.boldTextOf(context)
                                ? const TextStyle(fontWeight: FontWeight.bold)
                                : null,
                          ),
                      locale: Localizations.maybeLocaleOf(context),
                      // In addition to both 11dp insets, reserve both borders.
                      width: math.max(1, bounds.maxWidth - 24),
                      padding: 11,
                      scaler: MediaQuery.textScalerOf(context),
                      direction: Directionality.of(context),
                    )
                  : null;
              final fillWidth =
                  fit != null &&
                  fit.multiline &&
                  display[ReadAloudOption.separateSides];
              return Container(
                width: fillWidth ? bounds.maxWidth : null,
                padding: EdgeInsets.fromLTRB(
                  dialogue ? 11 : 2,
                  dialogue ? 8 : 11,
                  fit?.endPadding ?? 2,
                  dialogue ? 8 : 11,
                ),
                decoration: !dialogue
                    ? null
                    : BoxDecoration(
                        color: eink
                            ? Colors.white
                            : Color.lerp(
                                active
                                    ? const Color(0xff7ef1ff)
                                    : const Color(0xfff1ffff),
                                active
                                    ? const Color(0xff124566)
                                    : const Color(0xff33597a),
                                opacity,
                              )!.withValues(
                                alpha: active ? opacity : opacity * .38,
                              ),
                        borderRadius: BorderRadius.only(
                          topLeft: Radius.circular(right ? 16 : 5),
                          topRight: Radius.circular(right ? 5 : 16),
                          bottomLeft: const Radius.circular(16),
                          bottomRight: const Radius.circular(16),
                        ),
                        border: Border.all(
                          color: eink
                              ? widget.theme.ink
                              : active
                              ? const Color(0xff8ddbff).withValues(
                                  alpha: (opacity * 2.5).clamp(.18, .85),
                                )
                              : const Color(
                                  0xffdaefff,
                                ).withValues(alpha: opacity * .48),
                        ),
                      ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  widthFactor: fillWidth ? null : 1,
                  child: SizedBox(
                    width: fit?.width,
                    child: isDialogue
                        ? ReadAloudDialogueText(
                            key: ValueKey(cue.start),
                            paragraphKey: active ? _activeText : null,
                            text: text,
                            style: textStyle,
                            current: active,
                            advancing: widget.playing,
                            reveal: reveal,
                            precise: widget.precise,
                            end: active ? end : text.length,
                            eink: eink,
                            seek: _seek,
                          )
                        : Text(
                            text,
                            key: active ? _activeText : null,
                            style: textStyle,
                          ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      if (!isDialogue) {
        return Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 13 : 20,
            vertical: 1,
          ),
          child: bubble,
        );
      }
      if (!dialogue) {
        return Row(
          key: isDialogue && active ? _activeRow : null,
          children: [
            SizedBox(
              width: 20,
              child: active
                  ? _DialoguePlaybackIndicator(
                      playing: widget.playing,
                      color: accent,
                      eink: eink,
                    )
                  : null,
            ),
            Expanded(child: bubble),
          ],
        );
      }
      return Padding(
        key: active ? _activeRow : null,
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          textDirection: right ? TextDirection.rtl : TextDirection.ltr,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IconButton(
              tooltip: '查看$name的台词',
              onPressed: () => widget.onCharacter(name),
              padding: EdgeInsets.zero,
              icon: ReadAloudCharacterAvatar(
                name: name,
                art: widget.characterArt(name),
                style: widget.silhouetteStyle,
                eink: widget.theme == AudioPageTheme.eink,
                size: avatarSize,
                active: active,
                initialsFallback: true,
              ),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Column(
                crossAxisAlignment: right
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 5),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (right && active)
                          Padding(
                            padding: const EdgeInsets.only(right: 7),
                            child: _DialoguePlaybackIndicator(
                              playing: widget.playing,
                              color: accent,
                              eink: eink,
                            ),
                          ),
                        Flexible(
                          child: Text(
                            widget.thought(cue.line) ? '$name · 心声' : name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: accent.withValues(alpha: alpha),
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (!right && active)
                          Padding(
                            padding: const EdgeInsets.only(left: 7),
                            child: _DialoguePlaybackIndicator(
                              playing: widget.playing,
                              color: accent,
                              eink: eink,
                            ),
                          ),
                      ],
                    ),
                  ),
                  bubble,
                ],
              ),
            ),
          ],
        ),
      );
    }

    final transcript = NotificationListener<UserScrollNotification>(
      onNotification: (event) {
        if (event.direction != ScrollDirection.idle && _browsing == null) {
          setState(() => _browsing = center);
        }
        return false;
      },
      child: CustomScrollView(
        key: const ValueKey('audio-read-aloud-transcript'),
        controller: _scroll,
        center: _center,
        anchor: !isDialogue
            ? .28
            : reveal
            ? .61
            : .5,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverList.builder(
            itemCount: center,
            itemBuilder: (_, i) => row(center - 1 - i),
          ),
          SliverList.builder(
            key: _center,
            itemCount: count - center,
            itemBuilder: (_, i) => row(center + i),
          ),
        ],
      ),
    );
    return Stack(
      children: [
        if (widget.theme == AudioPageTheme.eink)
          transcript
        else
          ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0, .07, .93, 1],
              colors: [
                Colors.transparent,
                Colors.black,
                Colors.black,
                Colors.transparent,
              ],
            ).createShader(rect),
            child: transcript,
          ),
        if (_browsing != null)
          Positioned(
            right: 0,
            bottom: 0,
            child: FilledButton.tonalIcon(
              onPressed: _follow,
              style: FilledButton.styleFrom(
                backgroundColor: widget.theme == _night
                    ? const Color(0xff39291c)
                    : Colors.white,
                foregroundColor: widget.theme.ink,
              ),
              icon: const Icon(LucideIcons.locate, size: 16),
              label: const Text('回到当前句'),
            ),
          ),
      ],
    );
  }
}
