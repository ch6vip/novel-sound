// Listen Time reference (2026-12-30): prefetch, chapter prewarming and resume behavior.
// Copyright (c) 2026 Listen Time contributors. Upstream portions retain
// AGPL-3.0-or-later. See assets/licenses/listen-time/PORTING.md for scope.
import 'native_narration.dart';

import 'dart:convert';

import 'narration_checkpoint.dart';
import 'system_tts_file_synthesizer.dart';
import 'platform_channel.dart';
import 'platform_capabilities.dart';
import 'desktop_platform.dart';
import 'desktop_listening_volume.dart';
import 'linux_platform.dart';

import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show Float32List;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/media_item.dart';
import '../models/text_replacement_rule.dart';
import 'book_replacement_context.dart';
import 'text_replacement_engine.dart';
import 'text_replacement_store.dart';
import 'api_client.dart';
import 'app_log.dart';
import 'audio_playback_choice.dart';
import 'audio_preferences.dart';
import 'backend_transport.dart';
import 'book_cover_preferences.dart';
import 'chapter_cache_store.dart';
import 'chapter_text_formatter.dart';
import 'imported_book_store.dart';
import 'listening_session.dart';
import 'narration_sentence.dart';
import 'narration_scheduler.dart';
import 'narration_mode.dart';
import 'narration_roles.dart';
import 'read_aloud_cast_session.dart';
import 'read_aloud_plan_storyboard.dart';
import 'read_aloud_live_boards.dart';
import 'reader_ai_features.dart' show PortraitDestination;
import 'read_aloud_live_audio.dart';
import 'read_aloud_storyboard.dart';
import 'read_aloud_voice_parameters.dart';
import 'narration_mix.dart';
import 'read_aloud_online_music.dart';
import 'native_player.dart';
import 'ios_audio_session.dart';
import 'reader_style_store.dart';
import 'reader_chapter_order.dart';
import 'reader_history.dart';
import 'playback_clock.dart';
import 'reader_epub_document.dart';
import 'shuqi_reader_source.dart';
import 'library_store.dart';
import 'legado_http_tts_catalog.dart' show HttpTtsOption;
import 'legado_http_tts_rule.dart';
import 'read_aloud_casting.dart' show castingVoiceLabel;
import 'legado_http_tts_cache.dart';
import 'read_aloud_cache_settings.dart';
import 'read_aloud_cache_log.dart';
import 'read_aloud_playback_settings.dart';
import 'read_aloud_page_layout.dart';
import 'legado_http_tts_voice.dart';
import 'system_tts_voice_binding.dart';
import 'legado_http_tts_preview.dart';
import 'legado_http_tts_store.dart';
import 'legado_http_tts_synthesizer.dart';
import 'legado_tts_script.dart';
import 'legado_tts_speech_marks.dart';

class SystemTtsEngine {
  const SystemTtsEngine(this.package, this.label);
  final String package;
  final String label;
}

class SystemTtsVoice {
  const SystemTtsVoice({
    required this.name,
    required this.locale,
    required this.label,
    this.network = false,
    this.quality = 300,
  });

  final String name;
  final String locale;
  final String label;
  final bool network;
  final int quality;

  bool get isChinese {
    final lower = locale.toLowerCase();
    return lower.startsWith('zh') ||
        lower.startsWith('cmn') ||
        lower.startsWith('yue') ||
        lower.contains('hans') ||
        lower.contains('hant') ||
        lower.endsWith('-cn') ||
        lower.endsWith('_cn') ||
        lower.endsWith('-tw') ||
        lower.endsWith('-hk');
  }

  String get displayLabel {
    final base = label.trim().isNotEmpty ? label.trim() : name;
    return network ? '$base · 在线' : base;
  }

  static List<SystemTtsVoice> sortVoices(Iterable<SystemTtsVoice> voices) {
    final list = voices.toList();
    list.sort((a, b) {
      if (a.isChinese != b.isChinese) return a.isChinese ? -1 : 1;
      if (a.network != b.network) return a.network ? 1 : -1;
      if (a.quality != b.quality) return b.quality.compareTo(a.quality);
      return a.displayLabel.compareTo(b.displayLabel);
    });
    return List.unmodifiable(list);
  }
}

class SystemTts {
  static const _channel = AppMethodChannel('fqapp/system_tts');
  static const _events = AppEventChannel('fqapp/system_tts_events');
  static final events = _events.receiveBroadcastStream();

  static Future<T?> _call<T>(String method, [Object? arguments]) async {
    requireSystemTtsSupport();
    final pending = _channel.invokeMethod<T>(method, arguments);
    // Linux worker owns the operation until acknowledgement, including close.
    return isLinuxDesktop
        ? pending
        : pending.timeout(const Duration(seconds: 20));
  }

  static Future<({List<SystemTtsEngine> engines, String? defaultEngine})>
  engines() async {
    final data = await _call<Map<Object?, Object?>>('engines');
    return (
      engines: [
        for (final item in (data?['engines'] as List? ?? const []))
          if (item is Map)
            SystemTtsEngine(item['package'] as String, item['label'] as String),
      ],
      defaultEngine: data?['defaultEngine'] as String?,
    );
  }

  static Future<List<SystemTtsVoice>> voices({String? engine}) async {
    try {
      final raw = await _call<List<Object?>>('voices', {
        if (engine != null && engine.isNotEmpty) 'engine': engine,
      });
      final parsed = <SystemTtsVoice>[];
      final seen = <String>{};
      for (final item in raw ?? const []) {
        if (item is! Map) continue;
        final name = item['name']?.toString() ?? '';
        if (name.isEmpty || !seen.add(name)) continue;
        final locale = item['locale']?.toString() ?? '';
        final label = item['label']?.toString() ?? name;
        final network = item['network'] == true;
        final quality = item['quality'] is num
            ? (item['quality'] as num).toInt()
            : 300;
        parsed.add(
          SystemTtsVoice(
            name: name,
            locale: locale,
            label: label,
            network: network,
            quality: quality,
          ),
        );
      }
      return SystemTtsVoice.sortVoices(parsed);
    } on MissingPluginException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  static Future<int> initialize(SystemTtsPreferences prefs) async =>
      await _call<int>('initialize', {
        'engine': prefs.engine,
        'rate': prefs.rate,
        'pitch': prefs.safePitch,
        if (prefs.voice != null && prefs.voice!.isNotEmpty)
          'voice': prefs.voice,
        if (isLinuxDesktop && prefs.volume != null) 'volume': prefs.safeVolume,
      }) ??
      4000;

  /// Speaks [text] as utterance [id]. [queue] appends it behind the utterance
  /// already playing instead of cutting it off, which is what lets one sentence
  /// follow the previous one without a gap.
  static Future<void> speak(
    String text,
    String id, {
    bool queue = false,
    bool retryAfterIdle = false,
    Map<String, Object>? delivery,
  }) => _call<void>('speak', {
    'text': text,
    'id': id,
    'queue': queue,
    if (retryAfterIdle) 'retryAfterIdle': true,
    ...?delivery,
  });
  static Future<void> setVolume(double value) =>
      _call<void>('setVolume', {'volume': value});
  static Future<void> stop() => _call<void>('stop');

  /// Uses the same live rate control as the system media session.
  static Future<void> setRate(double rate) =>
      _call<void>('setRate', {'rate': rate.clamp(0.5, 5.0).toDouble()});

  static Future<void> setPitch(double pitch) =>
      _call<void>('setPitch', {'pitch': pitch.clamp(0.5, 2.0).toDouble()});

  static Future<void> setVoice(String? voice) =>
      _call<void>('setVoice', {'voice': voice});

  static Future<void> preview({
    required SystemTtsPreferences prefs,
    String text = '这是一段系统朗读试听，当前语速与音调已生效。',
  }) => _call<void>('preview', {
    'text': text,
    'engine': prefs.engine,
    'rate': prefs.rate,
    'pitch': prefs.safePitch,
    if (prefs.voice != null && prefs.voice!.isNotEmpty) 'voice': prefs.voice,
  });

  /// Stops the engine but **keeps** the audio focus: a pause must not abandon
  /// the focus, or the system never sends the GAIN that follows a call, and
  /// `focus_resume` can never bring the narration back.
  static Future<void> pause() => _call<void>('pause');
  static Future<void> shutdown() => _call<void>('shutdown');
  static Future<void> openSettings() => _call<void>('settings');

  static String errorMessage(Object error) => switch (error) {
    PlatformException(:final message) => message ?? '系统朗读失败，请检查引擎配置',
    MissingPluginException() => '当前平台不支持系统朗读',
    TimeoutException() => '朗读响应超时，请重试或更换引擎',
    StateError(:final message) => message,
    _ => '无法加载正文或朗读引擎，请重试',
  };
}

const Object _ttsPrefSentinel = Object();

class SystemTtsPreferences {
  const SystemTtsPreferences({
    this.engine,
    this.rate = 1,
    this.pitch = 1,
    this.voice,
    this.volume,
  });

  final String? engine;
  final double rate;
  final double pitch;
  final String? voice;

  /// 0..1 maps to libspeechd -100..100; null preserves the daemon default.
  final double? volume;

  double get safeRate => rate.isFinite ? rate.clamp(0.5, 5.0).toDouble() : 1.0;
  double get safePitch =>
      pitch.isFinite ? pitch.clamp(0.5, 2.0).toDouble() : 1.0;
  double get safeVolume =>
      volume?.isFinite == true ? volume!.clamp(0, 1).toDouble() : 1.0;

  SystemTtsPreferences copyWith({
    Object? engine = _ttsPrefSentinel,
    double? rate,
    double? pitch,
    Object? voice = _ttsPrefSentinel,
    Object? volume = _ttsPrefSentinel,
  }) => SystemTtsPreferences(
    engine: identical(engine, _ttsPrefSentinel)
        ? this.engine
        : engine as String?,
    rate: rate ?? this.rate,
    pitch: pitch ?? this.pitch,
    voice: identical(voice, _ttsPrefSentinel) ? this.voice : voice as String?,
    volume: identical(volume, _ttsPrefSentinel)
        ? this.volume
        : volume as double?,
  );

  static Future<SystemTtsPreferences> load() async {
    final sp = await SharedPreferences.getInstance();
    // Older exports may store whole-number sliders as integers. Read
    // defensively, without rewriting the user's original preferences.
    double? number(String key) {
      final raw = sp.get(key);
      return raw is num && raw.isFinite ? raw.toDouble() : null;
    }

    String? name(String key) {
      final raw = sp.get(key);
      return raw is String && raw.trim().isNotEmpty ? raw : null;
    }

    return SystemTtsPreferences(
      engine: name('system_tts_engine'),
      voice: name('system_tts_voice'),
      volume: number('system_tts_volume')?.clamp(0.0, 1.0).toDouble(),
      rate: number('system_tts_rate')?.clamp(0.5, 5.0).toDouble() ?? 1.0,
      pitch: number('system_tts_pitch')?.clamp(0.5, 2.0).toDouble() ?? 1.0,
    );
  }

  Future<void> save() async {
    final sp = await SharedPreferences.getInstance();
    if (engine == null || engine!.isEmpty) {
      await sp.remove('system_tts_engine');
    } else {
      await sp.setString('system_tts_engine', engine!);
    }
    if (voice == null || voice!.isEmpty) {
      await sp.remove('system_tts_voice');
    } else {
      await sp.setString('system_tts_voice', voice!);
    }
    await sp.setDouble('system_tts_rate', safeRate);
    await sp.setDouble('system_tts_pitch', safePitch);
    if (volume != null) await sp.setDouble('system_tts_volume', safeVolume);
  }
}

/// Builds the text the client TTS engines speak for one chapter: the chapter
/// title first, then the body paragraphs joined by '\n'.
///
/// The body has already had a leading title paragraph stripped by
/// [ChapterContent.withoutLeadingTitle], so a title that still matches the
/// first transformed body paragraph is not repeated (that paragraph is the
/// title the listener would hear anyway). A blank title contributes nothing.
/// [titleLength] is the length of the spoken title prefix inside [text] (0
/// when no separate title precedes the body); the character right after it is
/// the '\n' separator when a body follows.
({String text, int titleLength}) systemTtsSpokenText(
  String chapterTitle,
  List<ChapterBlock> bodyBlocks,
) {
  final paragraphs = bodyBlocks
      .whereType<ChapterParagraph>()
      .map((p) => p.text)
      .toList();
  final body = paragraphs.join('\n');
  final title = chapterTitle.trim();
  if (title.isEmpty) return (text: body, titleLength: 0);
  final firstBody = paragraphs
      .map((text) => text.trim())
      .firstWhere((text) => text.isNotEmpty, orElse: () => '');
  if (firstBody.isNotEmpty && chapterTitlesMatch(firstBody, title)) {
    return (text: body, titleLength: 0);
  }
  return (
    text: body.isEmpty ? title : '$title\n$body',
    titleLength: title.length,
  );
}

/// Length of the title prefix (the spoken title plus its '\n' separator)
/// that precedes the body in [systemTtsSpokenText] output, or 0 when the
/// body starts at offset 0.
int systemTtsTitlePrefixLength(
  String chapterTitle,
  List<ChapterBlock> bodyBlocks,
) {
  final spoken = systemTtsSpokenText(chapterTitle, bodyBlocks);
  if (spoken.titleLength <= 0) return 0;
  return spoken.text.length > spoken.titleLength ? spoken.titleLength + 1 : 0;
}

/// All sources are data/store references. No reader State or BuildContext is
/// retained when loading the following chapter after the reader has closed.
class SystemTtsBook {
  SystemTtsBook({
    required this.bookId,
    required this.title,
    this.coverUrl = '',
    required List<Chapter> chapters,
    required this.startIndex,
    required this.initialContent,
    this.outline,
    this.verifyEpubChapter,
    this.initialSourceOffset,
    this.startOffset = 0,
    this.localOnly = false,
    this.textLoader,
    this.refreshLoader,
    this.cache,
    TextReplacementSnapshot? replacementSnapshot,
    TextReplacementStore? replacementStore,
    this.replacementContext,
    this.displayResolver,
    this.historyStore,
  }) : replacementStore = replacementStore ?? TextReplacementStore.instance,
       replacementSnapshot =
           replacementSnapshot ??
           (replacementStore ?? TextReplacementStore.instance).snapshot,
       chapters = List.unmodifiable(chapters);

  final String bookId;
  final String title;

  /// 当前书的封面地址：交给 `ListenKeepAliveService` 当通知大图与媒体卡封面，
  /// 与听书走同一条通路（官方 `dn2/i.java` 的 `setLargeIcon`）。空串时退回
  /// 应用图标。
  final String coverUrl;

  final List<Chapter> chapters;
  final int startIndex;
  final ChapterContent initialContent;
  final EpubChapterIndex? outline;
  final Future<void> Function(String chapterId)? verifyEpubChapter;
  final int? initialSourceOffset;
  final int startOffset;
  final bool localOnly;
  final Future<String> Function(Chapter)? textLoader;
  final Future<ChapterContent> Function(Chapter, BackendRequest)? refreshLoader;
  // Reopening the original chapter or switching engines must not restore
  // the stale initial snapshot after an explicit refresh.
  final _refreshed = <String, ChapterContent>{};
  final ChapterCache? cache;
  final ReaderStore? historyStore;

  String get initialChapterId => chapters[startIndex].itemId;
  final TextReplacementSnapshot replacementSnapshot;
  final TextReplacementStore replacementStore;
  final TextReplacementContext? replacementContext;

  /// Optional final-display resolver shared with the reader. When present it
  /// must return a result whose `source` is [content] (the immutable original)
  /// and whose `content` is the AI/custom display text.
  final Future<TextReplacementResult> Function(
    ChapterContent content,
    Chapter chapter,
  )?
  displayResolver;

  Future<TextReplacementResult> loadDisplay(
    int index, {
    BackendRequest? request,
    TextReplacementCancellation? cancellation,
    bool refresh = false,
  }) async {
    final content = await load(index, request: request, refresh: refresh);
    final resolver = displayResolver;
    if (resolver != null) return resolver(content, chapters[index]);
    return TextReplacementEngine.instance.transform(
      source: content,
      chapterTitle: chapters[index].title,
      snapshot: replacementSnapshot,
      cancellation: cancellation,
      context:
          replacementContext ??
          bookReplacementContext(bookId: bookId, bookTitle: title),
      target: TextReplacementTarget.tts,
      includeTitle: false,
    );
  }

  Future<ChapterContent> load(
    int index, {
    BackendRequest? request,
    bool refresh = false,
  }) async {
    final chapter = chapters[index];
    // The reader loads the style store before creating this book. Narration
    // only reads its edits, including after the reader page has closed.
    final styles = ReaderStyleStore.instance;
    final edited = styles.chapterContentEdit(bookId, chapter.itemId);
    if (edited != null) return ChapterContent.fromCacheText(edited);
    if (refresh && refreshLoader != null) {
      final active = request ?? BackendRequest();
      final fresh = await refreshLoader!(chapter, active);
      if (active.isCancelled) throw BackendRequestAborted('已停止朗读');
      if (fresh.withoutLeadingTitle(chapter.title).isEmpty) {
        throw StateError('重新加载的章节正文为空');
      }
      _refreshed[chapter.itemId] = fresh;
      if (_refreshed.length > 4) {
        _refreshed.remove(
          _refreshed.keys.firstWhere(
            (id) => id != initialChapterId && id != chapter.itemId,
          ),
        );
      }
      return fresh;
    }
    if (_refreshed[chapter.itemId] case final refreshed?) return refreshed;
    if (chapter.itemId == initialChapterId) return initialContent;
    final loader = textLoader;
    // The offline reader injects its chapter cache and a loader that reports
    // missing downloads. Imported TXT/EPUB files own their text instead.
    if (localOnly &&
        (ImportedBookStore.isLocalBookId(bookId) ||
            (cache == null && shuqiBookIdFromReaderId(bookId) == null))) {
      if (loader == null) throw StateError('本地书籍正文不可用');
      return ChapterContent.fromCacheText(await loader(chapter));
    }
    try {
      final cached = await (cache ?? ChapterCacheStore.instance).read(
        bookId: bookId,
        chapterId: chapter.itemId,
      );
      if (cached != null) {
        final content = ChapterContent.fromCacheText(cached);
        if (!content.withoutLeadingTitle(chapter.title).isEmpty) return content;
      }
    } catch (_) {
      // Online novels retain their normal network fallback on a cache miss.
    }
    if (loader != null) {
      return ChapterContent.fromCacheText(await loader(chapter));
    }
    if (localOnly) throw StateError('本地书籍正文不可用');
    if (request?.isCancelled ?? false) throw BackendRequestAborted('已停止朗读');
    return ApiClient.instance.withCancellation(
      request ?? BackendRequest(),
      () => ApiClient.instance.chapterContent(chapter.itemId),
    );
  }

  static String plainText(ChapterContent content, String title) =>
      systemTtsSpokenText(
        title,
        content.withoutLeadingTitle(title).blocks,
      ).text;
}

class _LocalPlaybackFailure extends LegadoHttpTtsException {
  const _LocalPlaybackFailure(super.message, {super.cause});
}

// Note: .agents/notes/implemented/feature/2026-10-15-system-tts.md
// The scope serializes ownership. Generations cancel deferred loads/play, and
// utterance IDs reject late callbacks after pause, chapter changes or shutdown.
class SystemTtsPlayback extends ChangeNotifier with WidgetsBindingObserver {
  SystemTtsPlayback(
    this.book, {
    required this.beforePlay,
    required this.onStop,
    this.httpRule,
    this.restoreCheckpoint,
    NarrationCheckpointStore? checkpointStore,
    LegadoHttpTtsSynthesizer? httpSynthesizer,
    NativePlayer Function()? httpPlayerFactory,
    LegadoHttpTtsCache? httpCache,
    ReadAloudCacheSettings? cacheSettings,
    ReadAloudTaskLog? taskLog,
    ReadAloudPlaybackSettings? playbackSettings,
    this.httpPrewarmNextChapter = true,
    this.preparationTimeout = const Duration(seconds: 60),
    PlaybackClock? clock,
  }) : _checkpointStore =
           checkpointStore ??
           (book.historyStore == null ||
                   identical(book.historyStore, LibraryStore.instance)
               ? NarrationCheckpointStore.instance
               : null),
       _clock =
           clock ??
           PlaybackClock(
             readNative: isAndroidPlatform
                 ? NativePlayer.elapsedRealtime
                 : null,
           ),
       _httpCache = httpCache ?? _sharedHttpCache,
       cacheSettings = cacheSettings ?? ReadAloudCacheSettings.instance,
       taskLog = taskLog ?? ReadAloudTaskLog.instance,
       playbackSettings =
           playbackSettings ?? ReadAloudPlaybackSettings.instance,
       _httpSynthesizer = httpSynthesizer ?? LegadoHttpTtsSynthesizer(),
       _httpPlayerFactory =
           httpPlayerFactory ?? (() => NativePlayer(audioOnly: true)),
       index = book.startIndex,
       _chapters = book.chapters,
       _history = ReaderHistory(book.historyStore ?? LibraryStore.instance);

  final Map<String, dynamic>? restoreCheckpoint;
  final NarrationCheckpointStore? _checkpointStore;
  int? _checkpointOwner;
  bool _coldClipConsumed = false;
  bool _coldPaused = false;
  SystemTtsPreferences? _restoredPreferences;

  final Duration preparationTimeout;
  final PlaybackClock _clock;
  Timer? _preparationTimer;
  bool _preparationAborted = false;
  int? _outputGeneration;

  /// The play button tracks intent. Visual effects wait for a current engine
  /// callback, including when playWhenReady is true but output is suppressed.
  bool get outputStarted =>
      !closed &&
      wantPlay &&
      !loading &&
      !completed &&
      error == null &&
      _outputGeneration == _generation;

  void _outputChanged(bool playing) {
    final previous = outputStarted;
    _outputGeneration = playing ? _generation : null;
    if (!closed && previous != outputStarted) notifyListeners();
  }

  void _preparePlayback() {
    if (closed || _preparationTimer != null) return;
    _outputGeneration = null;
    _scheduler.transition(NarrationPhase.preparing);
    _preparationAborted = false;
    _preparationTimer = Timer(preparationTimeout, () {
      _preparationTimer = null;
      if (closed) return;
      _preparationFailed(TimeoutException('朗读准备超时，请重试'));
    });
  }

  void _preparedPlayback() {
    _preparationTimer?.cancel();
    _preparationTimer = null;
  }

  void _preparationFailed(Object failure) {
    if (closed) return;
    _preparedPlayback();
    _preparationAborted = true;
    // A non-responsive bridge/decoder must not strand pause, close or retry.
    // Generation checks still retire every late result from the old queues.
    _scheduler.retirePreparation();
    unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
    unawaited(_fail(failure));
  }

  // Claimed before asynchronous startup so every close path (including a
  // switch to another book) can stop this owner while the manifest loads.
  String? _attachingOwner;
  String? _nativeOwner;
  Directory? _nativePlan;
  Map<String, int> _nativeSourceIndices = const {};
  Map<String, dynamic>? _nativeDormantState;
  Timer? _nativePoll;
  bool _nativePolling = false;
  bool _nativeSleepHandoff = false;
  int _nativeSleepPending = 0;
  int _sleepRevision = 0;
  int _nativePreparation = 0;
  bool nativePreparing = false;
  String? nativePreparationProgress;
  bool get nativeBackground => _nativeOwner != null;
  bool get canPrepareNativeBackground =>
      isAndroidPlatform && !closed && !loading;

  void cancelNativePreparation() {
    if (nativePreparing) castSession.cancel();
    _planStoryboard?.cancel();
    ++_nativePreparation;
    _nativeExportRequest?.cancel();
    if (_nativeOwner != null) {
      unawaited(
        NativeNarration.channel
            .invokeMethod<void>('nativeNarrationCancelStart', {
              'owner': _nativeOwner,
            })
            .catchError((Object _) {}),
      );
    }
  }

  BackendRequest? _nativeExportRequest;
  ReadAloudPlanStoryboard? _planStoryboard;
  ReadAloudLiveBoards? _liveBoards;
  ReadAloudPlanStoryboard? _pendingBoardRecovery;
  Future<void>? _attachingBoards;
  Future<void>? _dormantPlay;
  int _nativeResumeRevision = 0;
  int _boardRevision = 0;
  String? nativeStoryboardStatus;

  void _releaseLiveBoards() {
    _attachingBoards = null;
    _dormantPlay = null;
    _pendingBoardRecovery?.dispose();
    _pendingBoardRecovery = null;
    _liveBoards?.close();
    _liveBoards = null;
    _boardRevision = 0;
    nativeStoryboardStatus = null;
  }

  Future<PortraitDestination?> planStoryboardDestination() async {
    if (closed || _roles?.enabled != true) return null;
    return ReadAloudPlanStoryboard.available(book.bookId);
  }

  final Set<String> _nativeHttpSources = {};

  /// Resolve chapter sources once. Scripted voices defer expiring requests to
  /// the service's own script runner. No audio is synthesized during export.
  Future<void> prepareNativeBackground({
    bool autoplay = true,
    PortraitDestination? castDestination,
    PortraitDestination? storyboardDestination,
    bool storyboardOnDemand = false,
    bool resumeStoryboard = false,
    ConfirmStoryboardWindows? confirmStoryboardWindows,
  }) async {
    if (nativePreparing || closed || !isAndroidPlatform) return;

    final castRevision = castSession.grantRevision;
    if (nativeBackground) {
      await _nativeCommand(autoplay ? 'play' : 'pause');
      return;
    }
    await pause();
    if (nativePreparing || closed || nativeBackground) return;
    final preparation = ++_nativePreparation;
    nativePreparing = true;
    nativePreparationProgress = '正在准备章节文本';
    notifyListeners();
    Directory? prepared;
    bool cancelled() => closed || preparation != _nativePreparation;
    final owner = 'native_${DateTime.now().microsecondsSinceEpoch}';
    final startIndex = index;
    final startOffset = _spokenBase + (_httpPaused?.range.start ?? _offset);
    var positionMs = _httpPaused?.position.inMilliseconds ?? 0;
    try {
      final live = storyboardOnDemand && storyboardDestination != null;
      if (storyboardDestination != null) {
        _planStoryboard = ReadAloudPlanStoryboard(
          book.bookId,
          storyboardDestination,
          live ? null : confirmStoryboardWindows,
          recoverable: live && resumeStoryboard,
        );
      }
      await cacheSettings.load();
      await playbackSettings.load();
      final voicePreferences = _voicePreferences ??=
          await SharedPreferences.getInstance();
      _thoughtEnabled = voicePreferences.get(_thoughtKey) != false;
      final root = await NativeNarration.channel.invokeMethod<String>(
        'nativeNarrationRoot',
      );
      if (root == null) throw StateError('当前 Android 版本不支持独立后台朗读');
      final prefs = _ready
          ? _systemDefaults
          : await SystemTtsPreferences.load();
      final defaultEngine =
          prefs.engine ?? (await SystemTts.engines()).defaultEngine;
      final entries = List<Chapter>.of(_chapters);
      final sourceIndices = {
        for (final entry in entries)
          entry.itemId: ReaderChapterOrder.instance.indexOfChapter(
            book.chapters,
            entry.itemId,
          ),
      };
      final approval = _planStoryboard;
      final recipes = _nativeChapterRecipes(
        owner: owner,
        entries: entries,
        prefs: prefs,
        defaultEngine: defaultEngine,
        startIndex: startIndex,
        cancelled: cancelled,
        approval: approval,
        live: live,
        castRevision: castRevision,
        castDestination: castDestination,
        confirmStoryboardWindows: confirmStoryboardWindows,
      );
      prepared = await NativeNarrationPlanWriter.write(
        root: Directory(root),
        owner: owner,
        count: entries.length,
        metadata: {
          'bookId': book.bookId,
          'title': book.title,
          'cover': book.coverUrl,
          'httpRuleId': httpRule?.id,
          'httpSourceIds': recipes.sources,
          if (live && resumeStoryboard) 'checkBoardRecovery': true,
          'httpSources': recipes.snapshots,
          'scriptSettings': recipes.settings,
          'preferences': {
            'engine': prefs.engine,
            'voice': prefs.voice,
            'rate': prefs.safeRate,
            'pitch': prefs.safePitch,
          },
          'playbackOptions': _nativePlaybackOptions,
          'chapters': [
            for (final entry in entries)
              {
                'id': entry.itemId,
                'title': entry.title,
                'sourceIndex': sourceIndices[entry.itemId],
              },
          ],
        },
        cancelled: cancelled,
        progress: (done, total) {
          if (!cancelled()) {
            nativePreparationProgress = '已准备 $done / $total 章';
            notifyListeners();
          }
        },
        chapter: recipes.export,
      );
      final hasDeferredChapters = recipes.finish();
      if (cancelled()) throw StateError('准备已取消');
      _validateNativeSources(
        jsonDecode(await File('${prepared.path}/manifest.json').readAsString())
            as Map,
      );
      final currentChapter =
          jsonDecode(
                await File('${prepared.path}/$startIndex.json').readAsString(),
              )
              as Map;
      final clips = currentChapter['clips'] as List;
      final startClip = _nativeClipAt(clips, startOffset);
      final currentKey = startClip < clips.length
          ? clips[startClip]['key'] as String
          : null;
      final pausedClip = _httpPaused?.clip;
      if (pausedClip?.isValid == true &&
          currentKey != null &&
          pausedClip!.file.uri.pathSegments.last.startsWith('$currentKey.')) {
        final cache = await NativeNarration.channel.invokeMethod<String>(
          'nativeNarrationCacheRoot',
        );
        if (cache != null) {
          final temporary = File('$cache/$owner.part');
          try {
            await pausedClip.file.copy(temporary.path);
            final system = clips[startClip]['recipe']['kind'] == 'system';
            if (pausedClip.isValid &&
                (system
                    ? await SystemTtsFileSynthesizer.validateFile(temporary)
                    : await temporary.length() > 0)) {
              await temporary.rename('$cache/$currentKey');
            } else {
              positionMs = 0;
            }
          } on FileSystemException {
            // The OS may reclaim the paused file during export. Rebuild the
            // current clip natively without carrying an unrelated time offset.
            positionMs = 0;
          } finally {
            try {
              if (await temporary.exists()) await temporary.delete();
            } on FileSystemException {
              // The native cache also removes abandoned .part files on startup.
            }
          }
        } else {
          positionMs = 0;
        }
      } else {
        positionMs = 0;
      }
      if (cancelled()) throw StateError('准备已取消');
      await beforePlay();
      if (cancelled()) throw StateError('准备已取消');
      // Stop the retained-engine service before the native service requests focus.
      // Suppress any late UI notification refresh from resurrecting it.
      _nativeOwner = owner;
      await _syncReadAloudNativePolicy();
      await _scheduler.notificationReady;
      await NativePlayer.stopListenForeground(owner: _mediaOwner);
      if (hasDeferredChapters && approval != null) {
        await approval.enableRecovery(owner);
        if (cancelled() || approval.cancelled) throw StateError('分镜准备已取消');
        _planStoryboard = null;
        _liveBoards = ReadAloudLiveBoards(
          owner: owner,
          plan: prepared,
          count: entries.length,
          approval: approval,
          cancelCasting: castSession.cancel,
          build: recipes.rebuild,
        );
        await _liveBoards!.attach(book.bookId);
        if (cancelled()) throw StateError('准备已取消');
      }
      await _startNativePlan(
        prepared.path,
        chapter: startIndex,
        clip: startClip,
        positionMs: positionMs,
        autoplay: autoplay,
      );
      if (cancelled()) {
        await NativeNarration.command(owner, 'stop');
        throw StateError('准备已取消');
      }
      _systemDefaults = prefs;
      _engine = isHttpTts ? 'http:${httpRule!.id}' : prefs.engine;
      _voice = isHttpTts ? null : prefs.voice;
      _rate = prefs.safeRate;
      _pitch = prefs.safePitch;
      _fileDefaultEngine = defaultEngine;
      _systemFileSynthesis = true;
      _maxLength = 300;
      _ready = true;
      _expression = 2;
      _nativePlan = prepared;
      _nativeSourceIndices = Map.unmodifiable(sourceIndices);
      _lastPath = '独立后台朗读';
      _httpPaused?.clip.release();
      _httpPaused = null;
      _logical = null;
      _spokenBase = 0;
      _cancelSleepTimers();
      _preparedPlayback();
      await _pollNative();
      _nativePoll?.cancel();
      _nativePoll = Timer.periodic(
        const Duration(milliseconds: 500),
        (_) => unawaited(_pollNative()),
      );
      // All directories here are generated immutable plans, not source books.
      try {
        await for (final entry in Directory(root).list()) {
          if (entry is Directory &&
              entry.uri.pathSegments.where((s) => s.isNotEmpty).last != owner &&
              RegExp(r'^native_[0-9]+$').hasMatch(
                entry.uri.pathSegments.where((s) => s.isNotEmpty).last,
              )) {
            try {
              await entry.delete(recursive: true);
            } catch (_) {}
          }
        }
      } catch (_) {}
    } catch (_) {
      _releaseLiveBoards();
      _nativeOwner = null;
      if (prepared != null && await prepared.exists()) {
        await prepared.delete(recursive: true);
      }
      rethrow;
    } finally {
      _planStoryboard?.dispose();
      _planStoryboard = null;
      _nativeExportRequest = null;
      nativePreparing = false;
      nativePreparationProgress = null;
      if (!closed) notifyListeners();
    }
  }

  // Export and cold continuation must use the same cue and source builder.
  // The restored builder can only operate on chapters already on disk.
  ({
    Future<Map<String, dynamic>> Function(int) export,
    LiveChapterBuilder rebuild,
    List<String> sources,
    Map<String, Object> snapshots,
    Map<String, Object> settings,
    bool Function() finish,
  })
  _nativeChapterRecipes({
    required String owner,
    required List<Chapter> entries,
    required SystemTtsPreferences prefs,
    required String? defaultEngine,
    required int startIndex,
    required bool Function() cancelled,
    required ReadAloudPlanStoryboard? approval,
    required bool live,
    Object? castRevision,
    PortraitDestination? castDestination,
    ConfirmStoryboardWindows? confirmStoryboardWindows,
  }) {
    final pageLayout = _readAloudPageLayout;
    final usedSources = <String>[];
    final sourceSnapshots = <String, Object>{};
    final scriptSettings = <String, Object>{};

    var confirmDeferred = confirmStoryboardWindows;
    var hasDeferredChapters = false;
    Future<Map<String, dynamic>> buildChapter(
      int number, {
      Map<String, dynamic>? saved,
      LiveBoardTask? liveTask,
      String? previousTail,
      bool Function()? active,
    }) async {
      bool current() => active?.call() ?? !cancelled();
      final entry = entries[number];
      final sourceIndex = book.chapters.indexWhere(
        (c) => c.itemId == entry.itemId,
      );
      late final String text;
      late final String content;
      late final int titleEnd;
      late final Iterable<String> paragraphs;
      if (saved == null) {
        final request = _nativeExportRequest = BackendRequest();
        final display = await book
            .loadDisplay(sourceIndex, request: request)
            .timeout(
              const Duration(seconds: 30),
              onTimeout: () {
                request.cancel();
                throw TimeoutException('章节准备超时');
              },
            );
        if (!current()) throw StateError('准备已取消');
        final blocks = display.bodyBlocks(entry.title);
        final spoken = systemTtsSpokenText(entry.title, blocks);
        text = spoken.text;
        titleEnd = spoken.titleLength > 0 && spoken.titleLength < text.length
            ? spoken.titleLength + 1
            : 0;
        content = display.source.toCacheText();
        paragraphs = blocks.whereType<ChapterParagraph>().map((p) => p.text);
      } else {
        if (saved['id'] != entry.itemId || !current()) {
          throw StateError('分镜任务已变化');
        }
        text = saved['text'] as String;
        titleEnd = saved['titleEnd'] as int;
        content = saved['sourceContent'] as String;
        paragraphs = text.substring(titleEnd).split('\n');
      }
      final engine = isHttpTts ? 'http:${httpRule!.id}' : prefs.engine;
      Future<NarrationRoles> loadScript() async {
        final roles = NarrationRoles(
          book.bookId,
          entry.itemId,
          text,
          engine,
          position: (chapter: sourceIndex, base: 0),
        );
        await roles.load(originalId: entry.itemId);
        return roles;
      }

      var script = await loadScript();
      final deferred =
          live && saved == null && script.enabled && script.storyboard == null;
      final boards = deferred ? null : approval;
      if (deferred) {
        hasDeferredChapters = true;
        await approval!.confirmDeferred(
          roles: script,
          title: entry.title.isEmpty ? '第 ${number + 1} 章' : entry.title,
          performanceFields: _performanceFields(script),
          confirm: confirmDeferred,
          current: current,
        );
      }
      if (boards != null &&
          await boards.prepare(
            roles: script,
            title: entry.title,
            paragraphs: paragraphs,
            previousTail: previousTail,
            deferred: saved != null,
            onSend: liveTask?.onSend,
            performanceFields: _performanceFields(script),
            current: current,
            onRequest: () {
              if (saved != null) return;
              nativePreparationProgress =
                  '正在为第 ${number + 1} / ${entries.length} 章生成分镜';
              notifyListeners();
            },
          )) {
        if (!current()) throw StateError('准备已取消');
        script = await loadScript();
      }
      if (!deferred &&
          castDestination != null &&
          script.enabled &&
          script.castingTargets.isNotEmpty &&
          current()) {
        if (saved == null) {
          nativePreparationProgress =
              '正在为第 ${number + 1} / ${entries.length} 章选音';
          notifyListeners();
        }
        final assigned = await castSession.prepare(
          roles: script,
          confirmedPlanDestination: castDestination,
          current: () =>
              current() &&
              castSession.grantRevision == castRevision &&
              castSession.destination == castDestination,
          reload: loadScript,
          catalogue: castingOptions,
          speakers: castingSpeakers,
        );
        if (!current()) throw StateError('准备已取消');
        script = assigned ?? await loadScript();
      }
      if (!current()) throw StateError('准备已取消');
      final pagesWithTitle = pageLayout == null
          ? const <ReadAloudPageRange>[]
          : _layoutReadAloudChapter(
              pageLayout,
              text: text,
              titleEnd: titleEnd,
              roles: script,
              maxLength: 300,
              trailerAllowance: 16,
              skipTitle: false,
              activeOffset: number == startIndex ? pageLayout.activeOffset : 0,
            );
      final pagesWithoutTitle = pageLayout == null || titleEnd == 0
          ? pagesWithTitle
          : _layoutReadAloudChapter(
              pageLayout,
              text: text,
              titleEnd: titleEnd,
              roles: script,
              maxLength: 300,
              trailerAllowance: 16,
              skipTitle: true,
              activeOffset: number == startIndex
                  ? pageLayout.activeOffset
                  : titleEnd,
            );
      final pages = playbackSettings.skipChapterTitle
          ? pagesWithoutTitle
          : pagesWithTitle;
      final clips = <Map<String, dynamic>>[];
      final chapterSources = <String>{};
      for (var cursor = 0; cursor < text.length;) {
        final sentence = nextNarrationCue(
          text,
          cursor,
          maxLength: 300,
          trailerAllowance: 16,
          roles: script,
          voice: isHttpTts ? null : prefs.voice,
        );
        if (sentence == null) break;
        var end = sentence.end;
        if (titleEnd > sentence.start && titleEnd < end) end = titleEnd;
        if (playbackSettings.readByPage) {
          for (final page in pages) {
            if (page.end > sentence.start && page.end < end) end = page.end;
          }
        }
        final voice = sentence.voice;
        final piece = speechInput(text.substring(sentence.start, end));
        final delivery = _delivery(
          piece,
          sentence.line,
          voice,
          script: script,
          rateOverride: prefs.safeRate,
          pitchOverride: prefs.safePitch,
          filePlayback: true,
          preferences: prefs,
        );
        Map<String, dynamic> recipe;
        String key;
        if (_voiceIsHttp(voice)) {
          final rule = _resolveHttpVoice(
            voice,
          ).forExpression(script.expressionAt(sentence.start));
          if (!usedSources.contains(rule.id) && chapterSources.add(rule.id)) {
            final url = rule.validate().url.toString();
            final allowed = await NativeNarration.channel.invokeMethod<bool>(
              'nativeNarrationAllowsUrl',
              {'url': url},
            );
            if (allowed == false) {
              throw StateError(
                'Android 网络策略不允许此 HTTP 地址独立后台播放，请使用 HTTPS 服务或继续原朗读模式',
              );
            }
            if (!current()) throw StateError('准备已取消');
            final source = httpSources.firstWhere(
              (source) => source.id == rule.id,
            );
            if (source.script.isNotEmpty && !source.scriptAllowed) {
              throw StateError('朗读脚本未授权');
            }
            _nativeHttpSources.add(rule.id);
            final snapshot = source.toJson();
            if (liveTask == null ||
                !await liveTask.containsSource(rule.id, snapshot)) {
              if (!current()) throw StateError('准备已取消');
              final settings = source.script.isEmpty
                  ? null
                  : await LegadoTtsScript.backgroundSettings(
                      source,
                      cancellation:
                          liveTask?.cancellation ??
                          (_nativeExportRequest = BackendRequest()),
                    );
              if (!current() || !httpSources.contains(source)) {
                throw StateError('音源或分镜任务已变化');
              }
              if (liveTask != null) {
                liveTask.register(rule.id, snapshot, settings);
              } else {
                if (settings != null) scriptSettings[rule.id] = settings;
                sourceSnapshots[rule.id] = snapshot;
                usedSources.add(rule.id);
              }
            }
          }
          final rate =
              (delivery?['roleRate'] as num?)?.toDouble() ?? prefs.safeRate;
          recipe = {
            'kind': 'http',
            if (rule.requestBudget case final budget?) ...{
              'budgetSource': rule.id,
              'budgetCount': budget.count,
              'budgetMilliseconds': budget.milliseconds,
            },
            'text': LegadoHttpTtsSynthesizer.normalizeSpeakText(piece),
            if (rule.script.isEmpty)
              ...LegadoHttpTtsSynthesizer.prepareRequest(
                rule: rule,
                text: piece,
                rate: rate,
              )
            else ...{
              'scriptSource': rule.id,
              'scriptRate': rate,
              'tone': rule.selectedToneId,
              'emotion': rule.selectedEmotionTag,
              'expression': rule.expression,
            },
            'playbackRate': rule.validate().usesSpeakSpeed ? 1.0 : rate,
            'playbackPitch': delivery?['rolePitch'] ?? 1.0,
            'volume': delivery?['roleVolume'] ?? 1.0,
            'balance': script.enabled && script.balance,
            'thoughtRate': rate,
            'voiceGain': delivery?['voiceGain'] ?? 1.0,
          };
          if (recipe['method'] == 'GET' && recipe['body'] != null) {
            throw StateError('带正文的 GET 规则暂不支持独立后台模式，请继续使用原朗读模式');
          }
          key = LegadoHttpTtsCache.key(rule, piece, rate);
        } else {
          final ref = SystemTtsVoiceBinding.isEncoded(voice)
              ? SystemTtsVoiceBinding.decode(voice!)
              : SystemTtsVoiceBinding(voice: voice);
          final engine = ref.engine ?? defaultEngine;
          final name = ref.voice ?? (ref.engine == null ? prefs.voice : null);
          final rate =
              (delivery?['roleRate'] as num?)?.toDouble() ?? prefs.safeRate;
          final pitch =
              (delivery?['rolePitch'] as num?)?.toDouble() ?? prefs.safePitch;
          recipe = {
            'kind': 'system',
            'text': piece,
            'engine': engine,
            'voice': name,
            'rate': rate,
            'pitch': pitch,
            'volume': delivery?['roleVolume'] ?? 1.0,
            'balance': script.enabled && script.balance,
            'thoughtRate': rate,
            'voiceGain': delivery?['voiceGain'] ?? 1.0,
          };
          key = SystemTtsFileSynthesizer.key(
            text: piece,
            engine: engine,
            voice: name,
            rate: rate,
            pitch: pitch,
          );
        }
        recipe['thought'] =
            script.enabled &&
            script.kindAt(sentence.line) == SpeechKind.thought;
        clips.add({
          'key': key,
          'start': sentence.start,
          'end': end,
          'recipe': recipe,
        });
        cursor = end;
      }
      return {
        'id': entry.itemId,
        'title': entry.title,
        'text': text,
        'titleEnd': titleEnd,
        'pageRanges': pageLayout == null && saved != null
            ? saved['pageRanges']
            : [
                for (final page in pages)
                  {'start': page.start, 'end': page.end},
              ],
        'pageRangesWithTitle': pageLayout == null && saved != null
            ? saved['pageRangesWithTitle']
            : [
                for (final page in pagesWithTitle)
                  {'start': page.start, 'end': page.end},
              ],
        'pageRangesWithoutTitle': pageLayout == null && saved != null
            ? saved['pageRangesWithoutTitle']
            : [
                for (final page in pagesWithoutTitle)
                  {'start': page.start, 'end': page.end},
              ],
        'sourceContent': content,
        if (deferred) 'needsStoryboard': true,
        'clips': clips,
      };
    }

    return (
      export: (number) => buildChapter(number),
      rebuild: (number, data, previous, active, task) => buildChapter(
        number,
        liveTask: task,
        saved: data,
        previousTail: previous,
        active: () => active() && !closed && _nativeOwner == owner,
      ),
      sources: usedSources,
      snapshots: sourceSnapshots,
      settings: scriptSettings,
      finish: () {
        confirmDeferred = null;
        return hasDeferredChapters;
      },
    );
  }

  void _validateNativeSources(Map manifest) {
    final rootId = manifest['httpRuleId'];
    if (rootId != null &&
        rootId != LegadoHttpTtsStore.instance.selectedRule?.id) {
      throw StateError('默认 HTTP 音源已改变，请重新准备');
    }
    final ids = manifest['httpSourceIds'] as List? ?? const [];
    final sources = manifest['httpSources'] as Map? ?? const {};
    for (final id in ids) {
      final source = LegadoHttpTtsStore.instance.rules
          .where((s) => s.id == id)
          .firstOrNull;
      if (source == null ||
          (source.script.isNotEmpty && !source.scriptAllowed) ||
          jsonEncode(source.toJson()) != jsonEncode(sources[id])) {
        throw StateError('原生计划中的 HTTP 音源已修改，请重新准备');
      }
    }
    _nativeHttpSources.addAll(ids.cast<String>());
  }

  Future<bool> _attachExistingNative({required bool liveOnly}) async {
    String? attachedOwner;
    try {
      final active = await NativeNarration.snapshot();
      if (closed ||
          _closeFuture != null ||
          (liveOnly &&
              !NarrationCheckpointStore.matchesLiveSession(
                restoreCheckpoint!,
                active,
              ))) {
        return false;
      }
      if (active?['bookId'] == book.bookId) {
        attachedOwner = active?['owner'] as String?;
        // A reader-initiated attach may have no checkpoint. From this point
        // an explicit close must target the service we actually observed.
        _attachingOwner = attachedOwner;
      }
      if (active != null && active['bookId'] != book.bookId) {
        await NativeNarration.command(active['owner'] as String, 'stop');
      }
      final saved = restoreCheckpoint;
      final path = active?['bookId'] == book.bookId
          ? active!['plan'] as String?
          : saved?['nativePlan'] as String?;
      if (path == null) return false;
      final directory = Directory(path);
      final manifest =
          jsonDecode(await File('$path/manifest.json').readAsString()) as Map;
      if (manifest['bookId'] != book.bookId || closed || _closeFuture != null) {
        return false;
      }
      if (liveOnly && manifest['owner'] != attachedOwner) return false;
      _validateNativeSources(manifest);
      final settings = manifest['preferences'] as Map?;
      _systemDefaults = SystemTtsPreferences(
        engine: settings?['engine'] as String?,
        voice: settings?['voice'] as String?,
        rate: (settings?['rate'] as num?)?.toDouble() ?? 1,
        pitch: (settings?['pitch'] as num?)?.toDouble() ?? 1,
      );
      _engine = isHttpTts ? 'http:${httpRule!.id}' : _systemDefaults.engine;
      _voice = isHttpTts ? null : _systemDefaults.voice;
      _rate = _systemDefaults.safeRate;
      _pitch = _systemDefaults.safePitch;
      _ready = true;
      _systemFileSynthesis = true;
      _maxLength = 300;
      _expression = 2;
      _nativePlan = directory;
      _nativeSourceIndices = {
        for (final c in manifest['chapters'] as List)
          if (c['sourceIndex'] is int && (c['sourceIndex'] as int) >= 0)
            c['id'] as String: c['sourceIndex'] as int,
      };
      _lastPath = '独立后台朗读';
      _nativeOwner = manifest['owner'] as String;
      _attachingOwner = null;
      _chapters = [
        for (final c in manifest['chapters'] as List)
          Chapter(
            itemId: c['id'] as String,
            title: c['title'] as String,
            volumeName: '',
          ),
      ];
      _logical = null;
      _spokenBase = 0;
      if (active?['owner'] == _nativeOwner) {
        _preparedPlayback();
        await _pollNative();
        if (closed || _nativeOwner == null) return true;
      } else {
        final position =
            jsonDecode(await File('$path/position.json').readAsString()) as Map;
        if (_mix.localEnabled) await _restoreNativeMixIndex(path);
        _nativeDormantState = {
          'chapter': position['chapter'],
          'clip': position['clip'],
          'positionMs': position['positionMs'],
        };
        if (manifest['checkBoardRecovery'] == true && !closed) {
          try {
            final pending = await ReadAloudPlanStoryboard.recover(
              book.bookId,
              manifest['owner'] as String,
            );
            if (closed ||
                _nativeOwner != manifest['owner'] ||
                _nativeDormantState == null) {
              pending?.dispose();
            } else {
              _pendingBoardRecovery = pending;
              if (pending != null) nativeStoryboardStatus = '续播时继续生成缺失分镜';
            }
          } catch (e) {
            AppLog.w('read-aloud', '无法恢复分镜授权，保留原配音（${e.runtimeType}）');
          }
        }
        if (closed || _nativeOwner != manifest['owner']) return false;
        await _loadDormantChapter();
        if (closed || _nativeOwner == null) return true;
      }
      await _syncReadAloudNativePolicy();
      if (closed || _closeFuture != null || _nativeOwner == null) return true;
      _nativePoll?.cancel();
      _nativePoll = Timer.periodic(
        const Duration(milliseconds: 500),
        (_) => unawaited(_pollNative()),
      );
      return true;
    } catch (_) {
      if (!liveOnly && attachedOwner != null) {
        await NativeNarration.command(attachedOwner, 'stop');
      }
      _releaseLiveBoards();
      _nativeOwner = null;
      _ready = false;
      _systemFileSynthesis = false;
      _nativePlan = null;
      _nativeDormantState = null;
      return false;
    }
  }

  Future<void> _loadDormantChapter() async {
    final state = _nativeDormantState!;
    final chapterIndex = state['chapter'] as int;
    final data =
        jsonDecode(
              await File(
                '${_nativePlan!.path}/$chapterIndex.json',
              ).readAsString(),
            )
            as Map;
    if (closed ||
        _closeFuture != null ||
        !identical(state, _nativeDormantState)) {
      return;
    }
    index = chapterIndex;
    _text = data['text'] as String;
    _spokenTitleLength = _nativeTitleLength(data, _text);
    _readAloudPages = _nativePages(data, _text);
    final clips = data['clips'] as List;
    final n = state['clip'] as int;
    final clip = n < clips.length ? clips[n] as Map : null;
    completed = n >= clips.length;
    _offset = clip?['start'] as int? ?? _text.length;
    _pieceStart = _offset;
    _pieceEnd = clip?['end'] as int? ?? _offset;
    wantPlay = false;
    loading = false;
    _coldPaused = true;
    _publish(notification: false);
  }

  /// Carry the remaining deadline with the start request, before native audio
  /// can run. A timer edited during readiness is applied before the first poll.
  Future<void> _startNativePlan(
    String path, {
    required int chapter,
    required int clip,
    required int positionMs,
    bool autoplay = true,
  }) async {
    _nativeSleepHandoff = true;
    try {
      await _clock.synchronize();
      final revision = _sleepRevision;
      await NativeNarration.start(
        path,
        chapter: chapter,
        clip: clip,
        positionMs: positionMs,
        autoplay: autoplay,
        sleepRemainingMs: _sleepChoice.minutes == null
            ? null
            : sleepRemaining?.inMilliseconds ?? 0,
        sleepChapter: _sleepChoice.chapters == null
            ? -1
            : chapter + _sleepChoice.chapters!,
        options: {
          ..._nativePlaybackOptions,
          if (_liveBoards case final worker?) 'boardSession': worker.owner,
        },
      );
      _startedMixPlan = path;
      if (revision != _sleepRevision) await _sendNativeSleep(poll: false);
    } finally {
      _nativeSleepHandoff = false;
    }
  }

  Future<void> _sendNativeSleep({bool poll = true}) async {
    final owner = _nativeOwner;
    if (owner == null || closed) return;
    ++_nativeSleepPending;
    try {
      await NativeNarration.command(
        owner,
        'sleep',
        chapter: _sleepChoice.chapters == null
            ? -1
            : index + _sleepChoice.chapters!,
        positionMs: _sleepChoice.minutes == null
            ? -1
            : sleepRemaining?.inMilliseconds ?? 0,
      );
    } finally {
      --_nativeSleepPending;
    }
    if (poll) await _pollNative();
  }

  void _syncNativeSleep(Map<String, dynamic> state) {
    final remaining = state['sleepRemainingMs'];
    final target = state['sleepChapter'];
    if (remaining is! num || target is! num) return;
    if (remaining > 0) {
      // Preserve the selected label in this UI; a recreated UI displays the
      // rounded remaining minutes and always uses the precise native deadline.
      _sleepChoice = SleepTimerChoice.minutes(
        _sleepChoice.minutes ?? (remaining / 60000).ceil(),
      );
      _sleepDeadline = _clock.now + remaining.toInt();
    } else if (target.toInt() > index) {
      _sleepChoice = SleepTimerChoice.chapters(target.toInt() - index);
      _sleepDeadline = null;
    } else {
      _sleepChoice = const SleepTimerChoice.off();
      _sleepDeadline = null;
    }
  }

  Future<void> _pollNative() async {
    if (_nativePolling ||
        !nativeBackground ||
        closed ||
        _nativeDormantState != null) {
      return;
    }
    _nativePolling = true;
    final owner = _nativeOwner;
    final sleepRevision = _sleepRevision;
    try {
      await _clock.synchronize();
      final state = await NativeNarration.snapshot();
      if (closed || owner != _nativeOwner) return;
      if (state == null || state['owner'] != _nativeOwner) {
        wantPlay = false;
        loading = false;
        _nativePoll?.cancel();
        _nativePoll = null;
        _releaseLiveBoards();
        _nativeOwner = null;
        _nativeMixAvailable = false;
        _ready = false;
        _systemFileSynthesis = false;
        _publish(notification: false);
        onStop();
        return;
      }
      _liveBoards?.sync(state);
      nativeStoryboardStatus =
          state['boardWarning'] as String? ??
          (state['boardChapter'] is int
              ? '正在生成第 ${(state['boardChapter'] as int) + 1} 章分镜'
              : null);
      final revision = state['boardRevision'] as int? ?? 0;
      if (_boardRevision != revision) {
        _boardRevision = revision;
        _roles = null;
      }
      _nativeMixAvailable = state.containsKey('mixError');
      if (_nativeMixAvailable) {
        _readNativeMix(state);
      }
      final next = _chapters.indexWhere((c) => c.itemId == state['chapterId']);
      final chapterChanged = next >= 0 && next != index;
      if (next >= 0) index = next;
      final changed = chapterChanged || _text != state['text'];
      _text = state['text'] as String? ?? '';
      if (changed) {
        _roles = null;
        _displayContent = null;
        _spokenTitleLength = _nativeTitleLength(state, _text);
        _readAloudPages = _nativePages(state, _text);
      }
      _spokenTitleLength = _nativeTitleLength(state, _text);
      if (_readAloudPages.isEmpty && _readAloudPageLayout == null) {
        _readAloudPages = _nativePages(state, _text);
      }
      _offset = state['offset'] as int? ?? state['start'] as int? ?? 0;
      _pieceStart = state['start'] as int? ?? _offset;
      _pieceEnd = state['end'] as int? ?? _offset;
      wantPlay = state['wantPlay'] == true;
      loading = state['loading'] == true;
      _outputGeneration = state['playing'] == true ? _generation : null;
      completed = state['ended'] == true;
      error = state['error'] as String?;
      if (!nativePreparing &&
          !_nativeSleepHandoff &&
          _nativeSleepPending == 0 &&
          sleepRevision == _sleepRevision) {
        _syncNativeSleep(state);
      }
      if (_roles == null && _text.isNotEmpty) {
        final text = _text;
        final id = chapter.itemId;
        final owner = _nativeOwner;
        final script = NarrationRoles(
          book.bookId,
          id,
          text,
          _engine,
          position: (
            chapter:
                _nativeSourceIndices[id] ??
                ReaderChapterOrder.instance.indexOfChapter(
                  book.chapters,
                  id,
                  fallback: index,
                ),
            base: 0,
          ),
        );
        await script.load(originalId: id);
        if (!closed &&
            _nativeOwner == owner &&
            _text == text &&
            chapter.itemId == id) {
          _roles = script;
        }
      }
      if (!closed) _publish(notification: false);
    } finally {
      _nativePolling = false;
    }
  }

  Future<void> _resumeLiveBoards(String owner) async {
    final approval = _pendingBoardRecovery;
    final plan = _nativePlan;
    if (approval == null || plan == null || _liveBoards != null) return;
    bool current() =>
        !closed &&
        _nativeOwner == owner &&
        _nativePlan == plan &&
        !approval.cancelled;
    if (!current()) return;
    try {
      final defaultEngine =
          _systemDefaults.engine ?? (await SystemTts.engines()).defaultEngine;
      if (!current()) return;
      final recipes = _nativeChapterRecipes(
        owner: owner,
        entries: List.of(_chapters),
        prefs: _systemDefaults,
        defaultEngine: defaultEngine,
        startIndex: index,
        cancelled: () => !current(),
        approval: approval,
        live: true,
      );
      final worker = ReadAloudLiveBoards(
        owner: owner,
        plan: plan,
        count: _chapters.length,
        approval: approval,
        cancelCasting: castSession.cancel,
        build: recipes.rebuild,
      );
      _pendingBoardRecovery = null;
      _liveBoards = worker;
      await worker.attach(book.bookId);
      if (!current() && identical(_liveBoards, worker)) _releaseLiveBoards();
    } catch (e) {
      if (_nativeOwner == owner && _nativePlan == plan) _releaseLiveBoards();
      AppLog.w('read-aloud', '无法恢复分镜服务，保留原配音（${e.runtimeType}）');
    }
  }

  Future<void> _nativeCommand(
    String action, {
    int? chapter,
    int clip = 0,
    int positionMs = 0,
  }) async {
    final owner = _nativeOwner;
    if (owner == null) return;
    final dormant = _nativeDormantState;
    if (action == 'pause' || action == 'stop') _liveBoards?.interrupt();
    if (dormant != null) {
      // Coalesce repeated media-key taps throughout service start. A pause or
      // seek invalidates playback but may reuse the same in-flight AI lease.
      if (action == 'play') {
        if (_dormantPlay case final pending?) return pending;
        final attempt = ++_nativeResumeRevision;
        final start = _playDormant(owner, dormant, attempt);
        _dormantPlay = start;
        try {
          await start;
        } finally {
          if (identical(start, _dormantPlay)) _dormantPlay = null;
        }
        return;
      }
      _dormantPlay = null;
      ++_nativeResumeRevision;
      if ((action == 'chapter' || action == 'textSeek') && chapter != null) {
        _nativeDormantState = {
          'chapter': chapter,
          'clip': clip,
          'positionMs': action == 'textSeek' ? 0 : positionMs,
        };
        await _loadDormantChapter();
      }
      return;
    }
    await NativeNarration.command(
      owner,
      action,
      chapter: chapter,
      clip: clip,
      positionMs: positionMs,
    );
    await _pollNative();
  }

  Future<void> _playDormant(
    String owner,
    Map<String, dynamic> dormant,
    int attempt,
  ) async {
    bool current() =>
        !closed &&
        _closeFuture == null &&
        _nativeOwner == owner &&
        identical(_nativeDormantState, dormant) &&
        attempt == _nativeResumeRevision;
    await beforePlay();
    if (!current()) return;
    final attaching = _attachingBoards ??= _resumeLiveBoards(owner);
    try {
      await attaching;
    } finally {
      if (identical(_attachingBoards, attaching)) _attachingBoards = null;
    }
    if (!current()) return;
    await _startNativePlan(
      _nativePlan!.path,
      chapter: dormant['chapter'] as int,
      clip: completed ? 0 : dormant['clip'] as int,
      positionMs: completed ? 0 : dormant['positionMs'] as int,
    );
    if (closed || _closeFuture != null || _nativeOwner != owner) {
      await NativeNarration.command(owner, 'stop');
      return;
    }
    if (!current()) {
      if (_dormantPlay != null || _nativeDormantState == null) return;
      await NativeNarration.command(owner, 'pause');
      if (!identical(_nativeDormantState, dormant)) return;
    }
    _nativeDormantState = null;
    _preparedPlayback();
    await _pollNative();
  }

  // A silent gap belongs to the next audible clip. The native queue accepts
  // clips.length as the end sentinel, including a completely silent chapter.
  static int _nativeClipAt(List<dynamic> clips, int offset) {
    final next = clips.indexWhere((clip) => (clip['end'] as int) > offset);
    return next < 0 ? clips.length : next;
  }

  Future<void> _seekNativeOffset(int target, int offset) async {
    final directory = _nativePlan;
    final owner = _nativeOwner;
    if (directory == null) return;
    final data =
        jsonDecode(await File('${directory.path}/$target.json').readAsString())
            as Map;
    if (closed || owner != _nativeOwner || directory != _nativePlan) return;
    final clips = data['clips'] as List;
    final chosen = _nativeClipAt(clips, offset);
    await _nativeCommand(
      'textSeek',
      chapter: target,
      clip: chosen,
      positionMs: offset,
    );
  }

  /// Return ownership to ordinary narration so the user can resume mixing.
  /// Pause refreshes the service position before the chapter is reopened.
  Future<void> leaveNativeBackground() async {
    if (closed || nativePreparing || !nativeBackground) return;
    final playing = wantPlay;
    final token = _generation;
    bool current() => !closed && token == _generation;
    if (!await _leaveNative(canLeave: current) || !current()) return;
    await openChapter(index, offset: _offset, autoplay: playing);
  }

  Future<bool> _leaveNative({bool Function()? canLeave}) async {
    final owner = _nativeOwner;
    if (owner == null) return false;
    bool current() => owner == _nativeOwner && (canLeave?.call() ?? true);
    if (!current()) return false;
    await _nativeCommand('pause');
    if (!current()) return false;
    await NativeNarration.command(owner, 'stop');
    if (!current()) return false;
    _releaseLiveBoards();
    _nativeOwner = null;
    _nativeMixAvailable = false;
    mixError = null;
    _ready = false;
    _systemFileSynthesis = false;
    _nativeDormantState = null;
    _nativePoll?.cancel();
    _nativePoll = null;
    _httpPaused?.clip.release();
    _httpPaused = null;
    wantPlay = false;
    await _syncReadAloudNativePolicy();
    return true;
  }

  final SystemTtsBook book;
  List<Chapter> _chapters;
  List<Chapter> get chapters => _chapters;
  int get canonicalIndex => _chapters.isEmpty || book.chapters.isEmpty
      ? 0
      : ReaderChapterOrder.instance.indexOfChapter(
          book.chapters,
          chapter.itemId,
        );
  final ReaderHistory _history;
  Future<void> _historyWrites = Future<void>.value();
  VoidCallback? _unsubscribeOrder;
  Timer? _historyTimer;
  TextReplacementResult? _displayContent;
  final Future<void> Function() beforePlay;
  final VoidCallback onStop;
  final LegadoHttpTtsRule? httpRule;
  late final bool _httpUsesSpeed = httpRule?.validate().usesSpeakSpeed ?? false;
  static final _sharedHttpCache = LegadoHttpTtsCache(
    directory: () async {
      final temporary = await getTemporaryDirectory();
      return Directory('${temporary.path}/fq-http-tts-cache-v1');
    },
    externalBytes: () async => isAndroidPlatform
        ? (await NativeNarration.cacheUsage(
                    capacityBytes:
                        ReadAloudCacheSettings.instance.capacityBytes,
                  ))['totalBytes']
                  as int? ??
              0
        : 0,
  );
  final LegadoHttpTtsCache _httpCache;
  final ReadAloudCacheSettings cacheSettings;
  final ReadAloudTaskLog taskLog;
  final ReadAloudPlaybackSettings playbackSettings;
  bool get supportsReadAloudAndroidPolicy => isAndroidPlatform;
  ReadAloudPageLayout? _readAloudPageLayout;
  bool _readAloudPageSyncScheduled = false;
  ReadAloudPageLayout? get readAloudPageLayout => _readAloudPageLayout;
  List<ReadAloudPageRange> get readAloudPageRanges => _readAloudPages;
  List<({int start, int end})> _readAloudPages = const [];
  ({String directoryId, bool resume})? _readAloudLastPage;

  static int _nativeTitleLength(Map data, String text) {
    final end = data['titleEnd'];
    if (end is! int || end <= 0 || end > text.length) return 0;
    return text[end - 1] == '\n' ? end - 1 : end;
  }

  List<ReadAloudPageRange> _nativePages(Map data, String text) {
    final ranges =
        data[playbackSettings.skipChapterTitle
            ? 'pageRangesWithoutTitle'
            : 'pageRangesWithTitle'] ??
        data['pageRanges'];
    if (ranges is! List) return const [];
    final accepted = <ReadAloudPageRange>[];
    var previous = 0;
    for (final range in ranges) {
      if (range is! Map) continue;
      final start = range['start'], end = range['end'];
      if (start is! int ||
          end is! int ||
          start < previous ||
          end <= start ||
          end > text.length) {
        continue;
      }
      accepted.add((start: start, end: end));
      previous = end;
    }
    return List.unmodifiable(accepted);
  }

  List<ReadAloudPageRange> _layoutReadAloudChapter(
    ReadAloudPageLayout layout, {
    required String text,
    required int titleEnd,
    required NarrationRoles? roles,
    required int maxLength,
    required int trailerAllowance,
    bool? skipTitle,
    int? activeOffset,
  }) {
    final cues = <ReadAloudPageRange>[];
    var cursor = (skipTitle ?? playbackSettings.skipChapterTitle)
        ? titleEnd
        : 0;
    while (cursor < text.length) {
      final cue = nextNarrationCue(
        text,
        cursor,
        maxLength: maxLength,
        trailerAllowance: trailerAllowance,
        roles: roles,
        voice: _voice,
      );
      if (cue == null || cue.end <= cursor) break;
      cues.add((start: cue.start, end: cue.end));
      cursor = cue.end;
    }
    return layout.pages(text: text, cues: cues, activeOffset: activeOffset);
  }

  /// Register only geometry observed by the actual reader. A session opened
  /// directly in listening mode can export a plan without inventing pages.
  bool updateReadAloudPageLayout(
    ReadAloudPageLayout layout, {
    bool syncNative = true,
  }) {
    _readAloudPageLayout = layout;
    if (!playbackSettings.readByPage && !playbackSettings.volumeKeyPage) {
      return false;
    }
    return updateReadAloudPageRanges(
      _layoutReadAloudChapter(
        layout,
        text: _text,
        titleEnd: _skipReadAloudTitle(0),
        roles: _roles,
        maxLength: _maxLength,
        trailerAllowance: _systemFileSynthesis ? 16 : 0,
      ),
      syncNative: syncNative,
    );
  }

  /// Page coordinates are local UTF-16 offsets in [spokenText], supplied by
  /// the actual text layout. They are never estimated from character counts.
  bool updateReadAloudPageRanges(
    List<({int start, int end})> ranges, {
    bool syncNative = true,
  }) {
    var previousEnd = 0;
    final accepted = <({int start, int end})>[];
    for (final range in ranges) {
      if (range.start < previousEnd ||
          range.start < 0 ||
          range.end <= range.start ||
          range.end > _text.length) {
        continue;
      }
      accepted.add(range);
      previousEnd = range.end;
    }
    final changed = !listEquals(accepted, _readAloudPages);
    if (playbackSettings.readByPage && changed) {
      _httpRanges = null;
      _cancelHttpPrefetch(preserveCurrent: true);
    }
    _readAloudPages = List.unmodifiable(accepted);
    if (changed &&
        syncNative &&
        nativeBackground &&
        !_readAloudPageSyncScheduled) {
      _readAloudPageSyncScheduled = true;
      scheduleMicrotask(() async {
        _readAloudPageSyncScheduled = false;
        if (closed || !nativeBackground) return;
        try {
          await _syncNativePlaybackOptions();
        } catch (failure) {
          if (closed) return;
          error = SystemTts.errorMessage(failure);
          notifyListeners();
        }
      });
    }
    final lastPage = _readAloudLastPage;
    if (lastPage != null &&
        accepted.isNotEmpty &&
        lastPage.directoryId == directoryId) {
      _readAloudLastPage = null;
      scheduleMicrotask(() {
        if (closed || directoryId != lastPage.directoryId) return;
        _seekOffset(accepted.last.start);
        if (lastPage.resume) unawaited(resume());
      });
    }
    return changed;
  }

  bool handleReadAloudVolumeKey(bool next) {
    if (!playbackSettings.volumeKeyPage ||
        !canSeekSentence ||
        _readAloudPages.isEmpty) {
      return false;
    }
    final offset = _currentUsesFile ? _httpResumeOffset() : _offset;
    final index = _readAloudPages.indexWhere((page) => page.end > offset);
    if (index < 0) return false;
    final target = index + (next ? 1 : -1);
    if (target < 0 || target >= _readAloudPages.length) {
      final chapter = directoryIndex + (next ? 1 : -1);
      if (chapter < 0 || chapter >= directory.length) return true;
      if (!next) {
        _readAloudLastPage = (
          directoryId: directory[chapter].itemId,
          resume: wantPlay,
        );
      }
      unawaited(openDirectoryEntry(chapter, autoplay: next && wantPlay));
      return true;
    }
    _seekOffset(_readAloudPages[target].start);
    return true;
  }

  void _moveReadAloudParagraph(bool next) {
    if (!canSeekSentence) return;
    final offset = _currentUsesFile ? _httpResumeOffset() : _offset;
    final start = offset <= 0 ? 0 : _text.lastIndexOf('\n', offset - 1) + 1;
    final target = next
        ? _text.indexOf('\n', offset) + 1
        : start <= 1
        ? 0
        : _text.lastIndexOf('\n', start - 2) + 1;
    if (next && target <= 0) return;
    _seekOffset(target);
  }

  Future<void> _syncReadAloudNativePolicy({bool clear = false}) async {
    if (!isAndroidPlatform) return;
    await SystemTts._call<void>('readAloudPlaybackPolicy', {
      'owner': _mediaOwner,
      'clear': clear,
      'ignoreAudioFocus': playbackSettings.ignoreAudioFocus,
      'pauseOnCall': !nativeBackground && playbackSettings.pauseOnCall,
      'wakeLock': playbackSettings.wakeLock,
    });
    if (!clear) await _syncNativePlaybackOptions();
  }

  Map<String, dynamic> get _nativePlaybackOptions => {
    'mix': _mix.nativeSettings(),
    'cacheBytes': cacheSettings.capacityBytes,
    'concurrency': cacheSettings.concurrency,
    'ignoreAudioFocus': playbackSettings.ignoreAudioFocus,
    'pauseOnCall': playbackSettings.pauseOnCall,
    'wakeLock': playbackSettings.wakeLock,
    'mediaButtonParagraph': playbackSettings.mediaButtonParagraph,
    'thoughtEnabled': _thoughtEnabled,
    'skipChapterTitle': playbackSettings.skipChapterTitle,
    'readByPage':
        playbackSettings.readByPage &&
        (_readAloudPageLayout != null || _readAloudPages.isNotEmpty),
    'pageChapterId': chapter.itemId,
    'pageRanges': [
      for (final page in _readAloudPages)
        {'start': page.start, 'end': page.end},
    ],
  };

  Future<void> _syncNativePlaybackOptions() async {
    final owner = _nativeOwner;
    if (!isAndroidPlatform || owner == null || closed) return;
    await NativeNarration.configure(owner, _nativePlaybackOptions);
  }

  Future<void> setReadAloudPlaybackOption(
    ReadAloudPlaybackOption option,
    bool enabled,
  ) async {
    if (closed) return;
    await playbackSettings.load();
    if (isAndroidPlatform &&
        enabled &&
        (option == ReadAloudPlaybackOption.pauseOnCall ||
            option == ReadAloudPlaybackOption.ignoreAudioFocus &&
                playbackSettings.pauseOnCall)) {
      final granted = await SystemTts._call<bool>('readAloudPhonePermission');
      if (granted != true) {
        throw PlatformException(
          code: 'phone_permission_denied',
          message: '需要电话状态权限',
        );
      }
    }
    final focusChanged =
        option == ReadAloudPlaybackOption.ignoreAudioFocus &&
        playbackSettings[option] != enabled;
    await playbackSettings.set(option, enabled);
    if (closed) return;
    final layout = _readAloudPageLayout;
    if (layout != null &&
        (option == ReadAloudPlaybackOption.readByPage ||
            option == ReadAloudPlaybackOption.skipChapterTitle)) {
      updateReadAloudPageLayout(layout, syncNative: false);
    }
    final restart = focusChanged && wantPlay;
    if (restart) await pause();
    if (focusChanged && _androidSessionFocus) {
      await NativePlayer.releaseNarrationFocus(_mediaOwner);
      _androidSessionFocus = false;
    }
    if (closed) return;
    await _syncReadAloudNativePolicy();
    if (closed) return;
    if (restart) {
      await resume();
    } else if (option == ReadAloudPlaybackOption.readByPage ||
        option == ReadAloudPlaybackOption.skipChapterTitle) {
      if (canSeekSentence) {
        final target = _skipReadAloudTitle(_offset);
        if (nativeBackground) {
          await _pollNative();
        } else {
          _seekOffset(target);
        }
      }
    }
    _syncNotification();
    notifyListeners();
  }

  int _skipReadAloudTitle(int cursor) {
    if (!playbackSettings.skipChapterTitle ||
        _spokenBase != 0 ||
        _spokenTitleLength == 0 ||
        cursor > _spokenTitleLength) {
      return cursor;
    }
    final afterTitle =
        _spokenTitleLength +
        (_spokenTitleLength < _text.length && _text[_spokenTitleLength] == '\n'
            ? 1
            : 0);
    return afterTitle < _text.length ? afterTitle : cursor;
  }

  bool _atReadAloudPageEnd(int end) =>
      playbackSettings.readByPage &&
      _readAloudPages.any(
        (page) =>
            page.start < end &&
            page.end >= end &&
            page.end < _text.length &&
            _text.substring(end, page.end).trim().isEmpty,
      );

  Future<HttpTtsCacheUsage> audioCacheUsage() async {
    final local = await _httpCache.usage(bookId: book.bookId);
    if (!isAndroidPlatform) return local;
    final native = await NativeNarration.cacheUsage(bookId: book.bookId);
    int bytes(String key) => native[key] as int? ?? 0;
    return HttpTtsCacheUsage(
      totalBytes: local.totalBytes + bytes('totalBytes'),
      bookBytes: local.bookBytes + bytes('bookBytes'),
      files: local.files + bytes('files'),
      bookFiles: local.bookFiles + bytes('bookFiles'),
      pinnedBytes: local.pinnedBytes + bytes('pinnedBytes'),
    );
  }

  Future<HttpTtsCacheClearResult> clearBookAudioCache() async {
    final active = _httpRequest == null
        ? null
        : _httpPrefetch[_pieceStart]?.request;
    _cancelHttpPrefetch(preserveCurrent: true);
    final local = await _httpCache.clearBook(
      book.bookId,
      preserveRequests: {
        ?active,
        ?_httpClip?.producer,
        ?_httpPaused?.clip.producer,
      },
    );
    final native = isAndroidPlatform
        ? await NativeNarration.clearBookCache(book.bookId)
        : const <String, dynamic>{};
    int count(String key) => native[key] as int? ?? 0;
    final result = HttpTtsCacheClearResult(
      removedFiles: local.removedFiles + count('removedFiles'),
      removedBytes: local.removedBytes + count('removedBytes'),
      deferredFiles: local.deferredFiles + count('deferredFiles'),
    );
    taskLog.begin(
      bookId: book.bookId,
      chapter: canonicalIndex,
      stage: ReadAloudTaskStage.cacheCleared,
    );
    if (!closed) notifyListeners();
    return result;
  }

  void _cacheSettingsChanged() {
    if (closed) return;
    if (identical(_httpCache, _sharedHttpCache) &&
        _httpCache.maxBytes != cacheSettings.capacityBytes) {
      unawaited(
        _httpCache.updateMaxBytes(
          cacheSettings.capacityBytes,
          trimNow: cacheSettings.capacityBytes < _httpCache.maxBytes,
        ),
      );
    }
    if (!nativeBackground && wantPlay && !loading && _ready) {
      _prefetchHttp(_generation);
    }
    if (nativeBackground) {
      unawaited(
        _syncNativePlaybackOptions().catchError((
          Object failure,
          StackTrace stack,
        ) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: failure,
              stack: stack,
              library: 'fqapp',
              context: ErrorDescription('同步独立后台朗读设置'),
            ),
          );
        }),
      );
    }
    notifyListeners();
  }

  final bool httpPrewarmNextChapter;
  final LegadoHttpTtsSynthesizer _httpSynthesizer;
  final NativePlayer Function() _httpPlayerFactory;
  List<LegadoHttpTtsRule>? _capturedSources;
  List<LegadoHttpTtsRule> get _httpSourceSnapshots =>
      _capturedSources ??= _snapshotSources();
  List<LegadoHttpTtsRule> _snapshotSources() => List.unmodifiable(
    {
      for (final source in LegadoHttpTtsStore.instance.rules) source.id: source,
      for (final rule in [?httpRule]) rule.id: rule,
    }.values,
  );
  List<LegadoHttpTtsRule> get httpSources => _httpSourceSnapshots
      .where(
        (source) =>
            identical(source, httpRule) ||
            LegadoHttpTtsStore.instance.rules.any(
              (current) => identical(current, source),
            ),
      )
      .toList(growable: false);
  List<SystemTtsVoice> get httpVoices => [
    for (final source in httpSources)
      for (final tone in [null, ...source.speakers])
        SystemTtsVoice(
          name: HttpTtsVoiceBinding(
            source.id,
            toneId: tone?.id,
            emotionTag: source.selectedEmotionTag,
          ).encode(),
          locale: 'zh',
          label: '${source.name} · ${tone?.label ?? '默认音色'}',
          network: true,
        ),
  ];
  // Keep the authorized source snapshot intact. A book's single-voice
  // selection only changes synthesis and cache keys, never the global rule.
  String _httpVoiceKey(String sourceId) =>
      'tts_book_tone_v1_${jsonEncode([book.bookId, sourceId])}';
  LegadoHttpTtsRule? _bookVoice;
  String get httpVoiceId => _bookVoice?.selectedToneId ?? '';
  LegadoHttpTtsRule? get effectiveHttpRule => _bookVoice ?? httpRule;

  Set<String> get storyboardPerformanceFields => _performanceFields(_roles);

  Set<String> _performanceFields(NarrationRoles? roles) {
    final fields = <String>{...?effectiveHttpRule?.performanceFields};
    for (final voice in roles?.allVoices.toSet() ?? const <String>{}) {
      if (!HttpTtsVoiceBinding.isEncoded(voice)) continue;
      try {
        fields.addAll(_resolveHttpVoice(voice).performanceFields);
      } on FormatException {
        // Deleted or invalid voice bindings cannot contribute capabilities.
        continue;
      }
    }
    return fields;
  }

  LegadoHttpTtsRule _resolveHttpVoice(String? voice) => voice == null
      ? effectiveHttpRule!
      : HttpTtsVoiceBinding.decode(voice).resolve(httpSources);
  String httpVoiceLabel(String? voice) {
    if (voice == null) return '跟随默认 HTTP 音源';
    try {
      final rule = _resolveHttpVoice(voice);
      return [
        rule.name,
        rule.activeSpeaker?.label ?? '默认音色',
        if (rule.activeEmotion != null) rule.activeEmotion!.label,
      ].join(' · ');
    } catch (_) {
      return '音源或音色已失效，请重新选择';
    }
  }

  int _reconnections = 0;
  int get reconnections => _reconnections;
  bool _nativeReady = false;
  bool _activeSystem = false;
  String? _nativeEngine;
  SystemTtsPreferences _systemDefaults = const SystemTtsPreferences();

  bool _voiceIsHttp(String? voice) =>
      voice == null ? isHttpTts : HttpTtsVoiceBinding.isEncoded(voice);
  bool get usesHttpVoices =>
      isHttpTts ||
      (_roles?.enabled == true &&
          _roles!.allVoices.any(HttpTtsVoiceBinding.isEncoded));
  NarrationMode? _mode;
  SystemTtsFileFailureKind? _fallbackReason;
  NarrationMode get narrationMode => _mode ?? NarrationMode.smart;
  SystemTtsFileFailureKind? get fallbackReason => _fallbackReason;
  bool _systemFileSynthesis = false;

  Future<void> _selectSystemPath(int token) async {
    final mode = _mode ?? await NarrationMode.load();
    if (!_current(token)) return;
    _mode = mode;
    if (mode == NarrationMode.direct || _fallbackReason != null) {
      _systemFileSynthesis = false;
      return;
    }
    final supported = await SystemTtsFileSynthesizer.supported();
    if (!_current(token)) return;
    if (!supported && mode == NarrationMode.file && !isHttpTts) {
      throw StateError('当前系统不支持文件合成，请切换智能模式或系统直读');
    }
    _systemFileSynthesis = supported;
  }

  // Change only the system path for this playback. HTTP roles still use
  // their original bindings. Re-enter the pump after its finally block.
  Future<void> _fallbackToSpeech(
    int token,
    int start,
    SystemTtsFileFailure failure,
  ) async {
    _recordFailure(failure);
    _fallbackReason = failure.kind;
    _cancelHttpPrefetch();
    _systemFileSynthesis = false;
    _nativeReady = false;
    _offset = start;
    _resetQueue(start);
    if (_androidSessionFocus) {
      _androidSessionFocus = false;
      await NativePlayer.releaseNarrationFocus(_mediaOwner);
    }
    if (_current(token)) _schedulePump(token);
  }

  String? _fileDefaultEngine;
  final _fileSynthesizer = SystemTtsFileSynthesizer();
  bool get usesSystemAudioFiles => _systemFileSynthesis;
  bool get _usesAudioFiles => _systemFileSynthesis || usesHttpVoices;
  bool _voiceUsesFile(String? voice) =>
      _systemFileSynthesis || _voiceIsHttp(voice);
  bool get _currentUsesFile => _systemFileSynthesis || _currentIsHttp;

  bool get _currentIsHttp {
    final range = _queued[_speakingId] ?? _httpPaused?.range;
    return _voiceIsHttp(
      range == null ? null : _roles?.segment(range.start, range.end).voice,
    );
  }

  String roleVoiceLabel(String? voice) {
    if (voice == null) return isHttpTts ? '跟随默认 HTTP 音源' : '跟随系统音色';
    if (HttpTtsVoiceBinding.isEncoded(voice)) return httpVoiceLabel(voice);
    if (SystemTtsVoiceBinding.isEncoded(voice)) {
      final ref = SystemTtsVoiceBinding.decode(voice);
      return '系统 · ${ref.voice ?? '默认音色'}${ref.engine == null ? '' : ' · ${ref.engine}'}';
    }
    return voice;
  }

  Future<List<SystemTtsVoice>> roleVoices() async {
    await LegadoHttpTtsStore.instance.load();
    final defaults = await SystemTtsPreferences.load();
    final engine = defaults.engine ?? (await SystemTts.engines()).defaultEngine;
    final native = await SystemTts.voices(engine: engine);
    return [
      SystemTtsVoice(
        name: const SystemTtsVoiceBinding().encode(),
        locale: 'zh',
        label: '系统默认音色',
        network: false,
      ),
      for (final v in native)
        SystemTtsVoice(
          name: SystemTtsVoiceBinding(engine: engine, voice: v.name).encode(),
          locale: v.locale,
          label: '系统 · ${v.displayLabel}',
          network: v.network,
        ),
      ...httpVoices,
    ];
  }

  Future<bool> roleVoiceAvailable(String voice) async {
    try {
      if (HttpTtsVoiceBinding.isEncoded(voice)) {
        _resolveHttpVoice(voice);
        return true;
      }
      if (!SystemTtsVoiceBinding.isEncoded(voice)) return false;
      final ref = SystemTtsVoiceBinding.decode(voice);
      if (ref.engine != null) {
        final engines = await SystemTts.engines();
        if (!engines.engines.any((e) => e.package == ref.engine)) return false;
      }
      if (ref.voice == null) return true;
      final engine =
          ref.engine ??
          (await SystemTtsPreferences.load()).engine ??
          (await SystemTts.engines()).defaultEngine;
      return (await SystemTts.voices(
        engine: engine,
      )).any((v) => v.name == ref.voice);
    } catch (_) {
      return false;
    }
  }

  void _listenSystemEvents() {
    _subscription ??= SystemTts.events.listen(
      _event,
      onError: (Object e) {
        if (!closed && _activeSystem) unawaited(_fail(e));
      },
    );
  }

  Future<void> _applySystemVolume() async {
    if (!isMediaDesktop || !DesktopListeningVolume.hasSelection) return;
    double sent;
    do {
      sent = DesktopListeningVolume.level.value;
      await SystemTts.setVolume(sent);
    } while (!closed && sent != DesktopListeningVolume.level.value);
  }

  Future<void> _ensureRoleSystem(
    String? voice,
    int token, {
    bool reconnect = false,
  }) async {
    _listenSystemEvents();
    final ref = SystemTtsVoiceBinding.isEncoded(voice)
        ? SystemTtsVoiceBinding.decode(voice!)
        : SystemTtsVoiceBinding(
            engine: _systemDefaults.engine,
            voice: voice ?? _systemDefaults.voice,
          );
    final engine = reconnect
        ? _nativeEngine
        : ref.engine ?? _systemDefaults.engine;
    final selected = reconnect
        ? _appliedVoice
        : ref.voice ?? (ref.engine == null ? _systemDefaults.voice : null);
    if (!_nativeReady || _nativeEngine != engine) {
      await SystemTts.initialize(
        SystemTtsPreferences(
          engine: engine,
          voice: selected,
          rate: _rate,
          pitch: _pitch,
        ),
      );
      // Track the actual initialized engine even if a pause invalidated this job.
      _nativeReady = true;
      _nativeEngine = engine;
      _appliedVoice = selected;
      if (isAndroidPlatform && _current(token)) {
        _expression = await _directDeliverySupport();
      }
    }
    if (!_current(token)) return;
    if (selected != _appliedVoice) {
      await SystemTts.setVoice(selected);
      _appliedVoice = selected;
    }
    if (!_current(token)) return;
    await SystemTts.setRate(_rate);
    await SystemTts.setPitch(_pitch);
    if (_current(token)) await _applySystemVolume();
  }

  BackendRequest? _httpSampleRequest;
  bool get _httpAnyUsesSpeed =>
      _httpUsesSpeed ||
      (_roles?.enabled == true &&
          _roles!.allVoices.any(
            (voice) =>
                _voiceIsHttp(voice) &&
                _resolveHttpVoice(voice).validate().usesSpeakSpeed,
          ));
  bool get _httpCurrentUsesSpeed {
    if (!_currentIsHttp) return _systemFileSynthesis;
    final range = _queued[_speakingId] ?? _httpPaused?.range;
    final voice = range == null
        ? null
        : _roles?.segment(range.start, range.end).voice;
    return _resolveHttpVoice(voice).validate().usesSpeakSpeed;
  }

  LegadoHttpTtsRule? _httpActiveRule;
  int index;
  bool loading = false;
  bool wantPlay = false;
  // 上次暂停是被系统临时抢焦点（来电、导航）造成的：焦点交还时收到
  // focus_resume 就自动续播。用户手动暂停会清掉它，电话里自己停下的
  // 不会被误恢复。
  bool _resumeOnFocusGain = false;
  int? _visibilityResumeGeneration;
  Future<void> _visibilityPause = Future<void>.value();
  // 焦点已交还（收到 focus_resume），但当时 app 还在后台、不允许出声：
  // 记下来等回到前台再补。否则 resume() 的 _allowed 闸会把它直接吞掉。
  bool _pendingFocusResume = false;
  bool closed = false;
  bool completed = false;
  String? error;
  String? _engine;
  String? _voice;
  String? _appliedVoice;
  late final castSession = ReadAloudCastSession(book.bookId);

  // Use the same qualified id as castingOptions. Display names alone cannot
  // distinguish a voice's name from its publisher-supplied tags.
  Map<String, HttpTtsOption> get castingSpeakers => {
    for (final source in httpSources)
      for (final speaker in source.speakers)
        HttpTtsVoiceBinding(
          source.id,
          toneId: speaker.id,
          emotionTag: source.selectedEmotionTag,
        ).encode(): speaker,
  };

  Future<Map<String, String>> castingOptions(bool Function() valid) async {
    final options = <String, String>{};
    if (supportsSystemTts) {
      final catalog = await SystemTts.engines();
      final defaults = await SystemTtsPreferences.load();
      final engines = <String?>{
        defaults.engine ?? catalog.defaultEngine,
        ...catalog.engines.map((engine) => engine.package),
      };
      for (final engine in engines) {
        if (!valid()) return options;
        for (final voice in await SystemTts.voices(engine: engine)) {
          if (voice.isChinese) {
            options[SystemTtsVoiceBinding(
                  engine: engine,
                  voice: voice.name,
                ).encode()] =
                voice.displayLabel;
          }
        }
      }
    }
    for (final entry in castingSpeakers.entries) {
      options[entry.key] = castingVoiceLabel(entry.value);
    }
    return options;
  }

  NarrationRoles? _roles;
  NarrationRoles? get roles => _roles;
  bool _thoughtEnabled = true;
  bool get thoughtEnabled => _thoughtEnabled;
  bool get supportsThought => isAndroidPlatform;
  String get _thoughtKey => 'tts_thought_v1_${book.bookId}';
  Future<void> setThoughtEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(_thoughtKey, enabled)) throw StateError('心声设置未保存');
    if (closed) return;
    _thoughtEnabled = enabled;
    _publish();
    await _httpPlayer?.setThoughtEnabled(enabled);
    await _syncNativePlaybackOptions();
  }

  Future<int> clearStoryboards({Iterable<String>? cacheIds}) async {
    var count = 0;
    StoryboardCacheDeleteException? deletionFailure;
    try {
      count = cacheIds == null
          ? await StoryboardCache.clearBook(book.bookId)
          : await StoryboardCache.clearChapters(book.bookId, cacheIds);
    } on StoryboardCacheDeleteException catch (failure) {
      // A failed preference write can follow successful removals. Recompute
      // stage evidence even then, before reporting the remaining failures.
      count = failure.deletedCacheIds.length;
      deletionFailure = failure;
    }
    final current = _roles;
    if (count > 0 && current != null && !closed) {
      final next = current.draft();
      await next.reloadStoryboard();
      if (!closed &&
          identical(current, _roles) &&
          next.chapterId == speechId &&
          next.text == _text &&
          next.engine == _engine) {
        await applyRoles(next);
      }
    }
    if (deletionFailure != null) throw deletionFailure;
    return count;
  }

  Future<int> _directDeliverySupport() async {
    try {
      return await SystemTts._call<int>('deliverySupport') ?? 0;
    } catch (_) {
      // Older bridges can speak with their default parameters.
      return 0;
    }
  }

  int _expression = 0;
  bool get supportsDelivery => _expression > 0;
  bool get supportsBalance => _expression > 1;

  bool get supportsFileEffects => isAndroidPlatform;
  SharedPreferences? _voicePreferences;

  ReadAloudVoiceParameters? _controlsFor(
    String? voice, {
    SystemTtsPreferences? preferences,
  }) {
    final prefs = _voicePreferences;
    if (prefs == null) return null;
    final defaults = preferences ?? _systemDefaults;
    final String source, speaker;
    if (_voiceIsHttp(voice)) {
      final rule = _resolveHttpVoice(voice);
      source = 'http:${rule.id}';
      speaker = voice == null
          ? httpVoiceId
          : HttpTtsVoiceBinding.decode(voice).toneId ?? '';
    } else {
      final ref = SystemTtsVoiceBinding.isEncoded(voice)
          ? SystemTtsVoiceBinding.decode(voice!)
          : SystemTtsVoiceBinding(voice: voice ?? defaults.voice);
      source = 'system:${ref.engine ?? defaults.engine ?? ""}';
      speaker = ref.voice ?? '';
    }
    return ReadAloudVoiceParameterStore.lookup(
      prefs,
      jsonEncode([source, speaker]),
    );
  }

  Map<String, Object>? _delivery(
    String text,
    int? line,
    String? voice, {
    NarrationRoles? script,
    double? rateOverride,
    double? pitchOverride,
    bool filePlayback = false,
    SystemTtsPreferences? preferences,
  }) {
    script ??= _roles;
    final http = _voiceIsHttp(voice);
    if (!supportsDelivery && !http && !filePlayback) return null;
    final multi = script?.enabled == true;
    final controls = _controlsFor(voice, preferences: preferences);
    final delivery = multi ? script!.deliveryFor(script.roleFor(line)) : null;
    final balance =
        (supportsBalance || filePlayback) && multi && script!.balance;
    if (delivery == null && !balance && controls == null) return null;
    // Single-voice selection already applies its rate and native pitch to
    // the live controls. Explicit cast members have independent adjustments.
    final cast = multi && voice != null;
    final currentRate = rateOverride ?? _rate;
    final currentPitch = pitchOverride ?? _pitch;
    final rate = cast
        ? (currentRate * (controls?.safeRate ?? 1)).clamp(.5, 5.0).toDouble()
        : currentRate;
    final pitch = http
        ? controls?.safePitch ?? 1.0
        : cast
        ? (currentPitch * (controls?.safePitch ?? 1)).clamp(.5, 2.0).toDouble()
        : currentPitch;
    return {
      if (cast && controls != null) 'roleRate': rate,
      if (http || cast && controls != null) 'rolePitch': pitch,
      ...?delivery?.parameters(text, rate: rate, basePitch: pitch),
      if (supportsFileEffects &&
          (_voiceUsesFile(voice) || filePlayback) &&
          controls != null)
        'voiceGain': controls.safeGain,
      if (balance) 'balance': true,
    };
  }

  String? _sampleId;

  // 试听不进正文队列。暂停和换章都会撤销尚未开始的试听。
  Future<void> sampleRole(
    String? voice, {
    bool useEngineDefault = false,
    double? sampleRate,
    double? samplePitch,
    double? sampleGain,
  }) async {
    // A chapter opened paused already has preferences and roles. The native
    // preview initializes its own engine without starting the speech queue.
    if (closed || loading || _roles == null || !_appActive) {
      throw StateError('当前无法试听');
    }
    final preview = SystemTtsPreferences(
      rate: sampleRate ?? _rate,
      pitch: samplePitch ?? _pitch,
    );
    if (_voiceUsesFile(voice)) {
      final rule = _voiceIsHttp(voice) ? _resolveHttpVoice(voice) : null;
      final stopped = pause();
      final token = _generation;
      // Register before awaiting pause so dismissing the sheet can also
      // cancel a preview while the previous decoder is being released.
      final request = _httpSampleRequest = BackendRequest();
      try {
        await stopped;
        if (request.isCancelled ||
            closed ||
            wantPlay ||
            token != _generation ||
            !_appActive) {
          return;
        }
        late final LegadoHttpTtsAudio audio;
        if (rule != null) {
          audio = await _httpSynthesizer.synthesize(
            rule: rule,
            text: rule.previewText('你好，这是我的声音。'),
            rate: preview.safeRate,
            cancellation: request,
          );
        } else {
          final clip = await _obtainAudioClip(
            text: '你好，这是我的声音。',
            voice: voice,
            request: request,
            useEngineDefault: useEngineDefault,
            delivery: {
              'roleRate': preview.safeRate,
              'rolePitch': preview.safePitch,
            },
          );
          try {
            audio = LegadoHttpTtsAudio(
              bytes: await clip.file.readAsBytes(),
              contentType: 'audio/wav',
            );
          } finally {
            clip.release();
          }
        }
        if (request.isCancelled || closed) return;
        await LegadoHttpTtsPreview(playerFactory: _httpPlayerFactory).play(
          audio,
          cancellation: request,
          onPlaying: () {},
          pitch: rule != null ? samplePitch ?? 1 : 1,
          gain: sampleGain ?? 1,
          rate: rule == null || rule.validate().usesSpeakSpeed
              ? 1
              : preview.safeRate,
        );
      } finally {
        if (identical(_httpSampleRequest, request)) _httpSampleRequest = null;
      }
      return;
    }
    final stopped = pause();
    final token = _generation;
    final id = 'sample-${identityHashCode(this)}-${++_serial}';
    _sampleId = id;
    await stopped;
    bool valid() => !closed && !wantPlay && token == _generation && _appActive;
    if (!valid() || _sampleId != id) return;
    await _engineCall<void>(() async {
      if (!valid() || _sampleId != id) return;
      final ref = SystemTtsVoiceBinding.isEncoded(voice)
          ? SystemTtsVoiceBinding.decode(voice!)
          : SystemTtsVoiceBinding(
              engine: _systemDefaults.engine,
              voice: voice ?? _systemDefaults.voice,
            );
      _listenSystemEvents();
      final engine = ref.engine ?? _systemDefaults.engine;
      final chosen = useEngineDefault
          ? null
          : ref.voice ??
                (engine == _systemDefaults.engine
                    ? _systemDefaults.voice
                    : null);
      final custom = preview.safeRate != _rate || preview.safePitch != _pitch;
      if (custom ||
          !_nativeReady ||
          _nativeEngine != (ref.engine ?? _systemDefaults.engine)) {
        if (custom) _ready = false;
        await SystemTts.initialize(
          SystemTtsPreferences(
            engine: engine,
            voice: chosen,
            rate: preview.safeRate,
            pitch: preview.safePitch,
          ),
        );
        _nativeReady = !custom;
        _nativeEngine = ref.engine ?? _systemDefaults.engine;
        _appliedVoice = chosen;
      }
      if (!valid() || _sampleId != id) return;
      _activeSystem = true;
      if (_appliedVoice != chosen) {
        await SystemTts.setVoice(chosen);
        _appliedVoice = chosen;
      }
      if (valid() && _sampleId == id) await _applySystemVolume();
      if (valid() && _sampleId == id) {
        await SystemTts.speak('你好，这是我的声音。', id);
      }
    });
  }

  Future<void> stopRoleSample() async {
    _httpSampleRequest?.cancel();
    _httpSampleRequest = null;
    if (_sampleId == null) return;
    _sampleId = null;
    if (!closed && !wantPlay) {
      await _engineCall<void>(SystemTts.stop).catchError((Object _) {});
    }
  }

  Future<void> applyRoles(NarrationRoles draft) async {
    castSession.cancel();
    if (nativePreparing) cancelNativePreparation();
    if (closed ||
        draft.chapterId != speechId ||
        draft.bookId != book.bookId ||
        draft.text != _text ||
        draft.engine != _engine) {
      throw StateError('章节或引擎已改变');
    }
    for (final voice in draft.enabled ? draft.allVoices : <String>[]) {
      if (HttpTtsVoiceBinding.isEncoded(voice)) _resolveHttpVoice(voice);
      if (SystemTtsVoiceBinding.isEncoded(voice)) {
        SystemTtsVoiceBinding.decode(voice);
      }
    }
    if (nativeBackground) {
      final original = _roles;
      final owner = _nativeOwner;
      bool current() =>
          !closed &&
          identical(original, _roles) &&
          draft.chapterId == speechId &&
          draft.bookId == book.bookId &&
          draft.text == _text &&
          draft.engine == _engine;
      await draft.save();
      if (!current() || owner != _nativeOwner) return;
      // Read the intent after the write so a pause during persistence is kept.
      final playing = wantPlay;
      if (!await _leaveNative(canLeave: current)) return;
      if (!current() || _nativeOwner != null) return;
      _roles = draft;
      await prepareNativeBackground(autoplay: playing);
      return;
    }
    final hadHttp = _usesAudioFiles;
    final original = _roles;
    await draft.save();
    if (closed || original != _roles || draft.chapterId != speechId) {
      return;
    }
    _roles = draft;
    if (hadHttp || _usesAudioFiles) {
      _httpRanges = null;
      _cancelHttpPrefetch();
      _offset = _httpResumeOffset();
      _resetQueue(_offset);
      if (wantPlay) await _jumpHttp(_scheduler.invalidate());
      _publish();
      return;
    }
    if (wantPlay && !loading && _ready) {
      final token = _scheduler.invalidate();
      _offset = _safeOffset(_rangeSeen ? _offset : _pieceStart);
      _resetQueue(_offset);
      _schedulePump(token);
      await _scheduler.drained;
    } else {
      _publish();
    }
  }

  double _rate = 1.0;
  double _pitch = 1.0;
  int? _sleepDeadline;
  Timer? _sleepTimer;
  Timer? _sleepTicker;
  SleepTimerChoice _sleepChoice = const SleepTimerChoice.off();

  double get rate => _rate;
  double get pitch => _pitch;
  String? get voice => _voice;
  String? get engine => _engine;
  bool get sleepAtChapterEnd => _sleepChoice.endOfChapter;
  bool get isHttpTts => httpRule != null;

  // Speech Dispatcher maps 50% to its neutral volume. Keep its actual
  // starting level local to this session until the user changes volume.
  double _speechVolume = .5;
  double get initialListeningVolume =>
      isLinuxDesktop && !isHttpTts ? _speechVolume : 1;

  NativePlayer? get httpPlayer => _httpPlayer;

  int _volumeRevision = 0;

  Future<void> applyListeningVolume() async {
    if (!isMediaDesktop || closed) return;
    if (_currentUsesFile) {
      final player = _httpPlayer;
      await DesktopListeningVolume.apply(player);
      if (isLinuxDesktop && player != null && identical(player, _httpPlayer)) {
        _publish();
      }
      return;
    }
    if (!_ready) return;
    final revision = ++_volumeRevision;
    // AVSpeechUtterance snapshots volume at creation. Coalesce slider motion,
    // but stop a loud utterance immediately when the user mutes.
    if (isMacOSDesktop &&
        _queued.isNotEmpty &&
        DesktopListeningVolume.level.value > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (closed || !_ready || revision != _volumeRevision) return;
    }
    final restart =
        isMacOSDesktop &&
        !loading &&
        _current(_generation) &&
        _queued.isNotEmpty;
    final token = restart ? _scheduler.invalidate() : _generation;
    if (restart) {
      _resetQueue(_offset);
    }
    try {
      await _engineCall<void>(() async {
        if (closed || !_ready) return;
        if (restart && _current(token)) await SystemTts.stop();
        if (!closed && _ready) {
          await SystemTts.setVolume(
            DesktopListeningVolume.hasSelection
                ? DesktopListeningVolume.level.value
                : initialListeningVolume,
          );
        }
      });
      if (restart && _current(token)) {
        _schedulePump(token);
        await _scheduler.drained;
      } else if (isLinuxDesktop && revision == _volumeRevision) {
        _publish();
      }
    } catch (error) {
      if (restart && _current(token)) await _fail(error);
    }
  }

  bool _nativeMixAvailable = false;
  String? _startedMixPlan;
  bool get supportsNativeMix =>
      nativeBackground && !nativePreparing && _nativeMixAvailable && !closed;

  Future<void> _restoreNativeMixIndex(String path) async {
    final file = File('$path/playback-options.json');
    try {
      if (!await file.exists() || await file.length() > 2 * 1024 * 1024) return;
      final saved = jsonDecode(await file.readAsString());
      if (saved is Map) _mix = _mix.restoreNativeIndex(saved['mix']);
    } on IOException {
      // A missing or unreadable music cursor must not prevent speech resume.
    } on FormatException {
      // Keep the book's current queue when an older plan is damaged.
    }
  }

  void _readNativeMix(Map<String, dynamic> state) {
    final index = state['mixIndex'];
    if (index is int &&
        _mix.localEnabled &&
        index != _mix.localIndex &&
        index >= 0 &&
        index < _mix.localQueue.length) {
      final track = _mix.localQueue[index];
      // An online slot is intentionally anonymous. It can only be identified
      // while this instance still owns the queue it sent to the service.
      final onlineSlot =
          track.isOnline &&
          _startedMixPlan != null &&
          _startedMixPlan == _nativePlan?.path &&
          state['mixTrackId'] == null &&
          state['mixError'] == true;
      if (onlineSlot ||
          (!track.isOnline && state['mixTrackId'] == track.nativeTrackId)) {
        _mix = _mix.copyWith(localIndex: index);
        unawaited(_saveMixCursor(_mix));
      }
    }
    mixError = state['mixError'] == true ? '当前配乐或音效无法在独立后台播放，正文将继续朗读。' : null;
  }

  Future<void> _saveMixCursor(NarrationMix value) async {
    try {
      if (await value.save(book.bookId)) return;
    } on Exception {
      // Keep speech running even if the preferences store is unavailable.
    }
    if (!closed && identical(value, _mix)) {
      mixError = '未能保存本书配乐进度';
      notifyListeners();
    }
  }

  bool get supportsMix =>
      (isAndroidPlatform || isIOSPlatform) &&
      !nativeBackground &&
      !nativePreparing;
  NarrationMix _mix = const NarrationMix();
  NarrationMix get mix => _mix;
  bool _mixPlaying = false;
  bool _mixHeld = false;
  ({NarrationMix mix, double gain, bool held, String media})? _appliedMix;
  String? _onlineResolving;
  String? _onlineFailedKey;
  int _mixRevision = 0;
  int _mixEdit = 0;
  String get musicOwner => _mediaOwner;
  String get _mixRequest => '$_mediaOwner-$_mixRevision';
  String? mixError;

  Future<void> setMix(NarrationMix value) async {
    if (closed || (!supportsMix && !supportsNativeMix)) return;
    final edit = ++_mixEdit;
    final previous = _mix;
    if (value.localTrack?.queueKey != _mix.localTrack?.queueKey ||
        (value.localEnabled && !_mix.localEnabled)) {
      _onlineFailedKey = null;
    }
    _mix = value;
    if (!value.localEnabled || _onlineFailedKey == null) mixError = null;
    if (supportsNativeMix) {
      final owner = _nativeOwner!;
      try {
        if (!await NativeNarration.configure(owner, _nativePlaybackOptions)) {
          throw StateError('独立后台朗读已停止');
        }
      } catch (_) {
        if (edit == _mixEdit) _mix = previous;
        rethrow;
      }
      if (closed || owner != _nativeOwner || edit != _mixEdit) return;
    } else {
      _syncMix();
    }
    notifyListeners();
    if (!await _mix.save(book.bookId)) throw StateError('未能保存配乐');
  }

  Future<void> _resolveOnlineMusic(LocalNarrationTrack track) async {
    final key = track.queueKey;
    if (_onlineResolving == key) return;
    _onlineResolving = key;
    Object? failure;
    try {
      await ReadAloudOnlineMusic.instance.resolve(track);
    } catch (error) {
      failure = error;
    } finally {
      if (_onlineResolving == key) _onlineResolving = null;
    }
    if (closed || !_mix.localEnabled || _mix.localTrack?.queueKey != key) {
      return;
    }
    if (failure != null) {
      _onlineFailedKey = key;
      mixError = '在线配乐暂不可用，请检查登录或网络后重试';
      notifyListeners();
      return;
    }
    _onlineFailedKey = null;
    _syncMix();
  }

  void _mixFailed(String request) {
    if (closed || request != _mixRequest || _appliedMix == null) return;
    _appliedMix = null;
    mixError = '背景声音暂不可用，正文继续朗读';
    notifyListeners();
  }

  // HTTP synthesis may take seconds between cues. Pause the existing loops
  // during the gap or temporary focus loss, preserving their playheads.
  void _syncMix({bool? playing, bool hold = false}) {
    if (playing != null) {
      _mixHeld = hold && !playing && (_mixPlaying || _mixHeld);
      _mixPlaying = playing;
    }
    if (!supportsMix) return;
    final remaining = sleepRemaining;
    final gain = remaining == null
        ? 1.0
        : (remaining.inMilliseconds / 30000).clamp(0.0, 1.0);
    final active = wantPlay && !closed && _mix.enabled;
    final track = _mix.localTrack;
    final online = track != null && track.isOnline && _mix.localEnabled;
    if (online &&
        wantPlay &&
        !closed &&
        ReadAloudOnlineMusic.instance.peek(track) == null &&
        _onlineFailedKey != track.queueKey) {
      unawaited(_resolveOnlineMusic(track));
    }
    final source = online && wantPlay && !closed
        ? ReadAloudOnlineMusic.instance.peek(track)
        : null;
    final media = source == null
        ? ''
        : '${source.url}\n${source.headers.entries.map((entry) => '${entry.key}=${entry.value}').join('&')}';
    final next = active && (_mixPlaying || _mixHeld)
        ? (mix: _mix, gain: _mixHeld ? 0.0 : gain, held: _mixHeld, media: media)
        : null;
    if (next == _appliedMix) return;
    _appliedMix = next;
    ++_mixRevision;
    final request = _mixRequest;
    unawaited(
      SystemTts._call<void>('narrationMix', {
        ..._mix.levels(
          next?.gain ?? 0,
          onlineUrl: source?.url,
          onlineHeaders: source?.headers,
        ),
        'musicOwner': _mediaOwner,
        'musicSessionActive': wantPlay && !closed,
        'musicHostPlaying': _mixPlaying && !closed,
        'musicVolumeSetting': _mix.musicVolume,
        'http': _currentUsesFile,
        'hold': next?.held ?? false,
        'request': request,
      }).then<void>((_) {
        if (!closed &&
            request == _mixRequest &&
            _appliedMix != null &&
            !_mixHeld &&
            (!online || source != null) &&
            mixError != null) {
          mixError = null;
          notifyListeners();
        }
      }, onError: (Object _) => _mixFailed(request)),
    );
  }

  Duration? get sleepRemaining {
    final deadline = _sleepDeadline;
    if (deadline == null) return null;
    return Duration(milliseconds: (deadline - _clock.now).clamp(0, 1 << 53));
  }

  bool get hasSleepTimer => !_sleepChoice.isOff;
  SleepTimerChoice get sleepChoice => _sleepChoice;

  /// System and HTTP TTS share this session-local timer.
  void setSleepTimer(SleepTimerChoice choice) {
    if (closed) return;
    _cancelSleepTimers();
    _sleepChoice = choice;
    ++_sleepRevision;
    if (nativeBackground) {
      _sleepDeadline = choice.minutes == null
          ? null
          : _clock.now + choice.minutes! * 60000;
      // A dormant plan has no service yet. Its choice/deadline stays local
      // until _startNativePlan installs it atomically with the playback queue.
      if (_nativeDormantState == null &&
          !_nativeSleepHandoff &&
          !nativePreparing) {
        unawaited(_sendNativeSleep());
      }
      notifyListeners();
      return;
    }
    if (choice.chapters == 1) _cancelHttpPrewarm();
    _sleepDeadline = null;
    if (choice.minutes case final minutes?) {
      final duration = Duration(minutes: minutes);
      _sleepDeadline = _clock.now + duration.inMilliseconds;
      void expire() {
        if (closed) return;
        _syncMix(playing: false);
        cancelSleepTimer();
        unawaited(pause());
      }

      final deadline = _sleepDeadline;
      Future<void> refreshClock() async {
        await _clock.synchronize();
        if (!closed &&
            _sleepDeadline == deadline &&
            sleepRemaining == Duration.zero) {
          expire();
        }
      }

      unawaited(refreshClock());
      _sleepTimer = Timer(duration, expire);
      _sleepTicker = Timer.periodic(const Duration(seconds: 1), (_) {
        unawaited(refreshClock());
        if (sleepRemaining == Duration.zero) {
          expire();
        } else {
          _syncMix();
          notifyListeners();
        }
      });
    }
    _syncMix();
    notifyListeners();
  }

  void cancelSleepTimer() => setSleepTimer(const SleepTimerChoice.off());

  void _cancelSleepTimers() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTicker?.cancel();
    _sleepTicker = null;
  }

  /// Persists and applies a new speech rate live during active narration.
  Future<void> setLiveRate(double nextRate) async {
    final clamped = nextRate.isFinite
        ? nextRate.clamp(0.5, 5.0).toDouble()
        : 1.0;
    final current = await SystemTtsPreferences.load();
    final updated = current.copyWith(rate: clamped);
    await updated.save();
    await applyPreferences(updated);
  }

  /// Persists and applies a new pitch live during active narration.
  Future<void> setLivePitch(double nextPitch) async {
    if (isHttpTts) return;
    final clamped = nextPitch.isFinite
        ? nextPitch.clamp(0.5, 2.0).toDouble()
        : 1.0;
    final current = await SystemTtsPreferences.load();
    final updated = current.copyWith(pitch: clamped);
    await updated.save();
    await applyPreferences(updated);
  }

  /// Persists and applies a new voice live during active narration.
  Future<void> setLiveVoice(String? nextVoice) async {
    if (closed || isHttpTts) return;
    final normalized = nextVoice != null && nextVoice.trim().isNotEmpty
        ? nextVoice.trim()
        : null;
    final current = await SystemTtsPreferences.load();
    if (closed) return;
    final updated = current.copyWith(voice: normalized);
    await updated.save();
    await applyPreferences(updated);
  }

  Future<LegadoHttpTtsRule?> saveBookHttpVoice(
    LegadoHttpTtsRule source,
    String id,
  ) async {
    final next = id.isEmpty ? null : source.copyWith(selectedToneId: id);
    if (next != null && next.activeSpeaker == null) {
      throw const FormatException('音色已失效，请重新选择');
    }
    next?.validate();
    final prefs = await SharedPreferences.getInstance();
    if (closed || !httpSources.contains(source)) throw StateError('朗读音源已改变');
    final key = _httpVoiceKey(source.id);
    final saved = id.isEmpty
        ? await prefs.remove(key)
        : await prefs.setString(key, id);
    if (!saved) throw StateError('发音人保存失败');
    return next;
  }

  Future<void> setLiveHttpVoice(String id) async {
    if (closed || !isHttpTts || id == httpVoiceId) return;
    final next = await saveBookHttpVoice(httpRule!, id);
    if (closed) return;
    _bookVoice = next;
    _cancelHttpPrefetch();
    if (_text.isNotEmpty && _ready && _roles != null) {
      _offset = _httpResumeOffset();
      _resetQueue(_offset);
      if (wantPlay) await _jumpHttp(_scheduler.invalidate());
    }
    _publish();
  }

  int _preferencesRevision = 0;

  /// Applies updated [SystemTtsPreferences] to this live playback session.
  ///
  /// When playing, flushes the queued utterances and seamlessly restarts from
  /// the current sentence offset (`QUEUE_FLUSH`) so rate/pitch/voice changes
  /// take effect immediately without losing position or dropping audio focus.
  Future<void> applyPreferences(SystemTtsPreferences next) async {
    if (nativeBackground) {
      final playing = wantPlay;
      await _leaveNative();
      await _applyDartPreferences(next);
      await prepareNativeBackground(autoplay: playing);
      return;
    }
    return _applyDartPreferences(next);
  }

  Future<void> _applyDartPreferences(SystemTtsPreferences next) async {
    if (nativePreparing) cancelNativePreparation();
    if (closed) return;
    _coldClipConsumed = true;
    if (restoreCheckpoint != null) _restoredPreferences = next;
    final revision = ++_preferencesRevision;
    final rateChanged = (_rate - next.safeRate).abs() > 0.001;
    final pitchChanged = (_pitch - next.safePitch).abs() > 0.001;
    final voiceChanged = _voice != next.voice;
    final engineChanged = !isHttpTts && _engine != next.engine;
    final systemEngineChanged = _systemDefaults.engine != next.engine;
    final systemVoiceChanged = _systemDefaults.voice != next.voice;
    final updateFileSettings =
        _systemFileSynthesis &&
        (rateChanged ||
            pitchChanged ||
            systemVoiceChanged ||
            systemEngineChanged);
    String? resolvedEngine = _fileDefaultEngine;
    if (updateFileSettings) {
      try {
        resolvedEngine =
            next.engine ?? (await SystemTts.engines()).defaultEngine;
      } catch (_) {
        if (closed || revision != _preferencesRevision) return;
        rethrow;
      }
      if (closed || revision != _preferencesRevision) return;
    }

    _rate = next.safeRate;
    _pitch = next.safePitch;
    if (!isHttpTts) {
      _voice = next.voice;
      _engine = next.engine;
    }
    _systemDefaults = next;
    notifyListeners();
    if (updateFileSettings) {
      _fileDefaultEngine = resolvedEngine;
      _cancelHttpPrefetch(preserveCurrent: _currentIsHttp);
      if (engineChanged) {
        final resume = wantPlay;
        final stopped = _generation + 1;
        await _halt(keepFocus: false);
        if (closed ||
            revision != _preferencesRevision ||
            stopped != _generation) {
          return;
        }
        _resetQueue(_offset);
        _roles = null;
        _ready = false;
        if (resume && !closed) {
          wantPlay = true;
          await _begin(_generation);
        }
        return;
      }
      if (!_currentIsHttp) {
        _offset = _httpResumeOffset();
        _resetQueue(_offset);
        if (wantPlay) await _jumpHttp(_scheduler.invalidate());
        _publish();
        return;
      }
    }
    if (_usesAudioFiles && rateChanged && !_currentUsesFile) {
      _cancelHttpPrefetch();
    }

    if (_currentUsesFile) {
      final currentUsesSpeed = _httpCurrentUsesSpeed;
      if (_httpAnyUsesSpeed && rateChanged) {
        if (currentUsesSpeed) {
          _httpPaused?.clip.release();
          _httpPaused = null;
        }
        _cancelHttpPrefetch(preserveCurrent: !currentUsesSpeed);
      }
      final player = _httpPlayer;
      if (currentUsesSpeed &&
          rateChanged &&
          wantPlay &&
          _queued.containsKey(_speakingId) &&
          player?.completed != true) {
        // A new speed changes the synthesized audio. Replace only the
        // current sentence, including an outstanding synthesis request.
        _offset = _httpResumeOffset();
        _resetQueue(_offset);
        await _jumpHttp(_scheduler.invalidate());
        return;
      }
      if (!currentUsesSpeed && player != null && rateChanged) {
        try {
          final range = _queued[_speakingId];
          final settings = range == null ? null : _fileDelivery(range);
          await player.setRate(
            (settings?['roleRate'] as num?)?.toDouble() ?? _rate,
          );
        } catch (error) {
          if (!closed && identical(player, _httpPlayer)) {
            await _fail(_httpDecodeError(error));
          }
          return;
        }
      }
      if (rateChanged && wantPlay && player != null) {
        _prefetchHttp(_generation);
        _maybePrewarmHttpChapter(_generation);
      }
      _publish();
      return;
    }

    if (!_ready) return;

    if (engineChanged) {
      // Initializing another engine releases both native audio layers.
      _syncMix(playing: false);
      _roles = null;
      _ready = false;
      if (wantPlay && !loading) {
        final token = _scheduler.invalidate();
        final restartOffset = _rangeSeen ? _offset : _pieceStart;
        _offset = _safeOffset(restartOffset.clamp(0, _text.length));
        _resetQueue(_offset);
        try {
          await _begin(token);
        } catch (e) {
          if (!closed && token == _generation) await _fail(e);
        }
      }
      return;
    }

    if (!rateChanged && !pitchChanged && !voiceChanged) return;

    await _engineCall<void>(() async {
      if (rateChanged) {
        try {
          await SystemTts.setRate(_rate);
        } on MissingPluginException {
          // Allow lightweight platform mocks without setRate.
        }
      }
      if (pitchChanged) {
        try {
          await SystemTts.setPitch(_pitch);
        } on MissingPluginException {
          // Allow lightweight platform mocks without setPitch.
        }
      }
      if (voiceChanged) {
        try {
          await SystemTts.setVoice(_voice);
          _appliedVoice = _voice;
        } on MissingPluginException {
          // Allow lightweight platform mocks without setVoice.
        }
      }
    });

    if (closed) return;
    if (wantPlay && !loading && _text.isNotEmpty) {
      final token = _scheduler.invalidate();
      final restartOffset = _rangeSeen ? _offset : _pieceStart;
      _offset = _safeOffset(restartOffset.clamp(0, _text.length));
      _resetQueue(_offset);
      _schedulePump(token);
      await _scheduler.drained;
    } else {
      _publish();
    }
  }

  String _text = '';
  int _estimatedDurationMs = 0;

  // The Android media clock runs at _rate. Keep its 1x length stable across
  // speed changes and map both directions using the reader's UTF-16 offsets.
  static int _estimateSpeechMs(String text) {
    var ms = 0;
    final units = RegExp(r'[A-Za-z]+|[^\s]', unicode: true);
    for (final match in units.allMatches(text)) {
      final first = text.codeUnitAt(match.start);
      final latin =
          (first >= 65 && first <= 90) || (first >= 97 && first <= 122);
      ms += latin ? 400 : 220;
    }
    return ms < 1000 ? 1000 : ms;
  }

  /// Length of the spoken chapter-title prefix at the start of [_text], or 0
  /// when the chapter has no title (or it is already the first body text).
  int _spokenTitleLength = 0;
  int _offset = 0;
  int _pieceStart = 0;
  int _pieceEnd = 0;
  final _scheduler = NarrationScheduler();
  int get _generation => _scheduler.generation;
  NarrationPhase get phase => _scheduler.phase;
  List<({int generation, NarrationPhase phase})> get phaseHistory =>
      _scheduler.events;
  int _serial = 0;
  int _maxLength = 300;

  /// Utterances already handed to the engine, keyed by utterance id. One
  /// sentence each: most Chinese voices never report progress inside an
  /// utterance, so the sentence is the finest wash the reader can get.
  final Map<String, ({int start, int end})> _queued = {};

  /// Id of the utterance the engine has started. Events from utterances still
  /// waiting in its queue must not move the highlight.
  String? _speakingId;

  /// First character not yet handed to the engine.
  int _cursor = 0;

  /// The next `speak` must replace the engine queue instead of appending.
  bool _flushing = true;
  // Only a completed sentence or an explicit restart earns another attempt.
  bool _retriedAfterIdle = false;
  bool _ready = false;
  bool _started = false;

  /// Whether the current piece has reported an `onRangeStart`. This no longer
  /// decides the wash — a piece is one sentence — but it keeps [_offset]
  /// tracking the voice inside a long sentence, so progress and the follow
  /// page do not lag behind by a whole sentence.
  bool _rangeSeen = false;
  bool _rangeCapable = false;
  bool _appActive = true;
  StreamSubscription<dynamic>? _subscription;
  NativePlayer? _httpPlayer;
  HttpTtsCachedClip? _httpClip;
  HttpTtsCachedClip? _httpTimingClip;
  LegadoTtsSpeechTiming? _httpTiming;
  LegadoTtsSpeechWindow? _httpSpeechWindow;
  Duration? _httpTimingDuration;
  ({int start, int end})? _httpTimingRange;
  // Until create completes, native position may still be zero. Keep the
  // intended start across another pause, including the cached-file lookup.
  Duration? _httpStartPosition;
  ({
    HttpTtsCachedClip clip,
    ({int start, int end}) range,
    Duration position,
    double rate,
  })?
  _httpPaused;
  final _httpPrefetch =
      <
        int,
        ({int end, BackendRequest request, Future<HttpTtsCachedClip> future})
      >{};
  final _httpBuffered = <int, ({int end, HttpTtsCachedClip clip})>{};

  /// UTF-16 position in spokenText. Pending synthesis is deliberately excluded.
  int get bufferedSpeechOffset {
    var end = spokenOffset;
    final paused = _httpPaused;
    if (paused != null &&
        paused.clip.isValid &&
        paused.clip.cachedFile != null &&
        paused.range.end > end) {
      end = paused.range.end;
    }
    for (var changed = true; changed;) {
      changed = false;
      for (final entry in _httpBuffered.entries) {
        final contiguous =
            entry.key <= end || _text.substring(end, entry.key).trim().isEmpty;
        if (contiguous &&
            entry.value.end > end &&
            entry.value.clip.isValid &&
            entry.value.clip.cachedFile != null) {
          end = entry.value.end;
          changed = true;
        }
      }
    }
    return end.clamp(0, spokenText.length);
  }

  StreamSubscription<bool>? _httpCompleteSubscription;
  StreamSubscription<bool>? _httpPlayingSubscription;
  StreamSubscription<Duration>? _httpPositionSubscription;
  StreamSubscription<Object>? _httpErrorSubscription;
  BackendRequest? _httpRequest;
  int _httpPlayerGeneration = 0;
  bool _androidSessionFocus = false;
  Future<void>? _interruptionPause;

  Future<bool> _prepareNarrationFocus(
    int token, {
    bool resumeOnly = false,
  }) async {
    if (!isAndroidPlatform ||
        (!_systemFileSynthesis && !playbackSettings.ignoreAudioFocus)) {
      return true;
    }
    await _scheduler.notificationReady;
    if (!_current(token)) return false;
    _androidSessionFocus = true;
    final granted = await NativePlayer.requestNarrationFocus(
      _mediaOwner,
      resumeOnly: resumeOnly,
    );
    if (!_current(token)) {
      if (closed || !wantPlay) {
        await NativePlayer.releaseNarrationFocus(_mediaOwner);
      }
      return false;
    }
    if (!granted) {
      if (resumeOnly) {
        await _pauseForInterruption();
      } else {
        await pause();
      }
      return false;
    }
    return true;
  }

  Timer? _progressNotification;
  int? _publishedPercent;
  int? _publishedBucketSeconds;
  late final _androidRate = Float32List(1);
  Future<void>? _closeFuture;
  BackendRequest? _loadRequest;
  TextReplacementCancellation? _replacementCancellation;

  ReaderEpubNavigationNode? _logical;
  int _spokenBase = 0;
  int _fullSpeechLength = 0;
  int get physicalSpokenOffset =>
      _spokenBase + (_currentUsesFile ? _httpResumeOffset() : _offset);
  // A completed range often ends just before a separator. A new engine
  // must start at the next readable entry, not wait for a nonexistent cue.
  ({int index, int offset, int? sourceOffset}) get enginePosition {
    if (completed) {
      final target = directoryIndex + 1 < directory.length
          ? directoryIndex + 1
          : directoryIndex;
      if (_logical == null) {
        final canonical = ReaderChapterOrder.instance.indexOfChapter(
          book.chapters,
          directory[target].itemId,
        );
        return (index: canonical, offset: 0, sourceOffset: null);
      }
      final entry = _outline!.readable[target];
      return (index: entry.sectionIndex!, offset: 0, sourceOffset: entry.start);
    }
    return (
      index: canonicalIndex,
      offset: physicalSpokenOffset,
      sourceOffset: null,
    );
  }

  String? _originalSpeech;
  String get chapterTitle => _logical?.label ?? chapter.title;

  // The media session and reader always address the original chapter. The
  // player controls use separate identities for ranges sharing that chapter.
  late EpubChapterIndex? _outline = book.outline;
  List<Chapter>? _directoryCache;
  void _syncOutlineOrder() {
    if (_outline == null) return;
    final next = book.outline?.ordered(
      ReaderChapterOrder.instance.isReversed(book.bookId),
    );
    if (identical(next, _outline)) return;
    final active = _logical;
    _outline = next;
    _directoryCache = null;
    if (active != null) {
      _logical = next?.at(active.sectionIndex!, active.start!);
    }
  }

  List<Chapter>? get _logicalDirectory => _directoryCache ??= _outline?.readable
      .map(
        (node) => Chapter(
          itemId: '${node.chapterId}#${node.start}',
          title: node.label,
          volumeName: '',
          wordCount: node.words,
        ),
      )
      .toList(growable: false);
  List<Chapter> get directory =>
      _logical == null ? _chapters : _logicalDirectory!;
  int get directoryIndex =>
      _logical == null ? index : _outline!.readableIndex(_logical!);
  String get directoryId => directory[directoryIndex].itemId;
  String get speechId => _logical == null
      ? chapter.itemId
      : '${chapter.itemId}@${_logical!.start}';

  Future<void> openDirectoryEntry(int target, {bool autoplay = true}) async {
    if (target < 0 || target >= directory.length) return;
    if (_logical == null) return openChapter(target, autoplay: autoplay);
    final node = _outline!.readable[target];
    final i = _chapters.indexWhere((c) => c.itemId == node.chapterId);
    if (i >= 0) {
      await openChapter(i, sourceOffset: node.start, autoplay: autoplay);
    }
  }

  // Translate the complete physical section's source coordinates in one pass.
  // Images and code occupy source space but do not enter the spoken text.
  static ({
    String text,
    int offset,
    int base,
    ReaderEpubNavigationNode? logical,
  })
  _projectSpeech({
    required EpubChapterIndex? outline,
    required int section,
    required TextReplacementResult display,
    required String title,
    required String text,
    required int titleLength,
    required int offset,
    int? sourceOffset,
  }) {
    final fullLength = text.length;
    var base = 0;
    ReaderEpubNavigationNode? logical;
    ({String text, int offset, int base, ReaderEpubNavigationNode? logical})
    result() => (text: text, offset: offset, base: base, logical: logical);
    if (outline == null) return result();
    final entries = outline.section(section);
    if (entries.isEmpty) return result();
    if (entries.first.sectionIndex != section) {
      logical = entries.first;
      if (titleLength > 0 && fullLength > titleLength) {
        base = titleLength + 1;
        text = text.substring(base);
        offset = (offset - base).clamp(0, text.length);
      }
      return result();
    }
    final source = display.source;
    final body = source.readingBody(title);
    var raw = title.isEmpty ? 0 : title.length + 1;
    var spoken = titleLength == 0 ? 0 : titleLength + 1;
    final positions = <int, int>{0: 0};
    final boundaries = <int>{
      for (final entry in entries) entry.start!,
      ?sourceOffset,
    }.toList()..sort();
    var cursor = 0;
    for (final (index, block) in body.blocks.indexed) {
      raw += body.sourceGapBefore(index);
      final blockIndex = body.sourceIndex(index);
      if (blockIndex >= display.content.blocks.length) return result();
      final shown = display.content.blocks[blockIndex];
      final end = raw + block.readerText.length;
      while (cursor < boundaries.length && boundaries[cursor] <= end) {
        final boundary = boundaries[cursor++];
        if (boundary == 0) continue;
        final local = (boundary - raw).clamp(0, block.readerText.length);
        final delta = shown is ChapterParagraph
            ? display.paragraphMaps[blockIndex]?.toDisplay(
                    local,
                    bias: TextBoundaryBias.start,
                  ) ??
                  local
            : 0;
        positions[boundary] = (spoken + delta).clamp(0, text.length);
      }
      if (shown is ChapterParagraph) spoken += shown.text.length + 1;
      raw = end + 1;
    }
    if (sourceOffset != null) offset = positions[sourceOffset] ?? offset;
    final active = sourceOffset == null
        ? entries.lastWhere(
            (e) => (positions[e.start] ?? text.length) <= offset,
            orElse: () => entries.first,
          )
        : outline.at(section, sourceOffset)!;
    final start = positions[active.start] ?? 0;
    final end = positions[active.end] ?? text.length;
    logical = active;
    base = start;
    text = end <= start ? '' : text.substring(start, end);
    offset = (offset - start).clamp(0, text.length);
    return result();
  }

  void _selectSpeechRange(
    int section,
    TextReplacementResult display,
    int? sourceOffset,
  ) {
    final projected = _projectSpeech(
      outline: _outline,
      section: section,
      display: display,
      title: chapter.title,
      text: _text,
      titleLength: _spokenTitleLength,
      offset: _offset,
      sourceOffset: sourceOffset,
    );
    _text = projected.text;
    _offset = projected.offset;
    _spokenBase = projected.base;
    _logical = projected.logical;
  }

  Chapter get chapter => _chapters[index];
  int get spokenOffset => _offset;
  bool get preciseSpeechProgress =>
      _rangeSeen || _rangeCapable || _currentUsesFile;
  bool get canSeekSentence =>
      !closed &&
      (!loading || (_usesAudioFiles && _httpRequest != null)) &&
      error == null &&
      _text.isNotEmpty;
  String get spokenText => _text;
  int get speechLimit => _maxLength;

  /// 展示和实际入队使用相同的正文、标题前缀、引擎长度上限和角色边界。
  ({int start, int end, int? line, String? voice})? nextCue(int cursor) {
    final cue = nextNarrationCue(
      _text,
      _skipReadAloudTitle(cursor),
      maxLength: _maxLength,
      trailerAllowance: _systemFileSynthesis ? 16 : 0,
      roles: _roles,
      voice: _voice,
    );
    if (cue == null || !playbackSettings.readByPage) return cue;
    for (final page in _readAloudPages) {
      if (page.end <= cue.start || page.end >= cue.end) continue;
      final end = _safeOffset(page.end);
      if (end <= cue.start) continue;
      return (start: cue.start, end: end, line: cue.line, voice: cue.voice);
    }
    return cue;
  }

  double get progress =>
      _text.isEmpty ? 0 : (_offset / _text.length).clamp(0, 1);
  bool get _allowed =>
      !(isLinuxDesktop && DesktopSystemSession.instance.suspended) &&
      (_appActive || AudioPreferences.instance.backgroundPlayback.value);

  final String _mediaOwner = NativePlayer.allocateRemoteOwner();

  // Keep no book or text alive for diagnostics. Late callbacks from a replaced
  // player cannot overwrite the newer session's snapshot.
  static WeakReference<SystemTtsPlayback>? _lastPlayback;
  static String? _lastReport;
  static String get diagnosticReport =>
      _lastPlayback?.target?._report() ?? _lastReport ?? '尚无朗读会话';
  String _lastFailure = '无';
  int? _nativeFailureCode;
  String? _lastSystemEngine;
  String? _lastSystemVoice;
  String _lastPath = '等待首句';

  void _recordFailure(Object e) {
    _nativeFailureCode = null;
    if (e is SystemTtsFileFailure) {
      _lastFailure = e.kind.message;
      _nativeFailureCode = e.nativeCode;
    } else if (e is _LocalPlaybackFailure) {
      _lastFailure = '本机解码或播放失败';
    } else if (e is LegadoHttpTtsException) {
      _lastFailure = 'HTTP 合成失败';
    } else if (e is PlatformException) {
      _lastFailure = switch (e.code) {
        'not_ready' || 'speak_failed' => '引擎拒绝直读',
        'audio_focus' => '未取得播放焦点',
        'voice_unavailable' => '音色不可用',
        _ => '平台调用失败',
      };
    } else {
      _lastFailure = '播放异常';
    }
  }

  String _report() {
    final capability = SystemTtsFileSynthesizer.capability(
      _lastSystemEngine,
      _lastSystemVoice,
    );
    return [
      if (nativeBackground)
        '最近路径 独立后台朗读'
      else
        '朗读模式 ${narrationMode.label} · 最近路径 $_lastPath',
      '系统文件合成 ${switch (capability) {
        SystemTtsFileCapability.available => "已成功",
        SystemTtsFileCapability.rejected => "引擎拒绝",
        _ => "尚未验证",
      }}',
      '直读重连 $_reconnections 次 · 回退 ${_fallbackReason?.message ?? "无"}',
      '最近异常 $_lastFailure${_nativeFailureCode == null ? "" : " ($_nativeFailureCode)"}',
      '会话记录 ${phaseHistory.map((e) => "${e.generation}.${e.phase.name}").join(" → ")}',
    ].join('\n');
  }

  /// Engine switches use the live position in the book's canonical order.
  /// Keep book.startIndex tied to initialContent for the original chapter.
  void start({
    ({int index, int offset})? resumeAt,
    int? resumeSourceOffset,
    bool autoplay = true,
    bool paused = false,
  }) {
    if (_started || closed) return;
    if (resumeAt != null) index = resumeAt.index;
    _started = true;
    if (isAndroidPlatform) {
      _lastPlayback = WeakReference(this);
      _lastReport = null;
    }
    if (restoreCheckpoint?['nativeActive'] == true) {
      _attachingOwner = restoreCheckpoint?['nativeOwner'] as String?;
    }
    final startPaused = paused || !autoplay;
    _coldPaused = startPaused;
    final savedPreferences = restoreCheckpoint?['preferences'];
    if (savedPreferences is Map) {
      _systemDefaults = SystemTtsPreferences(
        engine: savedPreferences['engine'] as String?,
        voice: savedPreferences['voice'] as String?,
        rate: (savedPreferences['rate'] as num?)?.toDouble() ?? 1,
        pitch: (savedPreferences['pitch'] as num?)?.toDouble() ?? 1,
      );
      _restoredPreferences = _systemDefaults;
      _engine = isHttpTts ? 'http:${httpRule!.id}' : _systemDefaults.engine;
      _voice = _systemDefaults.voice;
      _rate = _systemDefaults.safeRate;
      _pitch = _systemDefaults.safePitch;
    }
    _checkpointOwner = _checkpointStore?.claim();
    if (!startPaused) _preparePlayback();
    LegadoHttpTtsStore.instance.addListener(_httpRuleChanged);
    cacheSettings.addListener(_cacheSettingsChanged);
    // Rule updates can occur while this book waits for history or ownership,
    // before this session has subscribed to future changes.
    if (book.replacementStore.snapshot.revision !=
        book.replacementSnapshot.revision) {
      _replacementChanged();
      return;
    }
    WidgetsBinding.instance.addObserver(this);
    if (isLinuxDesktop) {
      DesktopSystemSession.instance.addListener(_systemSessionChanged);
    }
    book.replacementStore.changes.addListener(_replacementChanged);
    if (isAndroidPlatform && book.coverUrl.isNotEmpty) {
      BookCoverPreferences.instance.addListener(_syncNotification);
    }
    _appActive =
        WidgetsBinding.instance.lifecycleState == null ||
        playbackAppIsActive(WidgetsBinding.instance.lifecycleState!);
    AudioPreferences.instance.backgroundPlayback.addListener(
      _preferencesChanged,
    );
    if (!isHttpTts || isAndroidPlatform) {
      _listenSystemEvents();
    }
    NativePlayer.setRemoteCommandHandler(
      owner: _mediaOwner,
      onBecomingNoisy: () => unawaited(pause()),
      onSetting: (property, value) async {
        if (closed) throw StateError('Closed TTS');
        if (_currentUsesFile) {
          final player = _httpPlayer;
          if (player == null) throw StateError('HTTP 朗读播放器尚未就绪');
          if (property == 'Volume') {
            await player.setVolume(value);
            if (isMediaDesktop && !closed && identical(player, _httpPlayer)) {
              DesktopListeningVolume.select(value);
            }
            return value;
          }
          await setLiveRate(value);
          return _rate;
        }
        await SystemTts._call<void>(
          property == 'Volume' ? 'setVolume' : 'setRate',
          {property == 'Volume' ? 'volume' : 'rate': value},
        );
        if (closed) throw StateError('Closed TTS');
        final settings = await SystemTts._call<Map>('getPlaybackSettings');
        final actual =
            (settings![property == 'Volume' ? 'volume' : 'rate'] as num)
                .toDouble();
        if (isMediaDesktop && property == 'Volume' && !closed) {
          DesktopListeningVolume.select(actual);
        }
        return actual;
      },
      onAction: (action) {
        if (closed) return;
        switch (action) {
          case 'interruptionPause':
            unawaited(_pauseForInterruption());
          case 'interruptionResume':
            _focusGained();
          case 'interruptionStop':
            unawaited(_stopForFocusLoss());
          case 'play':
            unawaited(resume());
          case 'pause':
            unawaited(pause());
          case 'playPause':
            unawaited(toggle());
          case 'prev':
            if (playbackSettings.mediaButtonParagraph) {
              _moveReadAloudParagraph(false);
            } else {
              unawaited(openDirectoryEntry(directoryIndex - 1));
            }
          case 'next':
            if (playbackSettings.mediaButtonParagraph) {
              _moveReadAloudParagraph(true);
            } else {
              unawaited(openDirectoryEntry(directoryIndex + 1));
            }
          case 'serviceStopped':
            if (nativeBackground) return;
            unawaited(close());
            onStop();
          case 'stop':
            onStop();
        }
      },
      onSeek: (milliseconds) {
        if (_estimatedDurationMs > 0) {
          _seekSpeech(milliseconds);
        } else if (_currentUsesFile) {
          unawaited(_httpSeek(milliseconds));
        }
      },
    );
    unawaited(
      _startOrdered(
        resumeAt?.offset ?? book.startOffset,
        resumeAt == null ? book.initialSourceOffset : resumeSourceOffset,
        paused: startPaused,
      ),
    );
  }

  Future<void> _startOrdered(
    int startOffset,
    int? sourceOffset, {
    bool paused = false,
  }) async {
    final token = _generation;
    final preparation = taskLog.begin(
      bookId: book.bookId,
      chapter: canonicalIndex,
      stage: ReadAloudTaskStage.preparingChapter,
    );
    try {
      await cacheSettings.load();
      _thoughtEnabled =
          (await SharedPreferences.getInstance()).get(_thoughtKey) != false;
      await playbackSettings.load();
      if (closed || token != _generation) return;
      await _syncReadAloudNativePolicy();
      if (identical(_httpCache, _sharedHttpCache)) {
        // Direct speech needs no audio cache. Apply its budget without
        // blocking chapter preparation on a scan of unrelated audio files.
        unawaited(
          _httpCache.updateMaxBytes(
            cacheSettings.capacityBytes,
            trimNow: false,
          ),
        );
      }
      await LegadoHttpTtsStore.instance.load();
      // Freeze the approved services even if the first HTTP use is a later
      // role preview in a system-only session.
      _capturedSources ??= _snapshotSources();
      if (supportsMix) _mix = await NarrationMix.load(book.bookId);
      await ReaderChapterOrder.instance.load();
      if (closed || token != _generation || error != null) return;
      final chapterId = chapter.itemId;
      _chapters = ReaderChapterOrder.instance.chapters(
        book.bookId,
        book.chapters,
      );
      index = ReaderChapterOrder.instance.indexOfChapter(
        _chapters,
        chapterId,
        fallback: index,
      );
      _syncOutlineOrder();
      _unsubscribeOrder = ReaderChapterOrder.instance.subscribe(
        book.bookId,
        _orderChanged,
      );
      _historyTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (wantPlay && !loading) unawaited(_persistProgress());
      });
      final liveOnly = paused && restoreCheckpoint?['nativeActive'] == true;
      if (isAndroidPlatform &&
          await _attachExistingNative(liveOnly: liveOnly)) {
        // Only an explicit resume may start a saved plan. Attaching a live
        // service preserves its actual play/pause state.
        if (!paused &&
            !closed &&
            token == _generation &&
            _nativeDormantState != null) {
          await resume();
        }
        return;
      }
      if (liveOnly || closed || token != _generation) {
        if (liveOnly && !closed && token == _generation) {
          // A failed automatic attach only retires the UI. Do not translate
          // a missing manifest or changed source into a user stop command.
          _attachingOwner = null;
          onStop();
        }
        return;
      }
      await openChapter(
        index,
        offset: startOffset,
        sourceOffset: sourceOffset,
        autoplay: !paused,
      );
      preparation.update(
        error == null && !closed
            ? ReadAloudTaskStage.chapterReady
            : ReadAloudTaskStage.failed,
      );
    } catch (e) {
      preparation.update(ReadAloudTaskStage.failed);
      if (!closed && token == _generation) await _fail(e);
    } finally {
      preparation.update(ReadAloudTaskStage.cancelled);
    }
  }

  Future<void> _orderChanged() async {
    if (nativeBackground) await _leaveNative();
    if (nativePreparing) cancelNativePreparation();
    if (closed || _chapters.isEmpty) return;
    final chapterId = chapter.itemId;
    _cancelHttpPrewarm();
    _chapters = ReaderChapterOrder.instance.chapters(
      book.bookId,
      book.chapters,
    );
    index = ReaderChapterOrder.instance.indexOfChapter(
      _chapters,
      chapterId,
      fallback: index,
    );
    _syncOutlineOrder();
    // The engine only queues sentences from this identity. Remapping its
    // index leaves the spoken character and queued sentences untouched.
    _publish();
    await _persistProgress();
  }

  Future<void> openChapter(
    int next, {
    int offset = 0,
    int? sourceOffset,
    bool afterInterruption = false,
    bool autoplay = true,
    bool refresh = false,
  }) async {
    if (nativeBackground) {
      await _seekNativeOffset(next, offset);
      if (autoplay) await _nativeCommand('play');
      return;
    }
    if (nativePreparing) cancelNativePreparation();
    IosAudioSession.cancelInterruption(_mediaOwner);
    if (closed || next < 0 || next >= _chapters.length) return;
    castSession.cancel();
    final token = _scheduler.invalidate();
    // Each chapter gets its own preparation deadline.
    _preparedPlayback();
    if (autoplay) {
      _coldPaused = false;
      _preparePlayback();
    }
    final target = _chapters[next];
    final warmed = _httpWarmDisplay;
    final useWarm =
        !refresh &&
        warmed != null &&
        warmed.id == target.itemId &&
        warmed.edit ==
            ReaderStyleStore.instance.chapterContentEdit(
              book.bookId,
              target.itemId,
            );
    _syncMix(playing: false);
    unawaited(_persistProgress());
    _estimatedDurationMs = 0;
    _loadRequest?.cancel();
    _replacementCancellation?.cancel();
    final cancellation = _replacementCancellation =
        TextReplacementCancellation();
    final request = _loadRequest = BackendRequest();
    _cancelHttpPrefetch();
    _httpRequest?.cancel();
    _httpRequest = null;
    await _disposeHttpPlayer();
    if (closed || token != _generation) return;
    _resetQueue(_offset);
    wantPlay = autoplay && _allowed;
    loading = true;
    completed = false;
    error = null;
    index = next;
    _logical = null;
    _originalSpeech = null;
    _spokenBase = 0;
    _text = '';
    _roles = null;
    _spokenTitleLength = 0;
    _readAloudPages = const [];
    _displayContent = null;
    // The old piece belongs to the previous chapter's coordinates; keeping it
    // would let the reader paint a range that now points into other text.
    _pieceStart = 0;
    _pieceEnd = 0;
    _offset = offset;
    _publish();
    try {
      // Initial chapter loading also needs a session owner; _begin runs only
      // after the text arrives. Complete audio handoff before claiming it.
      if (isAndroidPlatform &&
          wantPlay &&
          !NativePlayer.ownsRemoteOwner(_mediaOwner)) {
        await beforePlay();
        if (!_current(token)) return;
        NativePlayer.claimRemoteOwner(_mediaOwner);
        _syncNotification();
      }
      await _scheduler.notificationReady;
      if (closed || token != _generation) return;
      if (isAndroidPlatform && wantPlay) {
        await _selectSystemPath(token);
        if (!_current(token) ||
            !await _prepareNarrationFocus(
              token,
              resumeOnly: afterInterruption,
            )) {
          return;
        }
      }
      if (_nativeReady || _activeSystem || (!isHttpTts && wantPlay)) {
        _activeSystem = false;
        await _engineCall<void>(() => SystemTts.stop());
      }
      if (closed || token != _generation) return;
      final sourceIndex = book.chapters.indexWhere(
        (c) => c.itemId == target.itemId,
      );
      if (sourceIndex < 0) throw StateError('章节已不在目录中');
      final verify = book.verifyEpubChapter;
      if (_outline != null && verify != null) {
        try {
          await verify(target.itemId);
        } on Exception {
          if (closed || token != _generation) return;
          // Narration can outlive the reader. Preserve the saved text, but
          // never use a stale EPUB range to slice it or write progress.
          _outline = null;
          _directoryCache = null;
        }
        if (closed || token != _generation) return;
      }
      final content = useWarm
          ? warmed.display
          : await book
                .loadDisplay(
                  sourceIndex,
                  request: request,
                  cancellation: cancellation,
                  refresh: refresh,
                )
                .timeout(
                  const Duration(seconds: 30),
                  onTimeout: () {
                    request.cancel();
                    throw TimeoutException('正文加载超时');
                  },
                );
      if (closed || token != _generation) return;
      _displayContent = content;
      final spoken = systemTtsSpokenText(
        chapter.title,
        content.bodyBlocks(chapter.title),
      );
      _text = spoken.text;
      _spokenTitleLength = spoken.titleLength;
      _fullSpeechLength = _text.length;
      _selectSpeechRange(sourceIndex, content, sourceOffset);
      if (_logical != null) {
        _originalSpeech = spoken.text;
      }
      // Empty chapters and restored silent tails have no completion callback.
      if (nextSentenceRange(_text, _offset, maxLength: 300) == null) {
        loading = false;
        if (wantPlay) {
          await _advance(token);
        } else {
          _publish();
        }
        return;
      }

      if ((isAndroidPlatform || isIOSPlatform) && !isHttpTts) {
        _estimatedDurationMs = _estimateSpeechMs(_text);
      }
      _offset = _safeOffset(_offset.clamp(0, _text.length));
      _offset = _skipReadAloudTitle(_offset);
      if (!wantPlay) {
        if (!_ready) await _loadDefaults(token);
        if (closed || token != _generation) return;
        await _loadRoles(token);
        if (closed || token != _generation) return;
      }
      loading = false;
      unawaited(_persistProgress());
      if (wantPlay) {
        await _begin(token, afterInterruption: afterInterruption);
      } else {
        _publish();
      }
    } catch (e) {
      if (!closed && token == _generation) await _fail(e);
    } finally {
      if (identical(_loadRequest, request)) _loadRequest = null;
    }
  }

  Future<void> _loadDefaults(int token) async {
    final prefs = _restoredPreferences ?? await SystemTtsPreferences.load();
    final voices = _voicePreferences ??= await SharedPreferences.getInstance();
    if (closed || token != _generation) return;
    if (isHttpTts) {
      final saved = voices.getString(_httpVoiceKey(httpRule!.id));
      _bookVoice = httpRule!.speakers.any((speaker) => speaker.id == saved)
          ? httpRule!.copyWith(selectedToneId: saved)
          : null;
    }
    _systemDefaults = prefs;
    final engine = isHttpTts ? 'http:${httpRule!.id}' : prefs.engine;
    if (_engine != engine) _roles = null;
    _engine = engine;
    _voice = isHttpTts ? null : prefs.voice;
    _rate = prefs.safeRate;
    _pitch = prefs.safePitch;
  }

  Future<void> _loadRoles(int token) async {
    if (_roles != null) return;
    final script = NarrationRoles(
      book.bookId,
      speechId,
      _text,
      _engine,
      position: (chapter: canonicalIndex, base: _spokenBase),
    );
    await script.load(
      originalId: chapter.itemId,
      originalText: _originalSpeech,
      originalOffset: _spokenBase,
    );
    if (!closed && token == _generation && script.engine == _engine) {
      if (script.enabled) unawaited(NarrationRoles.prepareNames());
      _roles = script;
    }
  }

  Future<void> _begin(int token, {bool afterInterruption = false}) async {
    _coldPaused = false;
    _preparePlayback();
    // A restored chapter-end position has no decoder to emit completion.
    // Advance before scheduling the pump, whose queue also owns the next chapter.
    if (nextCue(_offset) == null) {
      await _advance(token);
      return;
    }
    // A seek during audio handoff or engine initialization changes the
    // starting offset. Only this generation may start speech once ready.
    if (isAndroidPlatform && !isHttpTts) loading = true;
    await beforePlay();
    if (!_current(token)) return;
    if (isMediaDesktop || isAndroidPlatform) {
      NativePlayer.claimRemoteOwner(_mediaOwner);
    }
    if (isIOSPlatform) {
      NativePlayer.claimRemoteOwner(_mediaOwner);
      if (!await IosAudioSession.prepare(owner: _mediaOwner, mode: 'audio')) {
        if (_current(token)) {
          wantPlay = false;
          loading = false;
          _publish();
        }
        return;
      }
      if (!_current(token)) return;
    }
    if (!_ready) {
      loading = true;
      _publish();
      await _loadDefaults(token);
      if (!_current(token)) return;
      final prefs = _systemDefaults;
      // A pending pause/stop must land before a new engine starts, but the
      // initialization itself stays cancellable: pause() must not wait for a
      // slow engine handshake before it can invalidate this generation.
      await _scheduler.engineReady;
      if (!_current(token)) return;
      if (isAndroidPlatform) {
        await _selectSystemPath(token);
        if (!_current(token)) return;
        if (_systemFileSynthesis) {
          _fileDefaultEngine =
              prefs.engine ?? (await SystemTts.engines()).defaultEngine;
        }
        if (!_current(token)) return;
      }
      if (isHttpTts || _systemFileSynthesis) {
        _maxLength = 300;
        if (isAndroidPlatform) _expression = 2;
      } else {
        _maxLength = (await SystemTts.initialize(prefs)).clamp(2, 300);
        _nativeReady = true;
        _nativeEngine = prefs.engine;
        if (!_current(token)) return;
        if (isLinuxDesktop && !DesktopListeningVolume.hasSavedLevel) {
          _speechVolume = prefs.volume ?? .5;
          try {
            final settings = await SystemTts._call<Map>('getPlaybackSettings');
            final level = settings?['volume'];
            if (level is num && level.isFinite && level >= 0 && level <= 1) {
              _speechVolume = level.toDouble();
            }
          } catch (_) {
            // Older runners may only support setting the volume.
          }
          if (!_current(token)) return;
        }
        _expression = 0;
        if (isAndroidPlatform || isIOSPlatform) {
          _expression = await _directDeliverySupport();
        }
        if (!_current(token)) return;
        _appliedVoice = _voice;
      }
      _ready = true;
      if (isMediaDesktop && !isHttpTts && DesktopListeningVolume.hasSelection) {
        await applyListeningVolume();
        if (!_current(token)) return;
      }
    }
    if (!await _prepareNarrationFocus(token, resumeOnly: afterInterruption) ||
        !_current(token)) {
      return;
    }
    await _loadRoles(token);
    if (!_current(token)) return;
    final original = _roles;
    if (original != null &&
        original.enabled &&
        _httpPaused == null &&
        !afterInterruption) {
      final originalId = chapter.itemId, originalText = _originalSpeech;
      final offset = _spokenBase;
      bool current() =>
          _current(token) &&
          identical(_roles, original) &&
          original.engine == _engine &&
          original.chapterId == speechId;
      final assigned = await castSession.prepare(
        roles: original,
        current: current,
        catalogue: castingOptions,
        speakers: castingSpeakers,
        reload: () async {
          final roles = NarrationRoles(
            original.bookId,
            original.chapterId,
            original.text,
            original.engine,
            position: original.position,
          );
          await roles.load(
            originalId: originalId,
            originalText: originalText,
            originalOffset: offset,
          );
          return roles;
        },
      );
      if (!_current(token)) return;
      if (assigned != null &&
          assigned.castingSnapshot != original.castingSnapshot &&
          current()) {
        _roles = assigned;
        _httpRanges = null;
        _cancelHttpPrefetch();
      }
    }
    loading = false;
    if (_httpCurrentUsesSpeed &&
        _httpPaused != null &&
        _httpPaused!.rate != _rate) {
      _httpPaused!.clip.release();
      _httpPaused = null;
    }
    final paused = _httpPaused;
    _httpPaused = null;
    _resetQueue(
      paused?.range.start ?? _offset,
      preserveIdleRetry: afterInterruption,
    );
    _httpPaused = paused;
    _schedulePump(token);
    await _scheduler.drained;
  }

  bool _current(int token) => _scheduler.accepts(token) && wantPlay && _allowed;

  bool get _canSeekSpeech =>
      !closed && _allowed && error == null && _estimatedDurationMs > 0;

  void _seekSpeech(int milliseconds) {
    // The previous chapter can still be on the platform while a notification
    // is in flight, even after the next chapter's text has loaded.
    if (!_canSeekSpeech ||
        !NativePlayer.ownsRemoteChapter(_mediaOwner, speechId)) {
      return;
    }
    _seekOffset((milliseconds / _estimatedDurationMs * _text.length).round());
  }

  /// 页面直接提供句首的 UTF-16 偏移，不经由通知栏的估算时长换算。
  void seekToSentence(String chapterId, int offset) {
    if (!canSeekSentence ||
        !_allowed ||
        speechId != chapterId ||
        _sampleId != null) {
      return;
    }
    _seekOffset(offset);
  }

  void _seekOffset(int target) {
    if (nativeBackground) {
      unawaited(_seekNativeOffset(index, target));
      return;
    }
    // Leave a playable character at the end. A whitespace-only suffix never
    // produces an utterance, so there would be no completion callback.
    final last = lastSpeechOffset(_text);
    if (last < 0) return;
    final safeTarget = _safeOffset(target.clamp(0, last));
    final range = _queued[_speakingId];
    final player = _httpPlayer;
    if (wantPlay &&
        _httpActiveRule != null &&
        range != null &&
        player != null &&
        !player.completed &&
        safeTarget >= range.start &&
        safeTarget < range.end) {
      final timing = _httpSpeechTiming(range, player.duration);
      if (timing != null) {
        _offset = safeTarget;
        completed = false;
        unawaited(
          _httpSeek(
            timing.position(safeTarget - range.start).inMilliseconds,
            persist: true,
          ),
        );
        _publish(seeked: true);
        return;
      }
    }
    _offset = safeTarget;
    _resetQueue(_offset);
    _rangeSeen = false;
    _pieceStart = _pieceEnd = _offset;
    completed = false;
    if (_usesAudioFiles && wantPlay) {
      unawaited(_jumpHttp(_scheduler.invalidate()));
    } else if (wantPlay && !loading) {
      // The first utterance flushes both the playing and queued sentences.
      _schedulePump(_scheduler.invalidate());
    } else {
      _publish(seeked: true);
    }
    unawaited(_persistProgress());
  }

  int _safeOffset(int offset) {
    if (offset > 0 && offset < _text.length) {
      final unit = _text.codeUnitAt(offset);
      if (unit >= 0xdc00 && unit <= 0xdfff) return offset - 1;
    }
    return offset;
  }

  /// Drops the engine side of the session and rewinds the enqueue cursor.
  void _resetQueue(int offset, {bool preserveIdleRetry = false}) {
    _httpPaused?.clip.release();
    _httpPaused = null;
    _httpSampleRequest?.cancel();
    _httpRanges = null;
    _sampleId = null;
    _queued.clear();
    _speakingId = null;
    _cursor = offset;
    _flushing = true;
    if (!preserveIdleRetry) _retriedAfterIdle = false;
  }

  /// Keeps the engine queue one sentence ahead of the voice.
  ///
  /// Speaking a sentence and waiting for `done` before the next one leaves an
  /// audible hole every few seconds, so the next utterance is appended while
  /// the current one plays. One ahead is enough to hide the start latency and
  /// still stops promptly.
  Future<void> _pump(int token, {required bool retryAfterIdle}) async {
    if (!_current(token)) return;
    if (_httpPlayer != null || _httpRequest != null) return;
    final upcoming = nextCue(_httpPaused?.range.start ?? _cursor);
    if (upcoming == null && _queued.isEmpty && _httpPaused == null) {
      // Settings can restart from the last punctuation callback. Opening
      // another chapter waits on the pump queue so never await it inside.
      unawaited(_advance(token));
      return;
    }
    if (upcoming != null && _voiceUsesFile(upcoming.voice)) {
      if (_queued.isNotEmpty) return;
      if (_activeSystem) {
        _activeSystem = false;
        await _engineCall<void>(SystemTts.stop);
      }
      if (_current(token)) await _pumpHttp(token);
      return;
    }
    // Re-checked per sentence: a pause inside the loop must not enqueue more.
    // The macOS flutter_tts bridge has one callback ID and no per-sentence
    // start events. Keep its ID bound to the utterance actually playing.
    // 部分引擎在真正播出时才读取音色。分角色时不预排另一种音色。
    final queueDepth =
        isMacOSDesktop || _roles?.enabled == true || playbackSettings.readByPage
        ? 1
        : 2;
    while (_current(token) && _queued.length < queueDepth) {
      final cue = nextCue(_cursor);
      if (cue == null) return;
      final range = (start: cue.start, end: cue.end);
      final voice = cue.voice;
      if (_voiceUsesFile(voice)) return;
      if (narrationMode == NarrationMode.file) {
        throw StateError('该角色需要系统文件合成，请切换智能模式或系统直读');
      }
      _cursor = range.end;
      final id = '${identityHashCode(this)}-${++_serial}';
      _queued[id] = range;
      final roleEngine = SystemTtsVoiceBinding.isEncoded(voice)
          ? SystemTtsVoiceBinding.decode(voice!).engine ??
                _systemDefaults.engine
          : _systemDefaults.engine;
      // A backend handoff or initialize() releases native audio focus. The
      // first utterance must request focus again rather than append to a queue.
      final flush =
          _flushing ||
          isMacOSDesktop ||
          !_activeSystem ||
          !_nativeReady ||
          _nativeEngine != roleEngine;
      _flushing = false;
      // A drained queue can be refilled without a flush (e.g. a role change).
      // Engines that skip onStart still need a current sentence for ranges
      // and for recovery if the new utterance never completes.
      if (flush || (isAndroidPlatform && _queued.length == 1)) {
        _show(id, range);
      }
      if (flush) {
        // Android 15+ requires foreground eligibility before requesting audio
        // focus.
        await _scheduler.notificationReady;
        if (!_current(token) || !_queued.containsKey(id)) return;
      }
      await _engineCall<void>(() async {
        if (!_current(token)) return;
        if (!_nativeReady ||
            isHttpTts ||
            SystemTtsVoiceBinding.isEncoded(voice) ||
            _nativeEngine != _systemDefaults.engine) {
          await _ensureRoleSystem(voice, token);
        } else if (_appliedVoice != voice) {
          // Android can lose a voice pack after the cast was saved.
          // Keep the assignment intact and cache only the accepted voice.
          final candidates = <String?>{
            voice,
            if (cue.line != null &&
                _roles!.speaker(cue.line!) != NarrationRoles.narrator &&
                voice != _voice &&
                _roles!.voices[NarrationRoles.fallback] != null)
              _roles!.voices[NarrationRoles.fallback],
            if (_roles?.enabled == true &&
                _roles!.voices[NarrationRoles.narrator] != null)
              _roles!.voices[NarrationRoles.narrator],
            _voice,
            null,
          };
          for (final candidate in candidates.where(
            (v) =>
                !HttpTtsVoiceBinding.isEncoded(v) &&
                !SystemTtsVoiceBinding.isEncoded(v),
          )) {
            if (!_current(token)) return;
            if (candidate == _appliedVoice) break;
            try {
              await SystemTts.setVoice(candidate);
              _appliedVoice = candidate;
              break;
            } on PlatformException catch (error) {
              if (error.code != 'voice_unavailable' || candidate == null) {
                rethrow;
              }
            }
          }
          if (!_current(token)) return;
        }
        if (!_current(token)) return;
        _activeSystem = true;
        loading = false;
        final text = speechInput(_text.substring(range.start, range.end));
        final alone = _queued.length == 1;
        _lastPath = '系统直读';
        Future<void> submit({bool reconnected = false}) => SystemTts.speak(
          text,
          id,
          queue: !flush && !reconnected,
          retryAfterIdle: flush && retryAfterIdle,
          delivery: _delivery(text, cue.line, voice),
        );
        Future<void> speakOrReconnect() async {
          try {
            await submit();
          } on PlatformException catch (failure) {
            // Android explicitly rejected submission. Never flush an in-flight
            // predecessor or reclaim focus after interruption/watchdog retry.
            if (!isAndroidPlatform ||
                !alone ||
                retryAfterIdle ||
                _queued.length != 1 ||
                (failure.code != 'not_ready' &&
                    failure.code != 'speak_failed')) {
              rethrow;
            }
            if (!_current(token) || !_queued.containsKey(id)) return;
            await _scheduler.notificationReady;
            if (!_current(token) || !_queued.containsKey(id)) return;
            _recordFailure(failure);
            _reconnections++;
            _nativeReady = false;
            await _ensureRoleSystem(voice, token, reconnect: true);
            if (!_current(token) || !_queued.containsKey(id)) return;
            await submit(reconnected: true);
          }
        }

        final task = taskLog.begin(
          bookId: book.bookId,
          chapter: canonicalIndex,
          stage: ReadAloudTaskStage.synthesizing,
        );
        try {
          await speakOrReconnect();
          task.update(
            _current(token)
                ? ReadAloudTaskStage.ready
                : ReadAloudTaskStage.cancelled,
          );
        } catch (_) {
          task.update(ReadAloudTaskStage.failed);
          rethrow;
        }
        if (_current(token)) {
          // Desktop bridges may acknowledge speech without per-utterance start events.
          if (!isAndroidPlatform) {
            _preparedPlayback();
            _outputChanged(true);
          }
          if (phase == NarrationPhase.preparing && !loading) _publish();
          _syncMix(playing: true);
          _prefetchHttp(token);
          _maybePrewarmHttpChapter(token);
        }
      });
      if (!_current(token)) return;
    }
  }

  BackendRequest? _httpPrewarmRequest;
  TextReplacementCancellation? _httpPrewarmReplacement;
  String? _httpPrewarmTarget;
  final Set<String> _httpPrewarmSources = {};
  ({String id, String? edit, TextReplacementResult display})? _httpWarmDisplay;
  List<({int start, int end})>? _httpRanges;

  void _cancelHttpPrewarm() {
    _httpPrewarmRequest?.cancel();
    _httpPrewarmReplacement?.cancel();
    _httpPrewarmRequest = null;
    _httpPrewarmReplacement = null;
    _httpPrewarmTarget = null;
    _httpPrewarmSources.clear();
    _httpWarmDisplay = null;
  }

  ({int index, int? sourceOffset})? _nextHttpChapter() {
    final extra = _logical?.continuations;
    if (extra != null && extra.isNotEmpty) {
      final part = extra.indexOf(canonicalIndex) + 1;
      if (part < extra.length) {
        final id = book.chapters[extra[part]].itemId;
        final i = _chapters.indexWhere((c) => c.itemId == id);
        return i < 0 ? null : (index: i, sourceOffset: null);
      }
    }
    if (_sleepChoice.chapters == 1 || directoryIndex + 1 >= directory.length) {
      return null;
    }
    if (_logical == null) return (index: index + 1, sourceOffset: null);
    final node = _outline!.readable[directoryIndex + 1];
    final i = _chapters.indexWhere((c) => c.itemId == node.chapterId);
    return i < 0 ? null : (index: i, sourceOffset: node.start);
  }

  void _maybePrewarmHttpChapter(int token) {
    if (!_usesAudioFiles || !httpPrewarmNextChapter || !_current(token)) return;
    final ranges = _httpRanges ??= [
      for (var cue = nextCue(0); cue != null; cue = nextCue(cue.end))
        (start: cue.start, end: cue.end),
    ];
    if (ranges.isEmpty) return;
    final multiRole = _roles?.enabled == true;
    final fraction = (ranges.length * (multiRole ? .6 : .75)).floor();
    final remaining = (ranges.length - (multiRole ? 15 : 6)).clamp(
      0,
      ranges.length,
    );
    final threshold = fraction < remaining ? fraction : remaining;
    final at = ranges.indexWhere((range) => range.end > _pieceStart);
    if (at < threshold) return;
    final next = _nextHttpChapter();
    if (next == null) return;
    final target = _chapters[next.index];
    final key = '${target.itemId}@${next.sourceOffset}';
    if (_httpPrewarmTarget == key) return;
    _cancelHttpPrewarm();
    _httpPrewarmTarget = key;
    final request = _httpPrewarmRequest = BackendRequest();
    final replacement = _httpPrewarmReplacement = TextReplacementCancellation();
    unawaited(
      _prewarmHttpChapter(
        token,
        target,
        next.sourceOffset,
        request,
        replacement,
      ),
    );
  }

  Future<void> _prewarmHttpChapter(
    int token,
    Chapter target,
    int? sourceOffset,
    BackendRequest request,
    TextReplacementCancellation replacement,
  ) async {
    final task = taskLog.begin(
      bookId: book.bookId,
      chapter: book.chapters.indexWhere(
        (entry) => entry.itemId == target.itemId,
      ),
      prefetch: true,
      stage: ReadAloudTaskStage.preparingChapter,
    );
    bool valid() =>
        _current(token) &&
        !request.isCancelled &&
        identical(_httpPrewarmRequest, request);
    try {
      final section = book.chapters.indexWhere(
        (c) => c.itemId == target.itemId,
      );
      if (section < 0) return;
      final edit = ReaderStyleStore.instance.chapterContentEdit(
        book.bookId,
        target.itemId,
      );
      if (_outline != null) await book.verifyEpubChapter?.call(target.itemId);
      if (!valid()) return;
      final display = await book
          .loadDisplay(section, request: request, cancellation: replacement)
          .timeout(
            const Duration(seconds: 30),
            onTimeout: () {
              request.cancel();
              replacement.cancel();
              throw TimeoutException('预加载超时');
            },
          );
      if (!valid()) return;
      _httpWarmDisplay = (id: target.itemId, edit: edit, display: display);
      final spoken = systemTtsSpokenText(
        target.title,
        display.bodyBlocks(target.title),
      );
      final projected = _projectSpeech(
        outline: _outline,
        section: section,
        display: display,
        title: target.title,
        text: spoken.text,
        titleLength: spoken.titleLength,
        offset: 0,
        sourceOffset: sourceOffset,
      );
      final script = NarrationRoles(
        book.bookId,
        projected.logical == null
            ? target.itemId
            : '${target.itemId}@${projected.logical!.start}',
        projected.text,
        _engine,
        position: (chapter: section, base: projected.base),
      );
      await script.load(
        originalId: target.itemId,
        originalText: spoken.text,
        originalOffset: projected.base,
      );
      var cursor = 0;
      final openingCount = script.enabled ? 4 : 3;
      final preparing = <Future<void>>[];
      for (var count = 0; count < openingCount && valid(); count++) {
        final cue = nextNarrationCue(
          projected.text,
          cursor,
          maxLength: _maxLength,
          trailerAllowance: _systemFileSynthesis ? 16 : 0,
          roles: script,
          voice: _voice,
        );
        if (cue == null) break;
        final text = speechInput(projected.text.substring(cue.start, cue.end));
        cursor = cue.end;
        if (!_voiceUsesFile(cue.voice)) continue;
        if (_voiceIsHttp(cue.voice)) {
          _httpPrewarmSources.add(_resolveHttpVoice(cue.voice).id);
        }
        final preparingClip = _obtainAudioClip(
          text: text,
          voice: cue.voice,
          expression: script.expressionAt(cue.start),
          request: request,
          speculative: true,
          logChapter: section,
          delivery: _delivery(text, cue.line, cue.voice, script: script),
        ).then<void>((clip) => clip.release());
        preparing.add(preparingClip);
        cursor = cue.end;
      }
      await Future.wait(preparing);
      task.update(
        valid()
            ? ReadAloudTaskStage.chapterReady
            : ReadAloudTaskStage.cancelled,
      );
    } catch (_) {
      task.update(
        request.isCancelled
            ? ReadAloudTaskStage.cancelled
            : ReadAloudTaskStage.failed,
      );
      // Speculative failures never stop current playback. Foreground loading
      // remains authoritative and can retry the missing chapter or clip.
    } finally {
      task.update(ReadAloudTaskStage.cancelled);
    }
  }

  void _cancelHttpPrefetch({bool preserveCurrent = false}) {
    _cancelHttpPrewarm();
    final active = preserveCurrent && _httpRequest != null ? _pieceStart : null;
    _httpBuffered.removeWhere((start, _) => start != active);
    final obsolete = _httpPrefetch.keys
        .where((start) => start != active)
        .toList();
    for (final start in obsolete) {
      final job = _httpPrefetch.remove(start)!;
      job.request.cancel();
      unawaited(
        job.future.then<void>(
          (clip) => clip.release(),
          onError: (Object _, StackTrace _) {},
        ),
      );
    }
  }

  ({int end, BackendRequest request, Future<HttpTtsCachedClip> future})
  _scheduleHttpClip(
    ({int start, int end}) range,
    int token, {
    bool foreground = false,
  }) {
    final existing = _httpPrefetch[range.start];
    if (existing != null && existing.end == range.end) {
      if (foreground) cacheSettings.scheduler.promote(existing.request);
      return existing;
    }
    if (existing != null) {
      existing.request.cancel();
      _httpBuffered.remove(range.start);
      unawaited(
        existing.future.then<void>(
          (clip) => clip.release(),
          onError: (Object _, StackTrace _) {},
        ),
      );
    }
    final request = BackendRequest();
    if (!_current(token)) request.cancel();
    final text = speechInput(_text.substring(range.start, range.end));
    // Only an urgent miss needs a growing file. Speculative work can finish
    // directly in the normal cache. Whole-clip gain and saved seek positions
    // require a measured, complete file before opening the decoder.
    final live =
        foreground &&
            isAndroidPlatform &&
            !(_roles?.enabled == true && _roles?.balance == true) &&
            (_coldClipConsumed || restoreCheckpoint?['clipKey'] == null)
        ? ReadAloudLiveAudio(book.bookId, request)
        : null;
    final complete = _obtainAudioClip(
      live: live,
      text: text,
      voice: _roles?.segment(range.start, range.end).voice,
      expression: _roles?.expressionAt(range.start) ?? const {},
      request: request,
      speculative: !foreground,
      delivery: _delivery(
        text,
        _roles?.segment(range.start, range.end).line,
        _roles?.segment(range.start, range.end).voice,
      ),
    );
    final future = (live?.listen(complete) ?? complete).then((clip) {
      if (!_current(token) || request.isCancelled) {
        clip.release();
        throw BackendRequestAborted('请求已取消');
      }
      _httpBuffered[range.start] = (end: range.end, clip: clip);
      notifyListeners();
      return clip;
    });
    final job = (end: range.end, request: request, future: future);
    _httpPrefetch[range.start] = job;
    // A speculative failure must not interrupt the current sentence. Remove
    // it so that the foreground can retry when this sentence becomes current.
    unawaited(
      future.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {
          if (identical(_httpPrefetch[range.start]?.request, job.request)) {
            _httpPrefetch.remove(range.start);
            _httpBuffered.remove(range.start);
          }
        },
      ),
    );
    return job;
  }

  Future<HttpTtsCachedClip> _obtainAudioClip({
    ReadAloudLiveAudio? live,
    Map<String, String> expression = const {},
    required String text,
    required String? voice,
    required BackendRequest request,
    Map<String, Object>? delivery,
    bool useEngineDefault = false,
    bool speculative = false,
    int? logChapter,
  }) async {
    await cacheSettings.load();
    if (closed || request.isCancelled) throw BackendRequestAborted('请求已取消');
    final task = taskLog.begin(
      bookId: book.bookId,
      chapter: logChapter ?? canonicalIndex,
      prefetch: speculative,
    );
    void cancelled() => task.update(ReadAloudTaskStage.cancelled);
    request.register(cancelled);
    try {
      final clip = await cacheSettings.scheduler.run(
        cancellation: request,
        foreground: !speculative,
        work: () => _obtainScheduledAudioClip(
          live: live,
          expression: expression,
          text: text,
          voice: voice,
          request: request,
          delivery: delivery,
          useEngineDefault: useEngineDefault,
          task: task,
        ),
      );
      task.update(ReadAloudTaskStage.ready);
      return clip;
    } catch (error) {
      task.update(
        error is BackendRequestAborted
            ? ReadAloudTaskStage.cancelled
            : ReadAloudTaskStage.failed,
      );
      rethrow;
    } finally {
      request.unregister(cancelled);
    }
  }

  Future<HttpTtsCachedClip> _obtainScheduledAudioClip({
    ReadAloudLiveAudio? live,
    required Map<String, String> expression,
    required String text,
    required String? voice,
    required BackendRequest request,
    required ReadAloudTaskHandle task,
    Map<String, Object>? delivery,
    bool useEngineDefault = false,
  }) {
    final rate = (delivery?['roleRate'] as num?)?.toDouble() ?? _rate;
    if (_voiceIsHttp(voice)) {
      final rule = _resolveHttpVoice(voice).forExpression(expression);
      var attempted = false;
      return _httpCache.obtain(
        bookId: book.bookId,
        key: LegadoHttpTtsCache.key(rule, text, rate),
        cancellation: request,
        shouldRetry: (_) => live?.started != true,
        onHit: () => task.update(ReadAloudTaskStage.cacheHit),
        synthesize: () async {
          task.update(ReadAloudTaskStage.synthesizing);
          if (live != null) {
            if (attempted) await live.retryHttp();
            attempted = true;
            return _httpSynthesizer.synthesizeStreaming(
              rule: rule,
              text: text,
              rate: rate,
              cancellation: request,
              onPcm: live.append,
              onEncoded: live.appendEncoded,
              discardProbe: live.retryHttp,
            );
          }
          return _httpSynthesizer.synthesize(
            rule: rule,
            text: text,
            rate: rate,
            cancellation: request,
          );
        },
      );
    }
    final ref = SystemTtsVoiceBinding.isEncoded(voice)
        ? SystemTtsVoiceBinding.decode(voice!)
        : SystemTtsVoiceBinding(voice: voice);
    final engine = ref.engine ?? _fileDefaultEngine;
    final name = useEngineDefault
        ? null
        : ref.voice ?? (ref.engine == null ? _systemDefaults.voice : null);
    final pitch = (delivery?['rolePitch'] as num?)?.toDouble() ?? _pitch;
    return _httpCache.obtain(
      bookId: book.bookId,
      key: SystemTtsFileSynthesizer.key(
        text: text,
        engine: engine,
        voice: name,
        rate: rate,
        pitch: pitch,
      ),
      cancellation: request,
      validateFile: SystemTtsFileSynthesizer.validateFile,
      shouldRetry: (error) =>
          live?.started != true && SystemTtsFileSynthesizer.shouldRetry(error),
      onHit: () => task.update(ReadAloudTaskStage.cacheHit),
      synthesize: () {
        task.update(ReadAloudTaskStage.synthesizing);
        return _fileSynthesizer.synthesize(
          live: live,
          text: text,
          engine: engine,
          voice: name,
          rate: rate,
          pitch: pitch,
          cancellation: request,
        );
      },
    );
  }

  void _prefetchHttp(int token) {
    var cursor = _cursor;
    final minimum = _roles?.enabled == true ? 3 : 2;
    final depth = cacheSettings.concurrency > minimum
        ? cacheSettings.concurrency
        : minimum;
    for (var ahead = 0; ahead < depth && _current(token); ahead++) {
      final cue = nextCue(cursor);
      if (cue == null) break;
      final range = (start: cue.start, end: cue.end);
      if (_voiceUsesFile(cue.voice)) _scheduleHttpClip(range, token);
      cursor = range.end;
    }
  }

  Map<String, Object>? _fileDelivery(({int start, int end}) range) {
    final segment = _roles?.segment(range.start, range.end);
    return _delivery(
      _text.substring(range.start, range.end),
      segment?.line,
      segment?.voice,
    );
  }

  Future<void> _pumpHttp(int token) async {
    if (!_current(token) || _httpPlayer != null || _httpRequest != null) return;
    _preparePlayback();
    final paused = _httpPaused;
    _httpPaused = null;
    final cue = nextCue(_cursor);
    final range =
        paused?.range ??
        (cue == null ? null : (start: cue.start, end: cue.end));
    if (range == null) return;
    _cursor = range.end;
    final id = '${identityHashCode(this)}-${++_serial}';
    _queued[id] = range;
    final request = _httpRequest = BackendRequest();
    final binding = _roles?.segment(range.start, range.end).voice;
    if (_voiceIsHttp(binding)) {
      _lastPath = 'HTTP 音频';
    } else {
      _lastPath = '系统文件';
      final ref = SystemTtsVoiceBinding.isEncoded(binding)
          ? SystemTtsVoiceBinding.decode(binding!)
          : SystemTtsVoiceBinding(voice: binding);
      _lastSystemEngine = ref.engine ?? _fileDefaultEngine;
      _lastSystemVoice =
          ref.voice ?? (ref.engine == null ? _systemDefaults.voice : null);
    }
    if (paused != null) {
      _httpClip = paused.clip;
      _httpStartPosition = paused.position;
    }
    loading = true;
    _show(id, range);
    HttpTtsCachedClip? decoderClip;
    try {
      // Submit the loading notification before starting synthesis/network work.
      await _scheduler.notificationReady;
      if (!_current(token) || request.isCancelled) {
        paused?.clip.release();
        return;
      }
      HttpTtsCachedClip clip;
      int? resumeMs;
      // Leases prevent our own LRU eviction, but Android may reclaim cache
      // files during a pause or while the previous sentence plays.
      Future<bool> reusable(HttpTtsCachedClip lease) async {
        if (!lease.isValid) return false;
        if (lease.isStream) return await lease.file.exists() && lease.isValid;
        final valid = _voiceIsHttp(binding)
            ? await lease.file.exists()
            : await SystemTtsFileSynthesizer.validateFile(lease.file);
        if (!valid &&
            lease.isValid &&
            _current(token) &&
            !request.isCancelled) {
          await _httpCache.invalidate(lease);
        }
        return valid && lease.isValid;
      }

      Future<HttpTtsCachedClip?> reusableInput(
        HttpTtsCachedClip lease, {
        bool preferCompleted = false,
      }) async {
        if (!(preferCompleted && lease.completed?.isValid == true) &&
            await reusable(lease)) {
          return lease;
        }
        if (!lease.isStream) return null;
        final full = await lease.retainCompleted(cancellation: request);
        if (full != null && await reusable(full)) return full;
        full?.release();
        return null;
      }

      final resumed = paused == null
          ? null
          : await reusableInput(paused.clip, preferCompleted: true);
      if (paused != null && !identical(resumed, paused.clip)) {
        paused.clip.release();
      }
      if (!_current(token) || request.isCancelled) {
        resumed?.release();
        return;
      }
      if (resumed != null) {
        clip = resumed;
        resumeMs = paused!.position.inMilliseconds;
      } else {
        if (paused?.clip.isStream == true) {
          throw const LegadoHttpTtsException('流式朗读中断，未重复请求音源');
        }
        paused?.clip.release();
        _httpClip = null;
        _httpStartPosition = null;
        do {
          final prefetched = _httpPrefetch.containsKey(range.start);
          final job = _scheduleHttpClip(range, token, foreground: true);
          clip = await job.future;
          if (identical(_httpPrefetch[range.start]?.request, job.request)) {
            _httpPrefetch.remove(range.start);
          }
          if (clip.isStream) {
            final input = await reusableInput(clip);
            if (!identical(input, clip)) clip.release();
            if (input != null) {
              clip = input;
            } else if (_current(token) && !request.isCancelled) {
              throw const LegadoHttpTtsException('流式朗读中断，未重复请求音源');
            }
          } else if (!clip.isValid || (prefetched && !await reusable(clip))) {
            clip.release();
          }
        } while (!clip.isValid && _current(token) && !request.isCancelled);
      }
      if (!_current(token) || request.isCancelled) {
        clip.release();
        return;
      }
      if (!_coldClipConsumed && restoreCheckpoint != null) {
        _coldClipConsumed = true;
        final saved = restoreCheckpoint!;
        final ms = saved['clipPositionMs'];
        if (saved['chapterId'] == chapter.itemId &&
            saved['offset'] == _spokenBase + range.start &&
            saved['clipKey'] == clip.file.uri.pathSegments.last &&
            ms is int &&
            ms >= 0) {
          resumeMs = ms;
        }
      }
      _httpClip = clip;
      _httpBuffered[range.start] = (end: range.end, clip: clip);
      decoderClip = clip;
      final voice = _roles?.segment(range.start, range.end).voice;
      _httpActiveRule = _voiceIsHttp(voice) ? _resolveHttpVoice(voice) : null;
      _httpStartPosition = Duration(milliseconds: resumeMs ?? 0);
      final file = clip.file;
      final delivery = _fileDelivery(range);
      final effectiveRate =
          (delivery?['roleRate'] as num?)?.toDouble() ?? _rate;
      final roleVolume = (delivery?['roleVolume'] as num?)?.toDouble() ?? 1.0;
      double? lufs;
      LegadoTtsSpeechWindow? speechWindow;
      if (supportsFileEffects && !clip.isStream) {
        void cancelMeasure() =>
            unawaited(NativePlayer.cancelReadAloudLoudness(id));
        final measuring = clip.retain();
        request.register(cancelMeasure);
        try {
          final analysis = await NativePlayer.analyzeReadAloudSpeech(
            file.path,
            requestId: id,
          );
          lufs = analysis == null
              ? await NativePlayer.analyzeReadAloudLoudness(
                  file.path,
                  requestId: id,
                )
              : analysis.lufs;
          speechWindow = analysis?.speech;
        } finally {
          request.unregister(cancelMeasure);
          measuring.release();
        }
        if (!_current(token) || request.isCancelled) return;
      }
      _httpSpeechWindow = speechWindow;
      ++_httpPlayerGeneration;

      final player = _httpPlayerFactory()
        ..iosMediaOwner = _mediaOwner
        ..readAloudProcessing = supportsFileEffects
        ..readAloudSourceLufs = lufs
        ..readAloudPitch = _httpActiveRule == null
            ? 1
            : (delivery?['rolePitch'] as num?)?.toDouble() ?? 1
        ..readAloudVolumeGain =
            (delivery?['voiceGain'] as num?)?.toDouble() ?? 1
        ..narrationFocusOwner = _androidSessionFocus ? _mediaOwner : null;
      final script = _roles;
      if (supportsThought &&
          script != null &&
          script.enabled &&
          script.kindAt(script.segment(range.start, range.end).line) ==
              SpeechKind.thought) {
        player
          ..thoughtRate = effectiveRate
          ..thoughtEnabled = _thoughtEnabled;
      }
      final generation = _httpPlayerGeneration;
      _httpPlayer = player;
      player.onAudioFocusLost = () {
        if (_current(token) &&
            generation == _httpPlayerGeneration &&
            identical(_httpPlayer, player)) {
          unawaited(_stopForFocusLoss());
        }
      };
      _httpPlayingSubscription = player.playingStream.listen((playing) {
        if (_current(token) &&
            generation == _httpPlayerGeneration &&
            identical(_httpPlayer, player)) {
          if (playing) _preparedPlayback();
          _syncMix(playing: playing, hold: !playing);
          _outputChanged(playing);
        }
      });
      _httpCompleteSubscription = player.completedStream.listen((completed) {
        if (completed) {
          unawaited(_httpUtteranceDone(token, generation, id, player));
        }
      });
      _httpPositionSubscription = player.positionStream.listen((position) {
        if (_current(token) && generation == _httpPlayerGeneration) {
          _httpPositionChanged(position, player.duration);
        }
      });
      _httpErrorSubscription = player.errorStream.listen((error) {
        if (_current(token) && generation == _httpPlayerGeneration) {
          unawaited(_failHttpClip(clip, _httpDecodeError(error)));
        }
      });
      await player.create(file.uri.toString(), '', startMs: resumeMs);
      if (!_current(token) || request.isCancelled) return;
      if (player.thoughtRate != null) {
        await player.setThoughtEnabled(_thoughtEnabled);
        if (!_current(token) || request.isCancelled) return;
      }
      _httpStartPosition = null;
      if (player.lastError case final Object error) {
        throw _httpDecodeError(error);
      }
      await player.setRate(
        (_httpActiveRule == null || _httpActiveRule!.validate().usesSpeakSpeed)
            ? 1
            : effectiveRate,
      );
      if (!_current(token) || request.isCancelled) return;
      if (isMediaDesktop) {
        await DesktopListeningVolume.apply(player);
        if (!_current(token) || request.isCancelled) return;
      }
      if (_httpActiveRule == null || roleVolume != 1 && !isMediaDesktop) {
        final gain =
            lufs == null &&
                _httpActiveRule == null &&
                delivery?['balance'] == true
            ? systemTtsWavGain(await file.readAsBytes())
            : 1.0;
        if (!_current(token) || request.isCancelled) return;
        await player.setVolume(roleVolume * gain);
        if (!_current(token) || request.isCancelled) return;
      }
      await player.play();
      if (!_current(token) || request.isCancelled) return;
      if (!player.playWhenReady) {
        await _stopForFocusLoss();
        return;
      }
      loading = false;
      if (player.playing) _preparedPlayback();
      _outputGeneration = player.playing ? _generation : null;
      _prefetchHttp(token);
      _maybePrewarmHttpChapter(token);
      // playWhenReady may stay true while Media3 suppresses playback.
      _syncMix(playing: player.playing, hold: !player.playing);
      _publish();
    } catch (error) {
      if (decoderClip == null) paused?.clip.release();
      if (!_current(token) || request.isCancelled) return;
      if (error is SystemTtsFileFailure &&
          error.canFallback &&
          narrationMode == NarrationMode.smart &&
          _systemFileSynthesis &&
          !_currentIsHttp &&
          decoderClip == null) {
        await _fallbackToSpeech(token, range.start, error);
      } else if (decoderClip != null) {
        await _failHttpClip(decoderClip, error);
      } else {
        await _fail(error);
      }
    } finally {
      if (identical(_httpRequest, request)) _httpRequest = null;
    }
  }

  HttpTtsCachedClip? _recoveringStream;

  Future<void> _failHttpClip(HttpTtsCachedClip clip, Object error) async {
    // The temporary input and final cache lease are different files. A
    // decoder that rejected the growing header can reopen the measured file
    // once, without synthesizing, billing or replaying the first frames.
    if (clip.isStream) {
      if (identical(_recoveringStream, clip)) return;
      _recoveringStream = clip;
      final token = _generation;
      final range = _queued[_speakingId];
      final position =
          _httpStartPosition ?? _httpPlayer?.position ?? Duration.zero;
      try {
        _preparePlayback();
        await clip.settled;
        if (!_current(token) || !identical(_httpClip, clip)) return;
        final full = clip.completed;
        if (range != null && full != null && full.isValid) {
          _resetQueue(range.start);
          _httpPaused = (
            clip: full.retain(),
            range: range,
            position: position,
            rate: _rate,
          );
          await _jumpHttp(_scheduler.invalidate());
          return;
        }
      } finally {
        if (identical(_recoveringStream, clip)) _recoveringStream = null;
      }
    }
    final invalidated = _httpCache.invalidate(clip);
    await _fail(error);
    await invalidated;
  }

  void _httpPositionChanged(Duration position, Duration duration) {
    _offset = _httpTextOffset(position, duration);
    _publish(notification: false);
  }

  int _httpResumeOffset() {
    final player = _httpPlayer;
    if (player == null) return _offset;
    return _httpTextOffset(
      player.position,
      player.duration,
      resume: !player.completed,
    );
  }

  static final _httpWord = RegExp(r'[\p{L}\p{N}]+', unicode: true);

  LegadoTtsSpeechTiming? _httpSpeechTiming(
    ({int start, int end}) range,
    Duration duration,
  ) {
    final clip = _httpClip;
    if (!identical(clip, _httpTimingClip) ||
        _httpTimingDuration != duration ||
        _httpTimingRange != range) {
      _httpTimingClip = clip;
      _httpTimingDuration = duration;
      _httpTimingRange = range;
      _httpTiming =
          clip?.speechMarks?.timing(
            _text.substring(range.start, range.end),
            duration,
          ) ??
          _httpSpeechWindow?.timing(
            _text.substring(range.start, range.end),
            duration,
          );
    }
    return _httpTiming;
  }

  int _httpTextOffset(
    Duration position,
    Duration duration, {
    bool resume = false,
  }) {
    final range = _queued[_speakingId];
    if (range == null) return _offset;
    if (_httpClip?.cachedFile == null && _httpClip?.isStream == true) {
      return _offset;
    }
    final timing = _httpSpeechTiming(range, duration);
    if (timing != null) {
      final local = timing.offset(position);
      return _safeOffset(range.start + (local < 0 ? 0 : local));
    }
    if (duration <= Duration.zero) return _offset;
    final fraction = (position.inMicroseconds / duration.inMicroseconds).clamp(
      0.0,
      1.0,
    );
    final offset = range.start + ((range.end - range.start) * fraction).round();
    // A time estimate can reach closing punctuation or even round up to
    // the end before completion. Resume with the last word in that case.
    if (resume) {
      final word = _httpWord
          .allMatches(_text.substring(range.start, range.end))
          .lastOrNull;
      if (word == null) return range.start;
      if (offset >= range.start + word.end) return range.start + word.start;
    }
    if (offset == range.end && _httpPlayer?.completed != true) {
      return _safeOffset(offset - 1);
    }
    return _safeOffset(offset);
  }

  Future<void> _httpUtteranceDone(
    int token,
    int playerGeneration,
    String id,
    NativePlayer player,
  ) async {
    if (!_current(token) ||
        playerGeneration != _httpPlayerGeneration ||
        !identical(_httpPlayer, player)) {
      return;
    }
    final range = _queued.remove(id);
    if (range == null) return;
    _syncMix(playing: false, hold: true);
    // Commit the completed boundary before releasing the decoder: a focus
    // interruption during release must resume the next sentence.
    _speakingId = null;
    _offset = range.end;
    _pieceStart = range.start;
    _pieceEnd = range.end;
    _preparePlayback();
    await _disposeHttpPlayer();
    if (!_current(token)) return;
    loading = false;
    if (nextCue(_cursor) == null) {
      await _advance(token);
      return;
    }
    // The next sentence publishes the new offset together with its loading state.
    _publish(notification: !isAndroidPlatform);
    if (_atReadAloudPageEnd(range.end)) {
      await Future<void>.delayed(const Duration(milliseconds: 180));
      if (!_current(token)) return;
    }
    _schedulePump(token);
  }

  /// HTTP has one independent decoder per sentence. A chapter-relative text
  /// offset cannot be used as a timestamp inside the old sentence's audio.
  Future<void> _jumpHttp(int token) async {
    _preparePlayback();
    _cancelHttpPrefetch();
    _httpRequest?.cancel();
    _httpRequest = null;
    _syncMix(playing: false);
    loading = true;
    _publish(seeked: true);
    await _disposeHttpPlayer();
    if (!_current(token)) return;
    if (_nativeReady || _activeSystem) {
      await _engineCall<void>(() async {
        if (!_current(token)) return;
        _activeSystem = false;
        await SystemTts.stop();
      });
    }
    if (_current(token)) _schedulePump(token);
  }

  Future<void> _httpSeek(int milliseconds, {bool persist = false}) async {
    final player = _httpPlayer;
    if (player == null || milliseconds < 0) return;
    try {
      await player.seek(Duration(milliseconds: milliseconds));
      if (identical(player, _httpPlayer)) {
        _httpPositionChanged(player.position, player.duration);
        if (persist) {
          _publish(seeked: true);
          await _persistProgress();
        }
      }
    } catch (error) {
      if (identical(player, _httpPlayer)) await _fail(_httpDecodeError(error));
    }
  }

  Future<void> _disposeHttpPlayer() async {
    ++_httpPlayerGeneration;
    final player = _httpPlayer;
    _httpPlayer = null;
    final playingSub = _httpPlayingSubscription;
    _httpPlayingSubscription = null;
    final completedSub = _httpCompleteSubscription;
    final positionSub = _httpPositionSubscription;
    final errorSub = _httpErrorSubscription;
    final clip = _httpClip;
    _httpClip = null;
    _httpTimingClip = null;
    _httpTiming = null;
    _httpSpeechWindow = null;
    _httpTimingDuration = null;
    _httpTimingRange = null;
    _httpStartPosition = null;
    _httpCompleteSubscription = null;
    _httpPositionSubscription = null;
    _httpErrorSubscription = null;
    await playingSub?.cancel();
    await completedSub?.cancel();
    await positionSub?.cancel();
    await errorSub?.cancel();
    if (player != null) {
      try {
        await player.dispose();
      } catch (_) {
        // Teardown errors must not replace the user's playback error.
      }
    }
    clip?.release();
  }

  Object _httpDecodeError(Object error) {
    if (error is LegadoHttpTtsException) return error;
    if (error is NativePlaybackException && error.message.trim().isNotEmpty) {
      return _LocalPlaybackFailure('本机无法解码或播放朗读音频：${error.message}');
    }
    return _LocalPlaybackFailure(
      '本机无法打开朗读音频（${error.runtimeType}）；请检查音频格式和播放器权限',
      cause: error,
    );
  }

  /// Speak/pause/stop calls share one queue so a late pause/stop can never land
  /// after the next resume's speak and silence it.
  Future<T> _engineCall<T>(Future<T> Function() call) =>
      _scheduler.engine(call);

  /// Serializes [_pump]. Two overlapping runs would append a sentence behind
  /// the one a pending flush is about to replace: the engine drops it and the
  /// reader waits for a `done` that never comes.
  void _schedulePump(
    int token, {
    bool retryAfterIdle = false,
    bool pagePause = false,
  }) {
    // Only the watchdog's immediate retry uses Android's retained focus.
    // A later focus resume still counts that attempt but sends a normal speak.
    _scheduler.schedule(
      token,
      () async {
        if (pagePause) {
          await Future<void>.delayed(const Duration(milliseconds: 180));
          if (!_current(token)) return;
        }
        await _pump(token, retryAfterIdle: retryAfterIdle);
      },
      (e) async {
        if (e is PlatformException && e.code == 'tts_interrupted') {
          if (e.details == true) {
            await _pauseForInterruption();
          } else {
            await _stopForFocusLoss();
          }
          return;
        }
        await _fail(e);
      },
    );
  }

  /// Points the reader at [id] and publishes its sentence.
  void _show(String id, ({int start, int end}) range) {
    // The previous utterance's done event can already have advanced to this id.
    if (_speakingId == id) return;
    if (_rangeSeen) _rangeCapable = true;
    _rangeSeen = false;
    _speakingId = id;
    _pieceStart = range.start;
    _pieceEnd = range.end;
    _offset = range.start;
    _publish();
  }

  MapEntry<String, ({int start, int end})>? _earliest() {
    MapEntry<String, ({int start, int end})>? best;
    for (final entry in _queued.entries) {
      if (best == null || entry.value.start < best.value.start) best = entry;
    }
    return best;
  }

  Future<void> _advance(int token) async {
    if (!_current(token)) return;
    final extra = _logical?.continuations;
    if (extra != null && extra.isNotEmpty) {
      final nextPart = extra.indexOf(canonicalIndex) + 1;
      if (nextPart < extra.length) {
        final id = book.chapters[extra[nextPart]].itemId;
        await openChapter(_chapters.indexWhere((c) => c.itemId == id));
        return;
      }
    }
    final last = directoryIndex + 1 >= directory.length;
    final counting = _sleepChoice.chapters != null;
    _sleepChoice = _sleepChoice.afterChapter(isLast: last);
    if (last || (counting && _sleepChoice.isOff)) {
      // 记住句队列已耗尽，避免手动继续时在章末空转。
      completed = true;
      await pause();
      return;
    }
    await openDirectoryEntry(directoryIndex + 1);
  }

  void _event(dynamic value) {
    if (closed || value is! Map) return;
    if (value['type'] == 'read_aloud_phone_pause') {
      if (nativeBackground) return;
      unawaited(_pauseForInterruption());
      return;
    }
    if (value['type'] == 'read_aloud_phone_resume') {
      if (nativeBackground) return;
      _focusGained();
      return;
    }
    if (value['type'] == 'mixMusicCompleted' ||
        value['type'] == 'mixMusicManualCompleted') {
      final request = _mixRequest;
      final matches = value['type'] == 'mixMusicManualCompleted'
          ? value['owner'] == _mediaOwner
          : wantPlay && value['request'] == request;
      if (!closed &&
          matches &&
          _mix.localEnabled &&
          _mix.localTrack != null &&
          value['trackId'] == _mix.localTrack!.nativeTrackId) {
        final next = _mix.nextLocalTrack();
        unawaited(
          setMix(next).catchError((Object error) {
            if (!closed && identical(next, _mix)) {
              mixError = '当前配乐进度未能保存';
              notifyListeners();
            }
          }),
        );
      }
      return;
    }
    if (value['type'] == 'mixError') {
      if (value['request'] == _mixRequest) _mixFailed(_mixRequest);
      return;
    }
    // Only the active backend owns focus/completion events. Native events
    // from the previous segment must not pause or advance an HTTP segment.
    if (!_activeSystem && _usesAudioFiles ||
        _httpPlayer != null ||
        _httpRequest != null) {
      return;
    }
    if (value['type'] == 'interrupted') {
      // 旧事件没有 keepFocus 字段，按临时打断处理以兼容既有调用方。
      if (value['keepFocus'] == false) {
        unawaited(_stopForFocusLoss());
      } else {
        // 焦点被临时抢走（来电、导航提示）：停朗读但**不弃焦点**，等系统
        // 交还焦点时的 focus_resume 自动续播。带不带 id 都一样处理。
        unawaited(_pauseForInterruption());
      }
      return;
    }
    final id = value['id'];
    if (value['type'] == 'engine_stopped') {
      // Linux can report a disconnected engine without an utterance ID.
      // Android's onStop belongs only to the utterance that was stopped.
      if (id is String &&
          id.isNotEmpty &&
          id != _sampleId &&
          !_queued.containsKey(id)) {
        return;
      }
      unawaited(_fail(StateError('朗读引擎已停止，请重试')));
      return;
    }
    if (value['type'] == 'focus_resume') {
      _focusGained();
      return;
    }
    if (id is! String) return;
    if (id == _sampleId) {
      if (value['type'] == 'done' || value['type'] == 'error') {
        unawaited(stopRoleSample());
      }
      return;
    }
    final range = _queued[id];
    // A queued utterance that has not started yet, or a callback from the
    // piece that is already behind us: neither may move the reader.
    if (range == null && id != _speakingId) return;
    // Android plays the queue in order but some engines omit or delay onDone.
    // A later start/done proves playback has passed the preceding sentence.
    // Synthesis and range events can arrive early and must not retire it.
    if (isAndroidPlatform &&
        range != null &&
        (value['type'] == 'start' || value['type'] == 'done')) {
      final count = _queued.length;
      _queued.removeWhere((_, earlier) => earlier.end <= range.start);
      if (_queued.length != count) {
        _retriedAfterIdle = false;
        _speakingId = null;
      }
    }
    switch (value['type']) {
      case 'start':
        _preparedPlayback();
        if (range != null) _show(id, range);
        _outputChanged(true);
        _schedulePump(_generation);
      case 'range':
        final start = value['start'];
        if (range == null ||
            id != _speakingId ||
            start is! int ||
            start < 0 ||
            start >= range.end - range.start) {
          return;
        }
        _rangeSeen = true;
        _offset = _safeOffset(range.start + start);
        _publish(notification: false);
      case 'done':
        _preparedPlayback();
        _retriedAfterIdle = false;
        _queued.remove(id);
        if (_speakingId == id) _speakingId = null;
        if (range != null) _offset = range.end;
        // Engines that never call `onRangeStart` still fire `done`, so the
        // highlight is advanced here as well — the next sentence is already
        // playing by the time this lands.
        final next = _earliest();
        if (next != null) {
          _show(next.key, next.value);
        } else if (nextCue(_cursor) == null) {
          final token = _generation;
          unawaited(_advance(token));
          return;
        }
        _schedulePump(
          _generation,
          pagePause: range != null && _atReadAloudPageEnd(range.end),
        );
      case 'error':
        // The Android watchdog has already flushed the idle engine. Reissue
        // only the active sentence, once, without acquiring audio focus.
        if (value['code'] == 'engine_timeout' &&
            value['canRetry'] == true &&
            isAndroidPlatform &&
            !_retriedAfterIdle &&
            _current(_generation) &&
            !loading &&
            id == _speakingId &&
            range != null &&
            NativePlayer.ownsRemoteOwner(_mediaOwner)) {
          _syncMix(playing: false);
          final restart = !hasSpeech(_text.substring(_offset, range.end))
              ? range.start
              : _offset;
          _resetQueue(restart);
          _retriedAfterIdle = true;
          _schedulePump(_scheduler.invalidate(), retryAfterIdle: true);
          return;
        }
        final message = value['code'] == 'engine_timeout'
            ? '朗读引擎响应超时，点「重试」从当前位置继续'
            : '引擎朗读失败，请检查音色或网络后重试';
        unawaited(_fail(StateError(message)));
    }
  }

  Future<void> toggle() => wantPlay ? pause() : resume();

  void _focusGained() {
    unawaited(_resumeAfterFocusGain());
  }

  Future<void> _resumeAfterFocusGain() async {
    if (nativeBackground) return;
    await _interruptionPause;
    if (closed || !_resumeOnFocusGain) return;
    if (!_allowed) {
      // 挂断那一下人还在通话界面或锁屏上：等回到前台再补。
      _pendingFocusResume = true;
      return;
    }
    _pendingFocusResume = false;
    _resumeOnFocusGain = false;
    await _resume(afterInterruption: true);
  }

  Future<void> resume() => _resume(afterInterruption: false);

  Future<void> _resume({required bool afterInterruption}) async {
    if (nativeBackground) return _nativeCommand('play');
    if (nativePreparing) return;
    IosAudioSession.cancelInterruption(_mediaOwner);
    if (closed || wantPlay || !_allowed) return;
    // Retry once on explicit resume, without retrying on every cue or focus change.
    if (!afterInterruption) _onlineFailedKey = null;
    _pendingFocusResume = false;
    _resumeOnFocusGain = false;
    if (completed && directoryIndex + 1 < directory.length) {
      await openDirectoryEntry(directoryIndex + 1);
      return;
    }
    if (_text.isEmpty) {
      await openChapter(
        index,
        offset: _offset,
        afterInterruption: afterInterruption,
      );
      return;
    }
    final token = _scheduler.invalidate();
    wantPlay = true;
    if (isLinuxDesktop || isIOSPlatform) {
      NativePlayer.claimRemoteOwner(_mediaOwner);
    }
    error = null;
    if (completed) {
      _offset = 0;
      completed = false;
    }
    try {
      await _begin(token, afterInterruption: afterInterruption);
    } catch (e) {
      if (!closed && token == _generation) await _fail(e);
    }
  }

  /// 用户主动暂停（阅读页胶囊、听书面板的暂停钮）。
  ///
  /// 和被打断不一样：用户按停之后可能去放音乐、打游戏，这时还占着音频焦点
  /// 会让蓝牙播放键、媒体通知都指向这个已经停下的朗读。所以这里照旧 `stop()`，
  /// 把焦点交还；`_pauseForInterruption` 才保留焦点等系统交还后自动续播。
  Future<void> pause() async {
    if (nativePreparing) cancelNativePreparation();
    if (nativeBackground) return _nativeCommand('pause');
    IosAudioSession.cancelInterruption(_mediaOwner);
    _visibilityResumeGeneration = null;
    if (closed) return;
    // 用户（或任何非焦点路径）主动暂停：清掉「挂断后自动续播」的意图，
    // 电话里自己按停的，挂断后不会被复活。
    _resumeOnFocusGain = false;
    _pendingFocusResume = false;
    await _halt(keepFocus: false);
    await _persistProgress();
  }

  /// 焦点被临时抢走（来电、导航提示）造成的暂停：记下打断前是否在播，
  /// 焦点交还（focus_resume）时据此续播。用户手动暂停会清掉这个意图。
  Future<void> _pauseForInterruption() async {
    if (nativeBackground) return;
    if (closed || (!wantPlay && !loading)) return;
    if (wantPlay) _resumeOnFocusGain = true;
    await (_interruptionPause = _halt(keepFocus: true));
  }

  /// 永久丢失焦点（其他应用接管媒体音频、拔耳机）后不能等 GAIN：旧焦点
  /// 已经交还，系统不会再发恢复事件。下次播放必须重新初始化引擎并重新
  /// 申请焦点，否则在线引擎可能继续“成功”朗读但实际没有输出。
  Future<void> _stopForFocusLoss() async {
    if (nativeBackground) return;
    if (closed) return;
    _resumeOnFocusGain = false;
    _pendingFocusResume = false;
    _ready = false;
    _nativeReady = false;
    await _halt(keepFocus: false);
    await _persistProgress();
  }

  /// [keepFocus] 为真时停朗读但**不放弃音频焦点**：一旦弃了，系统在对方
  /// 说完后就不会再发 GAIN，自动续播永远等不到。只有「被打断」这一种暂停
  /// 需要它；用户手动暂停与出错停下都交还焦点。
  Future<void> _halt({required bool keepFocus}) async {
    castSession.cancel();
    if (nativeBackground) await _leaveNative();
    _preparedPlayback();
    _syncMix(playing: false);
    _scheduler.invalidate();
    if (isAndroidPlatform) {
      _scheduler.retireNotifications();
      unawaited(NativePlayer.cancelListenForegroundStart(_mediaOwner));
    }
    _loadRequest?.cancel();
    final player = _httpPlayer;
    final range = _queued[_speakingId];
    final resumable =
        _currentUsesFile &&
            (player?.isCreated == true || _httpStartPosition != null) &&
            player?.completed != true &&
            range != null &&
            error == null
        ? _httpClip?.retainForResume()
        : null;
    final paused = resumable != null
        ? (
            clip: resumable,
            range: range!,
            position: _httpStartPosition ?? player!.position,
            rate: _rate,
          )
        : _httpPaused;
    if (paused != null) _httpPaused = null;
    if (_usesAudioFiles) {
      _offset = _httpResumeOffset();
      _cancelHttpPrefetch();
      _httpRequest?.cancel();
      _httpRequest = null;
    }
    _resetQueue(_offset, preserveIdleRetry: keepFocus);
    _httpPaused = paused;
    wantPlay = false;
    loading = false;
    // Detach the old decoder and queue stop before publishing pause. A
    // listener may immediately resume while Android releases audio focus.
    final teardown = Future.wait<void>([
      _disposeHttpPlayer(),
      if (_nativeReady || _activeSystem || !isHttpTts)
        _engineCall<void>(
          () => keepFocus ? SystemTts.pause() : SystemTts.stop(),
        ).catchError((Object _) {}),
      if (_androidSessionFocus && !keepFocus)
        NativePlayer.releaseNarrationFocus(_mediaOwner),
    ]);
    _publish();
    await teardown;
  }

  Future<void> _fail(Object e) async {
    if (closed) return;
    _recordFailure(e);
    error = e is LegadoHttpTtsException ? e.message : SystemTts.errorMessage(e);
    _ready = false;
    await pause();
  }

  /// Paused launches and seeks have no native highlight yet. Return the same
  /// original-text coordinate we save for the reader, with its chapter body.
  ({ChapterContent content, int offset})? get sourceAnchor {
    if (closed || loading) return null;
    final position = _readingPosition();
    if (position == null) return null;
    return (content: _displayContent!.source, offset: position.offset);
  }

  ({int offset, int length})? _readingPosition() {
    final display = _displayContent;
    if (display == null || _text.isEmpty) return null;
    final source = display.source;
    final rawTitle = chapter.title;
    final hasTitle = _spokenTitleLength > 0;
    final body = source.readingBody(rawTitle);
    var sourceStart = rawTitle.isEmpty ? 0 : rawTitle.length + 1;
    var spokenStart = hasTitle
        ? (_fullSpeechLength > _spokenTitleLength
              ? _spokenTitleLength + 1
              : _fullSpeechLength)
        : 0;
    var sourceOffset = sourceStart;
    var found = false;
    final absolute = physicalSpokenOffset;
    if (hasTitle && absolute <= _spokenTitleLength) {
      sourceOffset = absolute >= _spokenTitleLength
          ? rawTitle.length
          : absolute.clamp(0, rawTitle.length);
      found = true;
    }
    for (final (index, block) in body.blocks.indexed) {
      sourceStart += body.sourceGapBefore(index);
      final sourceLength = block.readerText.length;
      if (block is ChapterParagraph) {
        final originalIndex = body.sourceIndex(index);
        if (originalIndex >= display.content.blocks.length) {
          sourceStart += sourceLength + 1;
          continue;
        }
        final shown = display.content.blocks[originalIndex] as ChapterParagraph;
        final end = spokenStart + shown.text.length;
        if (!found && absolute <= end) {
          final local = (absolute - spokenStart).clamp(0, shown.text.length);
          sourceOffset =
              sourceStart +
              (display.paragraphMaps[originalIndex]?.toSource(
                    local,
                    bias: TextBoundaryBias.start,
                  ) ??
                  local);
          found = true;
        }
        spokenStart = end + 1;
      }
      sourceStart += sourceLength + 1;
    }
    final length = (sourceStart - 1).clamp(0, 0x7fffffff);
    return (
      offset: (found ? sourceOffset : length).clamp(0, length),
      length: length,
    );
  }

  Future<void> _persistProgress() {
    final position = _readingPosition();
    if (position == null || loading || _chapters.isEmpty) return _historyWrites;
    final checkpointOwner = _checkpointOwner;
    final range = _queued[_speakingId] ?? _httpPaused?.range;
    final clip = _httpClip ?? _httpPaused?.clip;
    final clipPosition =
        _httpStartPosition ?? _httpPlayer?.position ?? _httpPaused?.position;
    final source = _displayContent?.source;
    final retained =
        !_coldClipConsumed &&
            restoreCheckpoint != null &&
            restoreCheckpoint!['chapterId'] == chapter.itemId &&
            restoreCheckpoint!['offset'] == _spokenBase + _offset &&
            range == null
        ? restoreCheckpoint
        : null;
    final checkpoint = source == null || checkpointOwner == null
        ? Future<void>.value()
        : _checkpointStore!.save(checkpointOwner, {
            'bookId': book.bookId,
            'title': book.title,
            'cover': book.coverUrl,
            'chapterId': chapter.itemId,
            'localOnly': book.localOnly,
            'content': source.toCacheText(),
            'chapters': [
              for (final c in book.chapters)
                {'id': c.itemId, 'title': c.title, 'volume': c.volumeName},
            ],
            'offset':
                _spokenBase +
                (clip?.isValid == true ? (range?.start ?? _offset) : _offset),
            'httpRuleId': httpRule?.id,
            if (book.replacementContext case final context?)
              'replacementContext': {
                'bookSource': context.bookSource,
                'bookSourceName': context.bookSourceName,
                'bookSourceUrl': context.bookSourceUrl,
                'bookAuthor': context.bookAuthor,
              },
            'preferences': {
              'engine': _systemDefaults.engine,
              'voice': _systemDefaults.voice,
              'rate': _rate,
              'pitch': _pitch,
            },
            if (retained != null) ...{
              'preferences': retained['preferences'],
              'clipKey': retained['clipKey'],
              'clipPositionMs': retained['clipPositionMs'],
            },
            if (clip?.isValid == true &&
                clip?.cachedFile != null &&
                clipPosition != null) ...{
              'clipKey': clip!.cachedFile!.uri.pathSegments.last,
              'clipPositionMs': clipPosition.inMilliseconds,
            },
            'time': DateTime.now().millisecondsSinceEpoch,
          });
    // Playback controls must not wait for filesystem I/O. The store serializes
    // and flushes writes; a newer owner invalidates queued snapshots.
    unawaited(checkpoint);
    final snapshot = <String, dynamic>{
      'id': book.bookId,
      'bookId': book.bookId,
      'kind': 'book',
      'title': book.title,
      'cover': book.coverUrl,
      'chapterId': chapter.itemId,
      'episode': index,
      'chapterCount': _chapters.length,
      if (_logical != null) ..._outline!.history(_logical!),
      'positionVersion': 2,
      'textOffset': position.offset,
      'sourceTextLength': position.length,
      'position': 0.0,
      'maxScroll': 0.0,
      'progress': _logical != null
          ? _outline!.progress(
              _logical!,
              chapter.itemId,
              position.offset,
              position.length,
            )
          : (index +
                    (position.length > 0
                        ? position.offset / position.length
                        : 0)) /
                _chapters.length,
      'time': DateTime.now().millisecondsSinceEpoch,
    };
    final guard = ReadingDataWriteGuard.forStoredEntry(
      _history.store,
      book.bookId,
      'book',
    );
    final operation = _historyWrites.then((_) async {
      final previous = await _history.load(book.bookId);
      if (!guard.canWriteHistory) return;
      // A paragraph timestamp from the visual reader belongs to its old
      // anchor, not necessarily to the sentence currently being spoken.
      final entry = {if (previous?['kind'] == 'book') ...previous!, ...snapshot}
        ..remove('readingStartMs');
      if (!snapshot.containsKey('epubEpisode')) {
        entry
          ..remove('epubEpisode')
          ..remove('epubChapterCount');
      }
      await _history.save(entry, createHistory: true);
    });
    _historyWrites = operation
        .whenComplete(guard.release)
        .catchError((Object _) {});
    return _historyWrites;
  }

  ({int start, int end})? _sourceRangeForSpoken(
    ({int start, int end})? spoken,
  ) {
    final display = _displayContent;
    if (spoken == null || display == null || _text.isEmpty) return null;
    final source = display.source;
    final rawTitle = chapter.title;
    final hasTitle = _spokenTitleLength > 0;
    final titleSpokenEnd = !hasTitle
        ? 0
        : (_fullSpeechLength > _spokenTitleLength
              ? _spokenTitleLength + 1
              : _spokenTitleLength);
    int? mappedStart;
    int? mappedEnd;
    if (hasTitle && spoken.end > 0 && spoken.start <= _spokenTitleLength) {
      mappedStart = spoken.start.clamp(0, rawTitle.length);
      if (spoken.end <= _spokenTitleLength) {
        mappedEnd = spoken.end.clamp(0, rawTitle.length);
      } else if (spoken.end <= titleSpokenEnd) {
        mappedEnd = rawTitle.length;
      }
    }
    final body = source.readingBody(rawTitle);
    var sourceStart = rawTitle.isEmpty ? 0 : rawTitle.length + 1;
    var spokenStart = hasTitle ? titleSpokenEnd : 0;
    for (final (index, block) in body.blocks.indexed) {
      sourceStart += body.sourceGapBefore(index);
      final sourceLength = block.readerText.length;
      if (block is ChapterParagraph) {
        final originalIndex = body.sourceIndex(index);
        if (originalIndex >= display.content.blocks.length) {
          sourceStart += sourceLength + 1;
          continue;
        }
        final shown = display.content.blocks[originalIndex] as ChapterParagraph;
        final end = spokenStart + shown.text.length;
        if (mappedStart == null &&
            spoken.start >= spokenStart &&
            spoken.start <= end) {
          final local = (spoken.start - spokenStart).clamp(
            0,
            shown.text.length,
          );
          mappedStart =
              sourceStart +
              (display.paragraphMaps[originalIndex]?.toSource(
                    local,
                    bias: TextBoundaryBias.start,
                  ) ??
                  local);
        }
        if (mappedEnd == null && spoken.end <= end) {
          final local = (spoken.end - spokenStart).clamp(0, shown.text.length);
          mappedEnd =
              sourceStart +
              (display.paragraphMaps[originalIndex]?.toSource(
                    local,
                    bias: TextBoundaryBias.end,
                  ) ??
                  local);
        }
        spokenStart = end + 1;
      }
      sourceStart += sourceLength + 1;
    }
    if (mappedStart == null || mappedEnd == null || mappedEnd <= mappedStart) {
      return null;
    }
    return (start: mappedStart, end: mappedEnd);
  }

  void _publish({bool notification = true, bool seeked = false}) {
    if (closed) return;
    _scheduler.publish(
      failed: error != null,
      completed: completed,
      loading: loading,
      wantPlay: wantPlay,
    );
    if (!wantPlay || completed || error != null) _outputGeneration = null;
    if (!wantPlay && !loading) _preparedPlayback();
    final spokenRange = sentenceHighlightRange(
      _text,
      offset: _offset,
      pieceStart: _pieceStart,
      pieceEnd: _pieceEnd,
      precise: _rangeCapable || _rangeSeen,
    );
    final absoluteRange = spokenRange == null
        ? null
        : (
            start: spokenRange.start + _spokenBase,
            end: spokenRange.end + _spokenBase,
          );
    ListeningSession.instance.update(
      bookId: book.bookId,
      chapterId: chapter.itemId,
      chapterTitle: chapterTitle,
      position: Duration.zero,
      duration: Duration.zero,
      playing: phase == NarrationPhase.playing,
      seeked: seeked,
      textProgress: progress,
      textReplacementRevision: book.replacementSnapshot.revision,
      sentenceRange: absoluteRange,
      spokenTitleLength: _spokenTitleLength,
      sentenceSourceRange: _sourceRangeForSpoken(absoluteRange),
    );
    if (completed) ListeningSession.instance.markCompleted();
    notifyListeners();
    if (notification) {
      _syncNotification();
    } else if ((isAndroidPlatform || isIOSPlatform) &&
        (_textPercent != _publishedPercent ||
            _remainingBucketSeconds != _publishedBucketSeconds)) {
      // Range callbacks can arrive on every word. Coalesce them and send the
      // latest offset unless a pause, chapter or sentence update gets there first.
      _progressNotification ??= Timer(
        Duration(seconds: _estimatedDurationMs > 0 ? 1 : 5),
        _syncNotification,
      );
    }
  }

  int? get _textPercent => _text.isEmpty
      ? null
      : _offset.clamp(0, _text.length) * 100 ~/ _text.length;

  int get _estimatedPositionMs => (progress * _estimatedDurationMs).round();

  String get _notificationChapter {
    final title = chapterTitle.trim();
    if (title.isEmpty && chapter.hasKnownIndex) return '第${index + 1}章';
    return title;
  }

  int? get _remainingBucketSeconds {
    if (_estimatedDurationMs == 0) return null;
    // Android passes the rate to ListenProgress as a Float. Rounding it the
    // same way matters at exact minute boundaries (e.g. 1.3x).
    _androidRate[0] = _rate;
    final remaining = _estimatedDurationMs - _estimatedPositionMs;
    // Keep the last two label changes in sync with ListenProgress on Android.
    if (remaining <= 0) return 0;
    if (remaining <= 10000 * _androidRate[0]) return 10;
    if (remaining < 60000 * _androidRate[0]) return 59;
    return (remaining / (60000 * _androidRate[0])).ceil() * 60;
  }

  void _syncNotification() {
    if (nativeBackground) return;
    if (_coldPaused) return;
    _progressNotification?.cancel();
    _progressNotification = null;
    _publishedPercent = _textPercent;
    _publishedBucketSeconds = _remainingBucketSeconds;
    final token = _generation;
    _scheduler.notify(
      token,
      () async {
        if (nativeBackground) return;
        if (_preparationAborted) {
          await NativePlayer.stopListenForeground(owner: _mediaOwner);
          return;
        }
        if (!isLinuxDesktop &&
            !AudioPreferences.instance.backgroundPlayback.value &&
            (!isIOSPlatform || !_appActive)) {
          await NativePlayer.stopListenForeground(owner: _mediaOwner);
        } else {
          await NativePlayer.startListenForeground(
            owner: _mediaOwner,
            requireReady: isAndroidPlatform && wantPlay,
            linuxTts: !_currentUsesFile,
            linuxPlayerId: _httpPlayer?.playerId,
            linuxVolumeFallback: DesktopListeningVolume.level.value,
            minimumRate: 0.25,
            maximumRate: 4,
            title: book.title,
            episode: isAndroidPlatform
                ? _notificationChapter
                : '系统朗读 · $chapterTitle',
            positionMs: _estimatedPositionMs,
            seekEnabled: isIOSPlatform
                ? !loading && _canSeekSpeech
                : !isAndroidPlatform || isHttpTts || _canSeekSpeech,
            durationMs: _estimatedDurationMs,
            speed: _estimatedDurationMs > 0 ? _rate : 1.0,
            chapterId: speechId,
            textProgressPercent: _textPercent,
            coverUrl: book.coverUrl,
            isBookCover: true,
            playing: phase == NarrationPhase.playing,
            playWhenReady: wantPlay && error == null && !completed,
            hasPrev: directoryIndex > 0,
            hasNext: directoryIndex + 1 < directory.length,
          );
        }
      },
      (failure) {
        if (!nativeBackground && wantPlay) {
          _preparationFailed(failure);
        }
      },
    );
  }

  void _httpRuleChanged() {
    // The session owns a snapshot. Never send the next paragraph after the
    // user deletes, replaces or deselects the service that was authorized.
    final current = LegadoHttpTtsStore.instance;
    if (_httpPrewarmSources.any(
      (id) => !identical(
        _httpSourceSnapshots.where((source) => source.id == id).firstOrNull,
        current.rules.where((source) => source.id == id).firstOrNull,
      ),
    )) {
      _cancelHttpPrewarm();
    }
    final used = <String>{
      if (httpRule != null) httpRule!.id,
      ..._nativeHttpSources,
    };
    for (final voice in _roles?.allVoices ?? <String>[]) {
      try {
        used.add(HttpTtsVoiceBinding.decode(voice).sourceId);
      } catch (_) {}
    }
    final unchanged = used.every(
      (id) => identical(
        _httpSourceSnapshots.where((source) => source.id == id).firstOrNull,
        current.rules.where((source) => source.id == id).firstOrNull,
      ),
    );
    if (closed ||
        (unchanged &&
            (!isHttpTts || identical(httpRule, current.selectedRule)))) {
      return;
    }
    unawaited(close());
    onStop();
  }

  void _replacementChanged() {
    if (closed ||
        book.replacementStore.snapshot.revision ==
            book.replacementSnapshot.revision) {
      return;
    }
    // The owner also closes this session; close() is idempotent.
    unawaited(close());
    onStop();
  }

  void _preferencesChanged() {
    if (closed) return;
    if (!_allowed) {
      unawaited(pause());
    } else {
      _publish();
    }
  }

  void _systemSessionChanged() {
    if (DesktopSystemSession.instance.suspended) {
      _ready = false;
      _nativeReady = false;
    }
    didChangeAppLifecycleState(DesktopSystemSession.instance.lifecycle);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = playbackAppIsActive(state);
    if (!_appActive) unawaited(stopRoleSample());
    if (isLinuxDesktop && state == AppLifecycleState.detached) {
      _visibilityResumeGeneration = null;
      unawaited(close());
      return;
    }
    if (isLinuxDesktop) {
      if (!_allowed && wantPlay) {
        _visibilityPause = _pauseForInterruption();
        _visibilityResumeGeneration = _generation;
      } else if (_allowed && _visibilityResumeGeneration != null) {
        unawaited(_resumeAfterVisibility());
      }
      return;
    }
    if (!_allowed) {
      // 切后台不是用户想停朗读（电话期间几乎必然走这一条）：按系统打断
      // 处理，等回到前台时若有欠下的 focus_resume 就补上续播。
      unawaited(_pauseForInterruption());
    } else if (_pendingFocusResume) {
      _focusGained();
    }
  }

  Future<void> _resumeAfterVisibility() async {
    final generation = _visibilityResumeGeneration;
    await _visibilityPause;
    if (closed ||
        !_allowed ||
        !NativePlayer.ownsRemoteOwner(_mediaOwner) ||
        generation == null ||
        generation != _generation ||
        _visibilityResumeGeneration != generation) {
      return;
    }
    _visibilityResumeGeneration = null;
    await resume();
  }

  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    cancelNativePreparation();
    final attaching = _attachingOwner;
    _attachingOwner = null;
    if (attaching != null && !nativeBackground) {
      try {
        // Android rejects the command if a different session now owns playback.
        await NativeNarration.command(attaching, 'stop');
      } catch (_) {
        // A disconnected engine must not prevent local teardown.
      }
    }
    if (nativeBackground) await _leaveNative();
    _nativePoll?.cancel();
    _preparedPlayback();
    // Retire queued updates before waiting for any native teardown.
    _scheduler.retireNotifications();
    unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
    _syncMix(playing: false);
    final saved = _persistProgress();
    _unsubscribeOrder?.call();
    _unsubscribeOrder = null;
    _historyTimer?.cancel();
    _cancelSleepTimers();
    _sleepDeadline = null;
    _sleepChoice = const SleepTimerChoice.off();
    closed = true;
    unawaited(
      _syncReadAloudNativePolicy(clear: true).catchError((Object _) {}),
    );
    castSession.cancel();
    _scheduler.close();
    if (identical(_lastPlayback?.target, this)) {
      _lastReport = '上次朗读结束时的快照\n${_report()}';
      _lastPlayback = null;
    }
    LegadoHttpTtsStore.instance.removeListener(_httpRuleChanged);
    cacheSettings.removeListener(_cacheSettingsChanged);
    _progressNotification?.cancel();
    _replacementCancellation?.cancel();
    book.replacementStore.changes.removeListener(_replacementChanged);
    BookCoverPreferences.instance.removeListener(_syncNotification);
    _loadRequest?.cancel();
    _resetQueue(_offset);
    wantPlay = false;
    DesktopSystemSession.instance.removeListener(_systemSessionChanged);
    WidgetsBinding.instance.removeObserver(this);
    AudioPreferences.instance.backgroundPlayback.removeListener(
      _preferencesChanged,
    );
    NativePlayer.clearRemoteCommandHandler(owner: _mediaOwner);
    if (_usesAudioFiles) {
      _cancelHttpPrefetch();
      _httpRequest?.cancel();
      _httpRequest = null;
    }
    if (_androidSessionFocus) {
      await NativePlayer.releaseNarrationFocus(_mediaOwner);
    }
    ListeningSession.instance.clear();
    notifyListeners();
    // Do not await the EventChannel cancel: awaiting a platform-stream
    // subscription cancel stalls every later await in this zone (widget
    // tests hang in shutdown below), so fire it and forget it. Late events
    // are already ignored because `closed` is set above.
    unawaited(_subscription?.cancel());
    _subscription = null;
    if (_usesAudioFiles) {
      await _disposeHttpPlayer();
    }
    try {
      await _engineCall<void>(() => SystemTts.shutdown());
    } catch (_) {}
    await saved;
    await _scheduler.notificationReady;
    await NativePlayer.stopListenForeground(owner: _mediaOwner);
    dispose();
  }
}
