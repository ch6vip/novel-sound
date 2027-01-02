// 小爱同学贡献的 mod39、42。仅使用用户授权的书源生成推荐。
import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/book_detail.dart';
import '../../models/media_item.dart';
import '../../pages/detail_page.dart';
import '../../services/api_client.dart';
import '../../services/app_style_tokens.dart';
import '../../services/legado_book_service.dart';
import '../../services/legado_reader_bridge.dart';
import '../../services/legado_source_store.dart';
import '../../services/library_store.dart';
import '../../services/media_history_store.dart';
import '../../models/legado_book_source.dart';
import '../../pages/legado_book_pages.dart';
import 'home_shelf.dart';
import 'home_media_card.dart';

/// 一本书累计阅读时长达标（单位：分钟）才算「喜欢看的书」，参与猜你喜欢。
const double kLikedMinutesThreshold = 30;

/// 兴趣画像权重：分类 2 倍、标签 1 倍、作者 1.2 倍（参考开源内容推荐实现）。
const double _kCategoryWeight = 2.0;
const double _kTagWeight = 1.0;
const double _kAuthorWeight = 1.2;

/// 兴趣画像取前几个类型/标签去生成候选。
const int _kMaxProfileTokens = 3;

double _minutesOf(Map<String, double>? days) {
  if (days == null || days.isEmpty) return 0;
  var seconds = 0.0;
  for (final v in days.values) {
    seconds += v;
  }
  return seconds / 60;
}

List<RecommendationSeed> recommendationSeeds(
  List<Map<String, dynamic>> history,
  Map<String, Map<String, double>> readTime,
) {
  if (history.isEmpty || readTime.isEmpty) return const [];
  final byId = <String, Map<String, dynamic>>{};
  for (final entry in history) {
    if (historySource(entry) != 'fanqie' ||
        (entry['kind'] ?? 'book') != 'book') {
      continue;
    }
    byId.putIfAbsent(historyStatisticsId(entry), () => entry);
  }
  final seeds = <RecommendationSeed>[];
  readTime.forEach((id, days) {
    final entry = byId[id];
    if (entry == null) return;

    final minutes = _minutesOf(days);
    if (minutes < kLikedMinutesThreshold) return;
    final title = entry['title']?.toString().trim() ?? '';
    final author = entry['author']?.toString().trim() ?? '';
    final bookId = (entry['bookId'] ?? entry['id'])?.toString().trim() ?? '';
    if (!RegExp(r'^[0-9]+$').hasMatch(bookId) || title.isEmpty) return;
    seeds.add(
      RecommendationSeed(
        bookId: bookId,
        title: title,
        author: author,
        minutes: minutes,
        source: historySource(entry),
      ),
    );
  });
  seeds.sort((a, b) => b.minutes.compareTo(a.minutes));
  return seeds.take(3).toList(growable: false);
}

/// 首页「猜你喜欢」：基于内容画像（分类/标签/作者）+ 多源候选。
///
/// 1. 取累计阅读时长 ≥ [kLikedMinutesThreshold] 分钟的书作为「喜欢」种子；
/// 2. 拉每本种子的详情，把分类（×2）、标签（×1）、作者（×1.2）按阅读时长加权，
///    形成用户兴趣画像；
/// 3. 用画像里权重最高的类型/标签去番茄按类型搜索，叠加同作者、相关作品，
///    并到已启用的开源书源（Legado）里搜同类型关键词；
/// 4. 按画像匹配分排序，做作者/分类多样性约束后展示。
class PersonalizedRecommendStrip extends StatefulWidget {
  const PersonalizedRecommendStrip({
    super.key,
    required this.allowLegado,
    this.api,
    this.legado,
  });
  final ApiClient? api;
  final LegadoBookService? legado;

  final bool allowLegado;

  @override
  State<PersonalizedRecommendStrip> createState() =>
      _PersonalizedRecommendStripState();
}

class _PersonalizedRecommendStripState
    extends State<PersonalizedRecommendStrip> {
  static const _maxItems = 12;

  /// 详情缓存：书详情（分类/标签）短时间不变，避免每次画像刷新都重新拉。
  final Map<String, BookDetail> _detailCache = {};
  final _cacheAge = Stopwatch();
  String? _cacheKey;
  List<_Candidate> _pool = [];
  int _offset = 0;
  final _sources = LegadoSourceStore.instance;
  final _legacyBooks = <(String, String), (LegadoBookSource, LegadoBookItem)>{};

  final LibraryStore _store = LibraryStore.instance;
  List<MediaItem> _items = const [];
  String _subtitle = '';
  int _generation = 0;
  Timer? _debounce;
  Listenable? _history;
  Listenable? _times;
  bool _active = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    if (active == _active) return;
    _active = active;
    _schedule();
  }

  @override
  void initState() {
    super.initState();
    if (!_store.isInitialized) return;
    if (widget.allowLegado) _sources.addListener(_sourcesChanged);
    _history = _store.historyListenable..addListener(_schedule);
    _times = _store.readTimeListenable..addListener(_schedule);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _generation++;
    _sources.removeListener(_sourcesChanged);
    _history?.removeListener(_schedule);
    _times?.removeListener(_schedule);
    super.dispose();
  }

  @override
  void didUpdateWidget(PersonalizedRecommendStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.allowLegado == widget.allowLegado) return;
    _sources.removeListener(_sourcesChanged);
    if (widget.allowLegado) _sources.addListener(_sourcesChanged);
    _sourcesChanged();
  }

  void _sourcesChanged() {
    _cacheKey = null;
    _legacyBooks.clear();
    _pool = [];
    if (mounted) setState(() => _items = const []);
    _schedule();
  }

  void _schedule() {
    _generation++;
    _debounce?.cancel();
    if (!_active || !_store.isInitialized) return;
    _debounce = Timer(const Duration(milliseconds: 400), _reload);
  }

  Future<BookDetail?> _detailOf(RecommendationSeed seed) async {
    if (seed.source != 'fanqie') return null;
    if (_detailCache.containsKey(seed.bookId)) {
      return _detailCache[seed.bookId];
    }
    try {
      final detail = await (widget.api ?? ApiClient.instance)
          .bookDetail(seed.bookId)
          .timeout(const Duration(seconds: 12));
      if (_detailCache.length >= 12) {
        _detailCache.remove(_detailCache.keys.first);
      }
      _detailCache[seed.bookId] = detail;
      return detail;
    } catch (_) {
      // 详情拉取失败不缓存，下次刷新可重试。
      return null;
    }
  }

  Future<({Map<String, double> tokens, Map<String, double> authors})>
  _buildProfile(List<RecommendationSeed> seeds, int generation) async {
    final tokens = <String, double>{};
    final authors = <String, double>{};
    for (final seed in seeds) {
      if (generation != _generation) break;
      // 单本时长权重：小时数封顶 5，避免一本超长书完全主导画像。
      final weight = math.min(seed.minutes / 60.0, 5.0);
      if (seed.author.isNotEmpty) {
        authors.update(
          seed.author,
          (v) => v + weight * _kAuthorWeight,
          ifAbsent: () => weight * _kAuthorWeight,
        );
      }
      final detail = await _detailOf(seed);
      final category = detail?.category.trim() ?? '';
      final tags = detail?.tags ?? const <String>[];
      if (category.isNotEmpty) {
        tokens.update(
          category,
          (v) => v + weight * _kCategoryWeight,
          ifAbsent: () => weight * _kCategoryWeight,
        );
      }
      for (final raw in tags) {
        final tag = raw.trim();
        if (tag.isEmpty || tag == category) continue;
        tokens.update(
          tag,
          (v) => v + weight * _kTagWeight,
          ifAbsent: () => weight * _kTagWeight,
        );
      }
    }
    return (tokens: tokens, authors: authors);
  }

  static List<String> _sortedKeys(Map<String, double> m) {
    final keys = m.keys.toList();
    keys.sort((a, b) => m[b]!.compareTo(m[a]!));
    return keys;
  }

  Future<void> _reload() async {
    final generation = ++_generation;
    if (!_store.isInitialized) return;
    final history = _store.historySnapshot();
    final seeds = recommendationSeeds(history, _store.readTimeSnapshot());
    if (seeds.isEmpty) {
      _pool = [];
      _cacheKey = null;
      _detailCache.clear();
      _legacyBooks.clear();
      if (mounted) {
        setState(() {
          _items = const [];
          _subtitle = '';
        });
      }
      return;
    }

    final key = seeds.map((s) => s.bookId).join(',');
    if (key == _cacheKey && _cacheAge.elapsed < const Duration(minutes: 10)) {
      _showBatch();
      return;
    }
    if (widget.allowLegado) {
      // 首次初始化也会通知监听器，先处理书源变化，避免重复请求番茄。
      try {
        await _sources.init().timeout(const Duration(seconds: 6));
      } catch (_) {
        // 第三方书源不可用时仍展示内置推荐。
      }
      if (generation != _generation) return;
    }
    final profile = await _buildProfile(seeds, generation);
    if (generation != _generation) return;
    final topTokens = _sortedKeys(
      profile.tokens,
    ).take(_kMaxProfileTokens).toList();
    final topAuthors = _sortedKeys(profile.authors).take(2).toList();

    final mappings = <(String, String), (LegadoBookSource, LegadoBookItem)>{};
    final pool = <(String, String), _Candidate>{};

    var dirty = false;
    void add(MediaItem item, double score, {String? author}) {
      final id = item.id;
      if (id.isEmpty || item.title.trim().isEmpty) return;
      final key = (item.source, id);
      final existing = pool[key];
      if (existing == null || score > existing.score) {
        dirty = true;
        pool[key] = _Candidate(
          item: item,
          score: score,
          author: author ?? item.author,
        );
      }
    }

    // 第一个成功来源即可展示。只有所有来源结束后才允许复用十分钟缓存。
    var published = false;
    void publish({bool complete = false}) {
      if (!mounted || generation != _generation) return;
      if (dirty || (complete && !published)) {
        _legacyBooks
          ..clear()
          ..addAll(mappings);
        _pool = pool.values.toList()
          ..sort((a, b) => b.score.compareTo(a.score));
        if (!published) _offset = 0;
        _cacheKey = null;
        final labels = topTokens.isEmpty ? topAuthors : topTokens;
        _subtitle = labels.isEmpty
            ? '根据你读过的书推荐'
            : '你爱看：${labels.take(3).join('、')}';
        _showBatch();
        dirty = false;
        published = true;
      }
      if (complete && _pool.isNotEmpty) {
        _cacheKey = key;
        _cacheAge
          ..reset()
          ..start();
      }
    }

    final api = widget.api ?? ApiClient.instance;

    // 1) 番茄：按兴趣类型/标签搜索（内容画像召回）。
    for (final token in topTokens) {
      final tokenWeight = profile.tokens[token] ?? 1;
      try {
        final tabs = await api
            .searchTabs(token, tabType: 3, offset: 0)
            .timeout(const Duration(seconds: 15));
        for (final tab in tabs) {
          var added = 0;
          for (final item in tab.items) {
            if (item.kind != 'book') continue;
            var score = tokenWeight;
            if (item.categories.any(
              (c) => c.contains(token) || token.contains(c),
            )) {
              score += 0.8;
            }
            add(item, score);
            added++;
            if (added >= 6) break;
          }
        }
      } catch (_) {
        // 单个类型失败不影响其他来源。
      }
      if (generation != _generation) return;
      publish();
    }

    // 2) 番茄：同作者的其他书。
    for (final author in topAuthors) {
      try {
        final tabs = await api
            .searchTabs(author, tabType: 3, offset: 0)
            .timeout(const Duration(seconds: 15));
        var added = 0;
        for (final tab in tabs) {
          for (final item in tab.items) {
            if (item.kind != 'book') continue;
            if (item.author.trim() == author) {
              add(item, (profile.authors[author] ?? 1) * 0.9);
              added++;
            }
            if (added >= 4) break;
          }
          if (added >= 4) break;
        }
      } catch (_) {
        // ignore
      }
      if (generation != _generation) return;
      publish();
    }

    // 3) 番茄：相关作品（原著/改编）。
    for (final seed in seeds.take(2)) {
      if (generation != _generation) return;
      try {
        final works = await api
            .relatedWorks(seed.bookId)
            .timeout(const Duration(seconds: 12));
        for (final w in works) {
          if (w.kind != 'book' || w.id.isEmpty || w.title.isEmpty) continue;
          add(
            MediaItem(
              id: w.id,
              title: w.title,
              cover: w.cover,
              author: '',
              badge: '',
              ep: '',
              kind: 'book',
            ),
            0.6,
          );
        }
      } catch (_) {
        // ignore
      }
      publish();
    }

    // 4) 开源书源（Legado）：用兴趣类型/标签在已启用源里搜同类型书。
    if (widget.allowLegado &&
        generation == _generation &&
        topTokens.isNotEmpty) {
      try {
        final sources = _sources.searchableSources
            .take(2)
            .toList(growable: false);
        final keyword = topTokens.first;
        await Future.wait(
          sources.map((source) async {
            if (generation != _generation) return;
            try {
              final books = await (widget.legado ?? LegadoBookService.instance)
                  .search(source, keyword)
                  .timeout(const Duration(seconds: 12));
              if (!mounted || generation != _generation) return;
              var added = 0;
              for (final book in books) {
                if (book.name.trim().isEmpty || book.bookUrl.isEmpty) continue;
                final item = LegadoReaderBridge.toShelfMediaItem(source, book);
                mappings[(item.source, item.id)] = (source, book);
                final score = (profile.tokens[keyword] ?? 1) * 0.7;
                add(item, score, author: book.author);
                added++;
                if (added >= 5) break;
              }
              publish();
            } catch (_) {
              // 单个开源书源搜索失败/超时忽略。
            }
          }),
        );
      } catch (_) {
        // 开源书源未初始化或无启用源时忽略。
      }
    }

    if (!mounted || generation != _generation) return;
    publish(complete: true);
  }

  void _showBatch({bool next = false}) {
    final history = _store.historySnapshot();
    final readIds = history.map(historyStatisticsId).toSet();
    final titles = history.map((e) => e['title']?.toString().trim()).toSet();
    if (next && _pool.isNotEmpty) {
      _offset =
          (_offset + math.min<int>(_maxItems, (_pool.length + 1) ~/ 2)) %
          _pool.length;
    }
    final ranked = _pool.skip(_offset).followedBy(_pool.take(_offset));
    final picked = <MediaItem>[];
    final authorCount = <String, int>{};
    final categoryCount = <String, int>{};
    for (final c in ranked) {
      if (readIds.contains(c.item.id) || titles.contains(c.item.title.trim())) {
        continue;
      }
      final author = (c.author ?? '').trim();
      if (author.isNotEmpty && (authorCount[author] ?? 0) >= 2) continue;
      final category = c.item.categories.isNotEmpty
          ? c.item.categories.first
          : '';
      if (category.isNotEmpty && (categoryCount[category] ?? 0) >= 5) continue;
      titles.add(c.item.title.trim());
      picked.add(c.item);
      if (author.isNotEmpty) {
        authorCount[author] = (authorCount[author] ?? 0) + 1;
      }
      if (category.isNotEmpty) {
        categoryCount[category] = (categoryCount[category] ?? 0) + 1;
      }
      if (picked.length >= _maxItems) break;
    }

    setState(() => _items = picked);
  }

  void _open(MediaItem item) {
    final match = _legacyBooks[(item.source, item.id)];
    if (match == null) {
      if (item.source == 'fanqie') unawaited(openBookDetail(context, item));
      return;
    }
    final (source, book) = match;
    if (!widget.allowLegado || !_sources.enabledSources.contains(source)) {
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => LegadoBookDetailPage(
          source: source,
          book: book,
          requireInstalled: true,
          fromDiscovery: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty) {
      // 没有达到时长的书或暂无可推荐内容时不占位。
      return const SizedBox.shrink();
    }
    final classic = AppStyleTokens.of(context).isClassic;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    '猜你喜欢',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: classic ? 17 : 19,
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (_items.length > 1)
                  TextButton(
                    onPressed: () => _showBatch(next: true),
                    child: const Text('换一批'),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height:
                homeCardExtent(
                  context,
                  100,
                  MediaQuery.textScalerOf(context),
                  titleSize: 13,
                ) +
                8,
            child: ListView.separated(
              key: const Key('home_personalized_recommend'),
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final item = _items[index];
                return SizedBox(
                  width: 100,
                  child: HomeMediaCard(
                    item: item,
                    coverWidth: 100,
                    radius: 12,
                    titleSize: 13,
                    onTap: () => _open(item),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class RecommendationSeed {
  const RecommendationSeed({
    required this.bookId,
    required this.title,
    required this.author,
    required this.minutes,
    required this.source,
  });

  final String bookId;
  final String title;
  final String author;
  final double minutes;
  final String source;
}

class _Candidate {
  const _Candidate({required this.item, required this.score, this.author});

  final MediaItem item;
  final double score;
  final String? author;
}
