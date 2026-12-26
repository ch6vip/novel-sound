import '../services/reader_bookmark_store.dart';
import '../services/reader_underline_store.dart';

typedef LocalChapterFingerprint = ({
  String title,
  String volumeName,
  String textSha256,
});

/// Identifying summary of a locally imported book carried alongside its
/// bookmarks and underlines so another device can recognize and rebind them.
class LocalBookMarksInfo {
  const LocalBookMarksInfo({
    required this.sourceBookId,
    required this.title,
    this.author = '',
    this.format = '',
    this.chapterCount = 0,
    this.chapterFingerprints,
  });

  final String sourceBookId;
  final String title;
  final String author;
  final String format;
  final int chapterCount;

  /// Only legacy backups omit this field. Missing entries in a newer backup
  /// are unverifiable and must never fall back to a chapter number.
  final Map<String, LocalChapterFingerprint>? chapterFingerprints;

  static Map<String, LocalChapterFingerprint>? mergeFingerprints(
    LocalBookMarksInfo? first,
    LocalBookMarksInfo? other, {
    required Set<String> chapterIds,
    required Set<String> otherIds,
  }) {
    final current = first?.chapterFingerprints;
    final older = other?.chapterFingerprints;
    if (current == null && older == null) return null;
    // If both backups hold marks from a chapter, both must verify its text.
    // This also keeps unresolved conflicts unresolved across repeated merges.
    final merged = <String, LocalChapterFingerprint>{
      for (final id in chapterIds) id: ?current?[id],
      for (final id in otherIds) id: ?older?[id],
    };
    for (final id in chapterIds.intersection(otherIds)) {
      if (current?[id] != older?[id]) merged.remove(id);
    }
    return merged;
  }

  Map<String, Object> toJson() => {
    'sourceBookId': sourceBookId,
    'title': title,
    if (author.isNotEmpty) 'author': author,
    if (format.isNotEmpty) 'format': format,
    if (chapterCount > 0) 'chapterCount': chapterCount,
    if (chapterFingerprints case final fingerprints?)
      'chapterFingerprints': {
        for (final entry in fingerprints.entries)
          entry.key: {
            'title': entry.value.title,
            'volumeName': entry.value.volumeName,
            'textSha256': entry.value.textSha256,
          },
      },
  };

  static final _hash = RegExp(r'^[a-f0-9]{64}$');

  static LocalBookMarksInfo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final sourceBookId = raw['sourceBookId'];
    final title = raw['title'];
    final author = raw['author'] ?? '';
    final format = raw['format'] ?? '';
    final chapterCount = raw['chapterCount'] ?? 0;
    if (sourceBookId is! String ||
        !sourceBookId.startsWith('local_') ||
        title is! String ||
        author is! String ||
        format is! String ||
        chapterCount is! int ||
        chapterCount < 0) {
      return null;
    }
    Map<String, LocalChapterFingerprint>? fingerprints;
    if (raw.containsKey('chapterFingerprints')) {
      final entries = raw['chapterFingerprints'];
      if (entries is! Map || entries.length > 30000) return null;
      fingerprints = {};
      for (final entry in entries.entries) {
        final id = entry.key;
        final value = entry.value;
        if (id is! String || id.isEmpty || value is! Map) return null;
        final chapterTitle = value['title'];
        final volume = value['volumeName'];
        final sha = value['textSha256'];
        if (chapterTitle is! String ||
            volume is! String ||
            sha is! String ||
            !_hash.hasMatch(sha)) {
          return null;
        }
        fingerprints[id] = (
          title: chapterTitle,
          volumeName: volume,
          textSha256: sha,
        );
      }
    }
    return LocalBookMarksInfo(
      sourceBookId: sourceBookId,
      title: title,
      author: author,
      format: format,
      chapterCount: chapterCount,
      chapterFingerprints: fingerprints,
    );
  }
}

/// Optional section of a local file export. The three mark types keep their
/// source coordinates so restoring does not depend on the current layout.
class ReaderMarksBackup {
  ReaderMarksBackup({
    required Iterable<ReaderBookmark> bookmarks,
    required Iterable<ReaderUnderline> paragraphs,
    required Iterable<ReaderRangeUnderline> selections,
    Map<String, LocalBookMarksInfo> localBooks = const {},
  }) : bookmarks = List.unmodifiable(bookmarks),
       paragraphs = List.unmodifiable(paragraphs),
       selections = List.unmodifiable(selections),
       localBooks = Map.unmodifiable(localBooks);

  final List<ReaderBookmark> bookmarks;
  final List<ReaderUnderline> paragraphs;
  final List<ReaderRangeUnderline> selections;
  final Map<String, LocalBookMarksInfo> localBooks;

  int get underlineCount => paragraphs.length + selections.length;
  bool get isEmpty => bookmarks.isEmpty && underlineCount == 0;
  bool get hasLocalMarks =>
      bookmarks.any((item) => item.bookId.startsWith('local_')) ||
      paragraphs.any((item) => item.bookId.startsWith('local_')) ||
      selections.any((item) => item.bookId.startsWith('local_'));

  static Map<String, Set<String>> localChapterIds(
    Iterable<ReaderBookmark> bookmarks,
    Iterable<ReaderUnderline> paragraphs,
    Iterable<ReaderRangeUnderline> selections,
  ) {
    final result = <String, Set<String>>{};
    void collect(String bookId, String chapterId) {
      if (bookId.startsWith('local_')) {
        (result[bookId] ??= {}).add(chapterId);
      }
    }

    for (final item in bookmarks) {
      collect(item.bookId, item.chapterId);
    }
    for (final item in paragraphs) {
      collect(item.bookId, item.chapterId);
    }
    for (final item in selections) {
      collect(item.bookId, item.chapterId);
    }
    return result;
  }

  Map<String, Set<String>> get markedLocalChapters =>
      localChapterIds(bookmarks, paragraphs, selections);

  Map<String, Object> toJson() => {
    'bookmarks': bookmarks.map((item) => item.toMap()).toList(),
    'paragraphs': paragraphs.map((item) => item.toMap()).toList(),
    'selections': selections.map((item) => item.toMap()).toList(),
    if (localBooks.isNotEmpty)
      'localBooks': [for (final info in localBooks.values) info.toJson()],
  };

  factory ReaderMarksBackup.fromJson(Object? raw) {
    if (raw is! Map) throw const FormatException('备份中的阅读标记分段无效');
    final rawLocalBooks = raw['localBooks'];
    final localBooks = <String, LocalBookMarksInfo>{};
    if (rawLocalBooks != null) {
      if (rawLocalBooks is! List || rawLocalBooks.length > 2000) {
        throw const FormatException('备份中的本地书籍元信息格式无效');
      }
      for (final entry in rawLocalBooks) {
        final info = LocalBookMarksInfo.fromJson(entry);
        if (info == null || localBooks.containsKey(info.sourceBookId)) {
          throw const FormatException('备份中的本地书籍元信息无效或重复');
        }
        localBooks[info.sourceBookId] = info;
      }
    }
    return ReaderMarksBackup(
      bookmarks: _decode(
        raw['bookmarks'],
        ReaderBookmark.fromMap,
        (item) => item.key,
      ),
      paragraphs: _decode(raw['paragraphs'], (raw) {
        if (raw is! Map ||
            !_position(raw['blockIndex']) ||
            (raw['paraIndex'] != null && !_position(raw['paraIndex']))) {
          return null;
        }
        return ReaderUnderline.fromMap(raw);
      }, (item) => item.key),
      selections: _decode(raw['selections'], (raw) {
        if (raw is! Map || !_position(raw['start']) || !_position(raw['end'])) {
          return null;
        }
        return ReaderRangeUnderline.fromMap(raw);
      }, (item) => item.key),
      localBooks: localBooks,
    );
  }

  static bool _position(Object? value) => value is int && value >= 0;

  static List<T> _decode<T>(
    Object? raw,
    T? Function(Object?) parse,
    String Function(T) key,
  ) {
    if (raw is! List || raw.length > 10000) {
      throw const FormatException('备份中的阅读标记数量或格式无效');
    }
    final result = <T>[];
    final seen = <String>{};
    for (final entry in raw) {
      final item = parse(entry);
      if (item == null || !seen.add(key(item))) {
        throw const FormatException('备份中有无效或重复的阅读标记');
      }
      result.add(item);
    }
    return result;
  }
}
