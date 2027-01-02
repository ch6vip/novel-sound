import '../models/reader_video_match.dart';
import '../models/related_series.dart';
import 'api_client.dart';
import 'drama_feature_preferences.dart';

typedef BookAdaptationPayloadLoader =
    Future<Map<String, dynamic>> Function(String id);

class BookAdaptationsResult {
  const BookAdaptationsResult({
    required this.items,
    this.failedCount = 0,
    this.failedSeriesIds = const {},
    this.truncated = false,
  });

  final List<RelatedSeries> items;
  final int failedCount;
  final Set<String> failedSeriesIds;
  final bool truncated;
}

/// Verified adaptations of one exact original book. Recommendations and
/// title similarity are never sufficient evidence for the relationship.
class BookAdaptationsService {
  BookAdaptationsService({
    BookAdaptationPayloadLoader? loadRelated,
    BookAdaptationPayloadLoader? loadSeries,
    this._loadMatch,
    this.maxCandidates = 24,
    this.concurrency = 3,
    this.cacheTtl = const Duration(minutes: 5),
    this.maxCacheEntries = 24,
    DateTime Function()? clock,
    bool Function()? canLoad,
  }) : assert(maxCandidates > 0),
       assert(concurrency > 0),
       assert(maxCacheEntries > 0),
       _loadRelated =
           loadRelated ?? ApiClient.instance.bookAdaptationCandidatesPayload,
       _loadSeries =
           loadSeries ?? ApiClient.instance.bookAdaptationSeriesPayload,
       _clock = clock ?? DateTime.now,
       _canLoad = canLoad ?? (() => true);

  static final instance = BookAdaptationsService(
    loadMatch: ApiClient.instance.readerVideoMatch,
    canLoad: () => DramaFeaturePreferences.visible,
  );

  final BookAdaptationPayloadLoader _loadRelated;
  final BookAdaptationPayloadLoader _loadSeries;
  final Future<ReaderVideoMatch> Function(String)? _loadMatch;
  final int maxCandidates;
  final int concurrency;
  final Duration cacheTtl;
  final int maxCacheEntries;
  final DateTime Function() _clock;
  final bool Function() _canLoad;
  final _cache = <String, ({DateTime expires, BookAdaptationsResult result})>{};
  final _pending = <String, Future<BookAdaptationsResult>>{};

  Future<BookAdaptationsResult> load(
    String bookId, {
    bool forceRefresh = false,
    ReaderVideoMatch? match,
  }) {
    if (!_canLoad()) {
      return Future.value(const BookAdaptationsResult(items: []));
    }
    final id = _id(bookId);
    if (id.isEmpty) {
      return Future.error(const FormatException('无效的原著作品 ID'));
    }
    final pending = _pending[id];
    if (pending != null) return pending;
    final cached = _cache.remove(id);
    if (!forceRefresh && cached != null && _clock().isBefore(cached.expires)) {
      _cache[id] = cached;
      return Future.value(cached.result);
    }

    late final Future<BookAdaptationsResult> operation;
    operation = _fetch(id, match)
        .then((result) {
          // Failed detail requests are retryable. Never cache a partial list as a
          // complete negative result.
          if (result.failedCount == 0 && _canLoad()) {
            _cache[id] = (expires: _clock().add(cacheTtl), result: result);
            while (_cache.length > maxCacheEntries) {
              _cache.remove(_cache.keys.first);
            }
          }
          return result;
        })
        .whenComplete(() {
          if (identical(_pending[id], operation)) _pending.remove(id);
        });
    _pending[id] = operation;
    return operation;
  }

  Future<BookAdaptationsResult> _fetch(
    String bookId,
    ReaderVideoMatch? match,
  ) async {
    final payload = await _loadRelated(bookId);
    if (!_canLoad()) return const BookAdaptationsResult(items: []);
    final data = _data(payload);
    final cells = data['cell_data'];
    // The observed association cell is 376, at index zero. Later cells may be
    // recommendations, even if their shape also contains video_data.
    if (cells is! List || cells.isEmpty) {
      return const BookAdaptationsResult(items: []);
    }
    final cell = cells.first;
    if (cell is! Map || _integer(cell['show_type']) != 376) {
      return const BookAdaptationsResult(items: []);
    }
    final videos = cell['video_data'];
    if (videos is! List) {
      return const BookAdaptationsResult(items: []);
    }
    final candidates = <({String id, Map data})>[];
    final seen = <String>{};
    var truncated = false;
    for (final raw in videos) {
      if (raw is! Map) continue;
      final id = _seriesId(raw);
      final type = _integer(raw['content_type']);
      if (id.isEmpty ||
          !const {1, 1002, 1004, 1007}.contains(type) ||
          seen.contains(id)) {
        continue;
      }
      if (candidates.length >= maxCandidates) {
        truncated = true;
        break;
      }
      seen.add(id);
      candidates.add((id: id, data: raw));
    }

    final items = List<RelatedSeries?>.filled(candidates.length, null);
    var cursor = 0;
    final failedSeriesIds = <String>{};
    var matchFailed = false;
    Future<void> worker() async {
      while (_canLoad() && cursor < candidates.length) {
        final index = cursor++;
        final candidate = candidates[index];
        try {
          final raw = await _loadSeries(candidate.id);
          items[index] = _verified(
            raw,
            bookId: bookId,
            seriesId: candidate.id,
            candidate: candidate.data,
          );
        } on Exception {
          failedSeriesIds.add(candidate.id);
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < concurrency && i < candidates.length; i++) worker(),
    ]);
    if (!_canLoad()) return const BookAdaptationsResult(items: []);
    final verified = items.whereType<RelatedSeries>().toList();
    // The default drama and the chapter-linked series can both be missing
    // from the recommendation cell. Only fetch extra data for linked books.
    if (verified.isNotEmpty) {
      try {
        match ??= await _loadMatch?.call(bookId);
        if (match != null) {
          final additional = <String>{
            match.seriesId,
            for (final chapter in match.chapters.values) chapter.seriesId,
            for (final chapter in match.bySeries.values) chapter.seriesId,
          }..removeAll(seen);
          verified.addAll(
            await verifyAdditional(
              bookId,
              additional,
              onFailure: failedSeriesIds.add,
            ),
          );
        }
      } on Exception {
        matchFailed = true;
      }
    }
    return BookAdaptationsResult(
      items: List.unmodifiable(verified),
      failedCount: failedSeriesIds.length + (matchFailed ? 1 : 0),
      failedSeriesIds: Set.unmodifiable(failedSeriesIds),
      truncated: truncated,
    );
  }

  /// Verify the current default and chapter-mapped series when the association
  /// cell omits them. Callers provide only missing IDs, at most two are read.
  Future<List<RelatedSeries>> verifyAdditional(
    String bookId,
    Iterable<String> seriesIds, {
    void Function(String)? onFailure,
  }) async {
    if (!_canLoad()) return const [];
    final originalId = _id(bookId);
    if (originalId.isEmpty) {
      throw const FormatException('无效的原著作品 ID');
    }
    final ids = seriesIds.map(_id).where((id) => id.isNotEmpty).toSet().take(2);
    final result = <RelatedSeries>[];
    for (final id in ids) {
      if (!_canLoad()) return const [];
      try {
        final payload = await _loadSeries(id);
        if (!_canLoad()) return const [];
        final item = _verified(
          payload,
          bookId: originalId,
          seriesId: id,
          candidate: const {},
        );
        if (item != null) result.add(item);
      } on Exception {
        // A missing optional default must not block the verified choices.
        onFailure?.call(id);
      }
    }
    return List.unmodifiable(result);
  }
}

RelatedSeries? _verified(
  Map<String, dynamic> payload, {
  required String bookId,
  required String seriesId,
  required Map candidate,
}) {
  final data = _data(payload);
  final video = data['video_data'];
  if (video is! Map || _seriesId(video) != seriesId) return null;
  // Require the direct association for this response. SeriesDetail's generic
  // fallback over other records is intentionally not used for verification.
  final relation = data['video_relate_book'];
  final book = relation is Map ? relation['book_info'] : null;
  if (book is! Map || _id(book['book_id']) != bookId) return null;
  final type = _integer(video['content_type']);
  if (!const {1, 1002, 1004, 1007}.contains(type)) return null;
  final title = _text(video['series_title']);
  if (title.isEmpty) return null;
  final count = _integer(video['episode_cnt']) ?? 0;
  final season = _integer(video['season_number'] ?? video['season_no']);
  final cover = _text(video['series_cover']);
  final coverUri = Uri.tryParse(cover);
  return RelatedSeries(
    id: seriesId,
    title: title,
    cover:
        coverUri != null &&
            const {'http', 'https'}.contains(coverUri.scheme) &&
            coverUri.host.isNotEmpty
        ? cover
        : '',
    episodeCount: count > 0 ? count : 0,
    kind: type == 1004 || type == 1007 ? 'manju' : 'video',
    unavailable:
        type == 1002 ||
        type == 1007 ||
        _disabled(candidate['disable_play']) ||
        _disabled(video['disable_play']),
    season: season != null && season > 0 ? season : null,
  );
}

Map _data(Map<String, dynamic> payload) {
  final code = payload['code'];
  if (code != 0 && code != 200) {
    throw const FormatException('关联作品接口未返回成功结果');
  }
  final data = payload['data'];
  if (data is! Map) {
    throw const FormatException('关联作品接口缺少数据');
  }
  return data;
}

String _text(Object? value) => value is String ? value.trim() : '';

String _id(Object? value) {
  final id = value is String
      ? value.trim()
      : value is int
      ? '$value'
      : '';
  return RegExp(r'^[1-9][0-9]{0,19}$').hasMatch(id) ? id : '';
}

String _seriesId(Map data) {
  final stringId = _id(data['series_id_str']);
  final numericId = _id(data['series_id']);
  if (stringId.isNotEmpty && numericId.isNotEmpty && stringId != numericId) {
    return '';
  }
  return stringId.isNotEmpty ? stringId : numericId;
}

int? _integer(Object? value) => value is int
    ? value
    : value is String
    ? int.tryParse(value)
    : null;

bool _disabled(Object? value) => value == true || value == 1 || value == '1';
