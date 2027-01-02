/// Official VideoTimePointData; mapping keys are novel chapter IDs.
class ReaderVideoMatch {
  static const empty = ReaderVideoMatch(
    seriesId: '',
    lastMatchedChapterId: '',
    chapters: {},
    covers: {},
  );
  const ReaderVideoMatch({
    required this.seriesId,
    required this.lastMatchedChapterId,
    required this.chapters,
    required this.covers,
    this.bySeries = const {},
  });

  final String seriesId;
  final String lastMatchedChapterId;
  final Map<String, ReaderVideoChapter> chapters;
  final Map<(String, String), ReaderVideoChapter> bySeries;

  ReaderVideoChapter? chapterFor(String chapterId, String selectedSeriesId) {
    final first = chapters[chapterId];
    return first?.seriesId == selectedSeriesId
        ? first
        : bySeries[(chapterId, selectedSeriesId)];
  }

  final Map<String, String> covers;

  bool get available => seriesId.isNotEmpty;

  factory ReaderVideoMatch.fromPayload(Map<String, dynamic> payload) {
    final raw = payload['data'];
    if (raw == null) return empty;
    if (raw is! Map) {
      throw const FormatException('Missing video match data');
    }
    final chapters = <String, ReaderVideoChapter>{};
    final bySeries = <(String, String), ReaderVideoChapter>{};
    final mapping = raw['NovelToVideoMap'];
    if (mapping is Map) {
      for (final entry in mapping.entries) {
        final items = entry.value;
        if (items is! List) continue;
        final chapterId = entry.key.toString();
        for (final item in items.whereType<Map>()) {
          final seriesId = _id(item['series_id']);
          final videoId = _id(item['video_id']);
          if (seriesId.isEmpty || videoId.isEmpty) continue;
          final episode = ReaderVideoChapter(seriesId, videoId);
          // Keep the previous default, but never apply its episode to another adaptation.
          chapters[chapterId] ??= episode;
          bySeries[(chapterId, seriesId)] ??= episode;
        }
      }
    }
    final covers = <String, String>{};
    final rawCovers = raw['video_cover_map'];
    if (rawCovers is Map) {
      for (final entry in rawCovers.entries) {
        final url = entry.value;
        if (url is String && url.startsWith(RegExp(r'https?://'))) {
          covers[entry.key.toString()] = url;
        }
      }
    }
    return ReaderVideoMatch(
      seriesId: _id(raw['match_video_id']),
      lastMatchedChapterId: _id(raw['novel_match_max_item_id']),
      chapters: Map.unmodifiable(chapters),
      bySeries: Map.unmodifiable(bySeries),
      covers: Map.unmodifiable(covers),
    );
  }

  static String _id(dynamic value) {
    final text = value is String
        ? value
        : value is int
        ? '$value'
        : '';
    return RegExp(r'^[1-9][0-9]{0,19}$').hasMatch(text) ? text : '';
  }
}

class ReaderVideoChapter {
  const ReaderVideoChapter(this.seriesId, this.videoId);

  final String seriesId;
  final String videoId;
}
