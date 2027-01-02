import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/audio_playback_choice.dart';
import '../services/chapter_cache_store.dart';
import '../services/read_aloud_cache_log.dart';
import '../services/reader_chapter_order.dart';
import '../services/system_tts.dart';
import '../widgets/audio/audio_sleep_timer.dart';
import '../widgets/home/home_design.dart';
import 'audio_read_aloud_background.dart';
import 'audio_read_aloud_cache.dart';

Future<void> showReadAloudSlider(
  BuildContext context,
  SystemTtsPlayback tts, {
  required bool timer,
  required bool liquid,
}) async {
  final eink = HomePalette.of(context).eink;
  final colors = readAloudDrawerTheme(context, eink: eink).colorScheme;
  final color = colors.onSurface;
  final accent = colors.primary;
  final remaining = tts.sleepRemaining;
  var minutes = remaining == null
      ? 0
      : (remaining.inSeconds / 60).ceil().clamp(0, 180);
  var rate = tts.rate;
  var chapters = tts.sleepChoice.chapters;
  int revision = 0;
  String? error;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (sheet) => StatefulBuilder(
      builder: (context, set) {
        Future<void> commit(double raw) async {
          if (tts.closed) return;
          final token = ++revision;
          if (timer) {
            set(() {
              chapters = null;
              minutes = raw.round();
            });
            tts.setSleepTimer(
              minutes == 0
                  ? const SleepTimerChoice.off()
                  : SleepTimerChoice.minutes(minutes),
            );
          } else {
            set(() {
              rate = (raw * 10).round() / 10;
              error = null;
            });
            try {
              await tts.setLiveRate(rate);
            } catch (_) {
              if (context.mounted && revision == token) {
                set(() {
                  rate = tts.rate;
                  error = '未能应用语速';
                });
              }
            }
          }
        }

        final title = !timer
            ? '播放速度  ${rate.toStringAsFixed(1)}x'
            : chapters != null
            ? '听完 $chapters 章关闭'
            : minutes == 0
            ? '定时关闭'
            : '$minutes 分钟后关闭';
        return ReadAloudGlassSurface(
          eink: eink,
          liquid: liquid,
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: color,
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Slider(
                    key: ValueKey(
                      timer
                          ? 'read-aloud-timer-slider'
                          : 'read-aloud-rate-slider',
                    ),
                    value: timer ? minutes.toDouble() : rate,
                    min: timer ? 0 : .5,
                    max: timer ? 180 : 5,
                    divisions: timer ? 180 : 45,
                    activeColor: accent,
                    inactiveColor: color.withValues(alpha: eink ? 1 : .25),
                    semanticFormatterCallback: (v) => timer
                        ? '${v.round()} 分钟'
                        : '${v.toStringAsFixed(1)} 倍速',
                    onChanged: (v) => set(() {
                      if (timer) {
                        chapters = null;
                        minutes = v.round();
                      } else {
                        rate = v;
                      }
                    }),
                    onChangeEnd: commit,
                  ),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      for (final v
                          in timer
                              ? [0.0, 60.0, 120.0, 180.0]
                              : [.5, 1.0, 1.5, 2.0, 5.0])
                        TextButton(
                          onPressed: () => commit(v),
                          child: Text(
                            timer
                                ? (v == 0 ? '关闭' : '${v.toInt()}分')
                                : '${v.toStringAsFixed(1)}x',
                            style: TextStyle(color: color, fontSize: 13),
                          ),
                        ),
                    ],
                  ),
                  if (timer)
                    ExpansionTile(
                      title: Text(
                        '按章节或自定义时长',
                        style: TextStyle(color: color, fontSize: 14),
                      ),
                      iconColor: color,
                      collapsedIconColor: color,
                      children: [
                        for (final byChapter in [true, false])
                          TextButton(
                            onPressed: () async {
                              final result = await showCustomSleepTimer(
                                context,
                                chapters: byChapter,
                                current: tts.sleepChoice,
                              );
                              if (result != null &&
                                  context.mounted &&
                                  !tts.closed) {
                                tts.setSleepTimer(result);
                                if (sheet.mounted) Navigator.pop(sheet);
                              }
                            },
                            child: Text(
                              byChapter ? '自定义章数' : '自定义分钟',
                              style: TextStyle(color: accent),
                            ),
                          ),
                      ],
                    ),
                  if (error != null)
                    Text(error!, style: TextStyle(color: color)),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

class ReadAloudCatalog extends StatefulWidget {
  const ReadAloudCatalog({super.key, required this.tts, required this.liquid});
  final SystemTtsPlayback tts;
  final bool liquid;
  @override
  State<ReadAloudCatalog> createState() => _ReadAloudCatalogState();
}

class _ReadAloudCatalogState extends State<ReadAloudCatalog> {
  SystemTtsPlayback get tts => widget.tts;
  final _scroll = ScrollController();
  final _search = TextEditingController();
  Set<String> _cached = const {};
  bool _changing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _locate();
    unawaited(_readCache());
  }

  Future<void> _readCache() async {
    try {
      final ids = await (tts.book.cache ?? ChapterCacheStore.instance)
          .cachedChapterIds(tts.book.bookId);
      if (mounted) setState(() => _cached = ids);
    } catch (_) {
      if (mounted) setState(() => _error = '暂时无法读取缓存状态');
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  double get _rowHeight => 32 + MediaQuery.textScalerOf(context).scale(32);
  void _locate() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || tts.closed) return;
      final metrics = _scroll.position;
      final offset =
          (tts.directoryIndex + .5) * _rowHeight -
          metrics.viewportDimension / 2;
      _scroll.jumpTo(offset.clamp(0.0, metrics.maxScrollExtent));
    });
  }

  Future<void> _reverse() async {
    if (_changing || tts.closed) return;
    setState(() => _changing = true);
    final order = ReaderChapterOrder.instance;
    final id = tts.book.bookId;
    try {
      await order.setReversed(id, !order.isReversed(id));
      if (mounted && _search.text.isEmpty) _locate();
    } catch (_) {
      if (mounted) setState(() => _error = '未能保存目录顺序');
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final eink = HomePalette.of(context).eink;
    final colors = readAloudDrawerTheme(context, eink: eink).colorScheme;
    final ink = colors.onSurface;
    final muted = colors.onSurfaceVariant;
    final active = colors.primary;
    final query = _search.text.trim().toLowerCase();
    final chapters = tts.directory
        .where((c) => c.title.toLowerCase().contains(query))
        .toList();
    final reversed = ReaderChapterOrder.instance.isReversed(tts.book.bookId);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .85,
        child: ReadAloudGlassSurface(
          eink: eink,
          liquid: widget.liquid,
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 8, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '朗读目录',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: ink,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '定位当前章节',
                        onPressed: () {
                          setState(_search.clear);
                          _locate();
                        },
                        icon: Icon(Icons.my_location_outlined, color: ink),
                      ),
                      IconButton(
                        tooltip: reversed ? '改为正序' : '改为倒序',
                        onPressed: _changing ? null : _reverse,
                        icon: Icon(
                          reversed ? Icons.arrow_upward : Icons.arrow_downward,
                          color: ink,
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭目录',
                        onPressed: () => Navigator.pop(context),
                        icon: Icon(Icons.close, color: ink),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    controller: _search,
                    style: TextStyle(color: ink),
                    onChanged: (_) {
                      setState(() {});
                      if (_scroll.hasClients) _scroll.jumpTo(0);
                    },
                    decoration: InputDecoration(
                      prefixIcon: Icon(Icons.search, color: muted),
                      hintText: '搜索章节',
                      hintStyle: TextStyle(color: muted),
                    ),
                  ),
                ),
                if (_error != null)
                  Text(_error!, style: TextStyle(color: muted)),
                Expanded(
                  child: chapters.isEmpty
                      ? Center(
                          child: Text(
                            '没有匹配的章节',
                            style: TextStyle(color: muted),
                          ),
                        )
                      : ListenableBuilder(
                          listenable: Listenable.merge([tts, tts.taskLog]),
                          builder: (_, _) {
                            final events = <String, ReadAloudTaskEvent>{};
                            for (final event in tts.taskLog.forBook(
                              tts.book.bookId,
                            )) {
                              if (event.chapter >= 0 &&
                                  event.chapter < tts.book.chapters.length) {
                                events.putIfAbsent(
                                  tts.book.chapters[event.chapter].itemId,
                                  () => event,
                                );
                              }
                            }
                            return ListView.builder(
                              controller: _scroll,
                              itemExtent: _rowHeight,
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              itemCount: chapters.length,
                              itemBuilder: (_, i) {
                                final chapter = chapters[i];
                                final selected =
                                    chapter.itemId == tts.directoryId;
                                final event = events[chapter.itemId];
                                return InkWell(
                                  key: ValueKey(
                                    'read-aloud-catalog-${chapter.itemId}',
                                  ),
                                  onTap: () =>
                                      Navigator.pop(context, chapter.itemId),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 18,
                                    ),
                                    child: Row(
                                      children: [
                                        if (selected)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              right: 8,
                                            ),
                                            child: Icon(
                                              Icons.graphic_eq,
                                              size: 19,
                                              color: active,
                                            ),
                                          ),
                                        Expanded(
                                          child: Text(
                                            chapter.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: selected ? active : ink,
                                              fontSize: 16,
                                              fontWeight: selected
                                                  ? FontWeight.bold
                                                  : FontWeight.normal,
                                            ),
                                          ),
                                        ),
                                        if (_cached.contains(chapter.itemId))
                                          Icon(
                                            Icons.offline_pin_outlined,
                                            semanticLabel: '已缓存正文',
                                            color: muted,
                                            size: 18,
                                          ),
                                        if (event != null)
                                          Flexible(
                                            child: TextButton(
                                              onPressed: () =>
                                                  showReadAloudTaskLog(
                                                    context,
                                                    tts,
                                                    liquid: widget.liquid,
                                                  ),
                                              child: Text(
                                                event.stage.label,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: muted,
                                                  fontSize: 12,
                                                ),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                );
                              },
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
  }
}
