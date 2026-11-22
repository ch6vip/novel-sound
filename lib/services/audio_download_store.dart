import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';
import 'package:path_provider/path_provider.dart';

import '../models/chapter_media.dart';
import '../models/media_item.dart';
import 'audio_export_channel.dart';
import 'encrypted_hive.dart';
import 'secure_key_provider.dart';

/// 一章真人讲书/智能朗读音频的离线记录。
///
/// 默认（[plain] = false）落盘的是**原始 cenc-aes-ctr 加密字节**：回放时把
/// `file://` 路径和内容密钥一起交给原生播放器，解密发生在 C 核心流层。
/// 开启“下载为通用音频”后，新下载会先保留这份加密终稿，随后自动导出
/// 明文到 SAF 目录；导出成功后记录改为 [plain] = true，`filePath` 保存
/// `content://` URI，原加密路径与大小保留在 [encryptedPath]/[encryptedBytes]。
/// 导出后不再删除加密文件，设置页和下载页可单独展示这份缓存。
///
/// 与短剧一样，keyHex **不进章节记录本身**：它只存在同一个加密箱里的
/// `key:<itemId>|<toneId>` 条目下，读取时由 [AudioDownloadStore] 拼回
/// [CachedAudioChapter]。
@immutable
class CachedAudioChapter {
  const CachedAudioChapter({
    required this.bookId,
    required this.itemId,
    required this.toneId,
    required this.title,
    required this.index,
    required this.keyHex,
    required this.bytes,
    required this.filePath,
    required this.cachedAt,
    this.durationMs,
    this.plain = false,
    this.targetLabel = '',
    this.encryptedPath = '',
    this.encryptedBytes = 0,
  });

  final String bookId;
  final String itemId;

  /// 下载时选定的音色（真人讲书是 `abook_id`，智能朗读是 `tts_tones` 的 id）。
  /// 同一章在不同音色下是**两份**不同的资源，记录与文件都按音色区分。
  final String toneId;
  final String title;
  final int index;

  /// 该流的内容密钥（hex）。明文导出记录仍保留原加密缓存的密钥，方便
  /// 未来回退或清理；[toSource] 对明文不使用它。
  final String keyHex;
  final int bytes;

  /// 加密缓存是应用私有路径；明文导出是 SAF `content://` URI。
  final String filePath;
  final int cachedAt;
  final int? durationMs;

  /// true 表示导出到 SAF 的明文音频；false 表示应用私有加密缓存。
  final bool plain;

  /// 展示给用户的导出位置（例如 `书名-音色/001 章节.m4a`）。
  final String targetLabel;

  /// 明文导出后仍保留的加密终稿路径；仅 [plain] = true 时可能非空。
  final String encryptedPath;

  /// 上述加密终稿的字节数。
  final int encryptedBytes;

  /// 是否有可展示的加密缓存。
  bool get hasEncryptedCache =>
      plain ? encryptedPath.isNotEmpty : filePath.isNotEmpty;

  /// 这条记录当前占用应用私有加密空间的字节数。
  int get retainedEncryptedBytes => plain ? encryptedBytes : bytes;

  /// 章节记录 as persisted：故意不带 keyHex。
  Map<String, dynamic> toMap() => {
    'bookId': bookId,
    'itemId': itemId,
    'toneId': toneId,
    'title': title,
    'index': index,
    'bytes': bytes,
    'filePath': filePath,
    'cachedAt': cachedAt,
    if (durationMs != null) 'durationMs': durationMs,
    if (plain) 'plain': true,
    if (targetLabel.isNotEmpty) 'targetLabel': targetLabel,
    if (plain && encryptedPath.isNotEmpty) 'encryptedPath': encryptedPath,
    if (plain && encryptedBytes > 0) 'encryptedBytes': encryptedBytes,
  };

  /// 用记录 + 单独存放的密钥拼回一条缓存章节。[keyHex] 对明文流是 ''。
  static CachedAudioChapter? fromMap(dynamic raw, {String keyHex = ''}) {
    if (raw is! Map) return null;
    final bookId = raw['bookId'];
    final itemId = raw['itemId'];
    final toneId = raw['toneId'];
    final filePath = raw['filePath'];
    if (bookId is! String ||
        bookId.isEmpty ||
        itemId is! String ||
        itemId.isEmpty ||
        toneId is! String ||
        toneId.isEmpty ||
        filePath is! String ||
        filePath.isEmpty) {
      return null;
    }
    return CachedAudioChapter(
      bookId: bookId,
      itemId: itemId,
      toneId: toneId,
      title: raw['title']?.toString() ?? '',
      index: raw['index'] is num ? (raw['index'] as num).toInt() : 0,
      keyHex: keyHex,
      bytes: raw['bytes'] is num ? (raw['bytes'] as num).toInt() : 0,
      filePath: filePath,
      cachedAt: raw['cachedAt'] is num ? (raw['cachedAt'] as num).toInt() : 0,
      durationMs: raw['durationMs'] is num
          ? (raw['durationMs'] as num).toInt()
          : null,
      plain: raw['plain'] == true,
      targetLabel: raw['targetLabel']?.toString() ?? '',
      encryptedPath: raw['encryptedPath']?.toString() ?? '',
      encryptedBytes: raw['encryptedBytes'] is num
          ? (raw['encryptedBytes'] as num).toInt()
          : 0,
    );
  }

  /// 离线回放的取流结果。
  ///
  /// 加密缓存给 `file://` + key，由原生层边读边解密；明文导出直接给
  /// `content://` URI，ExoPlayer 按普通音频读取，不再需要密钥。
  AudioSource toSource() => AudioSource(
    itemId: itemId,
    url: plain && filePath.contains('://') ? filePath : 'file://$filePath',
    toneId: toneId,
    duration: durationMs == null ? null : Duration(milliseconds: durationMs!),
    keyHex: plain ? '' : keyHex,
  );
}

/// 一本书/一个音色（或全库）的听书缓存汇总。
///
/// [downloadedBytes] 是记录自身的明文或加密体积；明文记录额外保留的加密
/// 终稿单独计入 [encryptedBytes]，避免把「可以播放的明文」和「仅本应用可用
/// 的加密缓存」混成一个数字。
@immutable
class AudioDownloadSummary {
  const AudioDownloadSummary({
    this.downloadedChapters = 0,
    this.downloadedBytes = 0,
    this.encryptedChapters = 0,
    this.encryptedBytes = 0,
    this.latestExportLabel,
  });

  final int downloadedChapters;
  final int downloadedBytes;
  final int encryptedChapters;
  final int encryptedBytes;

  /// 最近一次成功导出的展示路径；没有明文导出时为 null。
  final String? latestExportLabel;
}

/// 管理页的按书/音色聚合视图。只包含仍然保留着加密音频的章节。
@immutable
class CachedAudioEncryptedBook {
  CachedAudioEncryptedBook({
    required this.bookId,
    required this.toneId,
    required this.title,
    required this.toneName,
    required this.cover,
    required List<CachedAudioChapter> chapters,
  }) : chapters = List<CachedAudioChapter>.unmodifiable(chapters);

  final String bookId;
  final String toneId;
  final String title;
  final String toneName;
  final String cover;
  final List<CachedAudioChapter> chapters;

  int get chapterCount => chapters.length;

  int get bytes =>
      chapters.fold(0, (sum, chapter) => sum + chapter.retainedEncryptedBytes);
}

/// 一本书在某个音色下的下载目录（书名/封面/章节表），入队时落库，管理界面
/// 靠它自举，不依赖打开过的页面传元数据。
@immutable
class CachedAudioBook {
  CachedAudioBook({
    required this.bookId,
    required this.title,
    required this.cover,
    required this.toneId,
    required List<Chapter> chapters,
    this.toneName = '',
  }) : chapters = List<Chapter>.unmodifiable(chapters);

  final String bookId;
  final String title;
  final String cover;
  final String toneId;
  final List<Chapter> chapters;

  /// 导出目录使用的音色显示名；为空时由导出层回退到“默认音色”。
  final String toneName;

  Map<String, dynamic> toMap() => {
    'bookId': bookId,
    'title': title,
    'cover': cover,
    'toneId': toneId,
    if (toneName.isNotEmpty) 'toneName': toneName,
    'chapters': [
      for (final chapter in chapters)
        {'itemId': chapter.itemId, 'title': chapter.title},
    ],
  };

  static CachedAudioBook? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final bookId = raw['bookId'];
    final toneId = raw['toneId'];
    if (bookId is! String || bookId.isEmpty || toneId is! String) return null;
    final rawChapters = raw['chapters'];
    final chapters = <Chapter>[
      if (rawChapters is List)
        for (final entry in rawChapters)
          if (entry is Map && entry['itemId'] is String)
            Chapter(
              itemId: entry['itemId'] as String,
              title: entry['title']?.toString() ?? '',
              volumeName: '',
            ),
    ];
    return CachedAudioBook(
      bookId: bookId,
      title: raw['title']?.toString() ?? '',
      cover: raw['cover']?.toString() ?? '',
      toneId: toneId,
      chapters: chapters,
      toneName: raw['toneName']?.toString() ?? '',
    );
  }
}

/// 听书音频的离线缓存。
///
/// 只负责记录与文件归属；下载流程见 `audio_downloader.dart`，离线命中见
/// `audio_playback_controller.dart`。
abstract interface class AudioDownloadStore {
  /// 箱是否就绪。离线命中的读路径先看这个门：Hive 未初始化时触碰
  /// openBox 会产生拦不住的游离异步错误。
  bool get isReady;

  Future<void> warmUp();

  Future<Directory> directory();

  /// 记录一本书的章节表，下载管理界面靠它显示书名与进度。
  Future<void> ensureBook(CachedAudioBook book);

  Future<void> saveChapter(CachedAudioChapter chapter);

  Future<bool> isDownloaded(String itemId, {required String toneId});

  Future<CachedAudioChapter?> chapter(String itemId, {required String toneId});

  /// 某本书在某个音色下已下载的章节 id 集合。
  Future<Set<String>> downloadedIds(String bookId, {required String toneId});

  Future<void> removeChapter(String itemId, {required String toneId});

  Future<void> removeBook(String bookId, {required String toneId});

  /// 缓存汇总。传入 [bookId]/[toneId] 时只统计对应范围；都不传时统计全库。
  Future<AudioDownloadSummary> summary({String? bookId, String? toneId});

  /// 按书/音色聚合仍保留加密音频的章节，供设置页逐本查看和逐集删除。
  Future<List<CachedAudioEncryptedBook>> encryptedBooks();

  /// 删除一集的加密音频。若这一集已有明文导出，只删加密副本并保留明文记录；
  /// 否则连章节记录一起删除。
  Future<void> removeEncryptedChapter(String itemId, {required String toneId});

  /// 只清理应用私有的加密音频；已导出的明文 M4A 不受影响。
  /// 传入 [bookId]/[toneId] 时只清理对应范围。
  Future<void> clearEncryptedCache({String? bookId, String? toneId});

  Future<int> totalBytes();

  /// 记录变更计数；下载器与界面靠它同步「已下载」状态。
  ValueListenable<int> get changes;
}

/// Hive 实现。箱名 `audio_download_v1`，与短剧箱分开：两者的记录形状、
/// 目录和删除语义都不同，混箱会让迁移和清理互相牵连。
class HiveAudioDownloadStore implements AudioDownloadStore {
  HiveAudioDownloadStore({
    HiveInterface? hive,
    this._keys,
    Future<Directory> Function()? directoryResolver,
  }) : _hive = hive ?? Hive,
       _dirResolver = directoryResolver;

  static final HiveAudioDownloadStore instance = HiveAudioDownloadStore();

  static const _boxName = 'audio_download_v1';

  /// 章节记录与内容密钥的键名。密钥单独一条，永不写进章节记录（P1-4 约定）。
  static String _chapterKey(String itemId, String toneId) =>
      'chapter:$itemId|$toneId';
  static String _keyKey(String itemId, String toneId) => 'key:$itemId|$toneId';
  static String _bookKey(String bookId, String toneId) =>
      'book:$bookId|$toneId';

  final HiveInterface _hive;
  final SecureKeyProvider? _keys;
  final Future<Directory> Function()? _dirResolver;
  Directory? _dir;

  @override
  final ValueNotifier<int> changes = ValueNotifier(0);

  Future<Box<dynamic>>? _opening;
  Future<void> _writes = Future<void>.value();

  @override
  bool get isReady => EncryptedHive.isBoxOpen(_hive, _boxName);

  @override
  Future<void> warmUp() async {
    try {
      await _box();
    } catch (_) {
      // 可选数据：打不开就退化为「本会话不查离线」。
      _opening = null;
    }
  }

  Future<Box<dynamic>> _box() async {
    if (EncryptedHive.isBoxOpen(_hive, _boxName)) {
      return EncryptedHive.box<dynamic>(_hive, _boxName);
    }
    final opening = _opening ??= _openBox();
    try {
      return await opening;
    } finally {
      if (identical(_opening, opening)) _opening = null;
    }
  }

  Future<Box<dynamic>> _openBox() => EncryptedHive.openBox<dynamic>(
    _hive,
    _boxName,
    keys: _keys,
    requireEncryption: true,
  );

  Future<T> _serialize<T>(Future<T> Function(Box<dynamic>) action) {
    final operation = _writes.then((_) async => action(await _box()));
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _) {
        _opening = null;
      },
    );
    return operation;
  }

  @override
  Future<Directory> directory() async {
    final existing = _dir;
    if (existing != null) return existing;
    final root =
        await (_dirResolver?.call() ?? getApplicationSupportDirectory());
    final dir = Directory('${root.path}${Platform.pathSeparator}offline-audio');
    await dir.create(recursive: true);
    return _dir = dir;
  }

  bool _isChapter(dynamic value) =>
      value is Map &&
      value['bookId'] is String &&
      (value['bookId'] as String).isNotEmpty &&
      value['itemId'] is String &&
      (value['itemId'] as String).isNotEmpty &&
      value['toneId'] is String &&
      (value['toneId'] as String).isNotEmpty &&
      value['filePath'] is String &&
      (value['filePath'] as String).isNotEmpty;

  @override
  Future<void> ensureBook(CachedAudioBook book) => _serialize((box) async {
    if (book.bookId.isEmpty || book.chapters.isEmpty) return;
    final record = book.toMap()
      ..['cachedAt'] = DateTime.now().millisecondsSinceEpoch;
    await box.put(_bookKey(book.bookId, book.toneId), record);
    changes.value++;
  });

  @override
  Future<void> saveChapter(CachedAudioChapter chapter) => _serialize((
    box,
  ) async {
    if (chapter.bookId.isEmpty ||
        chapter.itemId.isEmpty ||
        chapter.toneId.isEmpty) {
      return;
    }
    await _requireChapterFile(chapter);
    // 先写密钥：中途崩溃只会留下一条孤立密钥（下次删除/重下覆盖），
    // 不会出现「记录说有 key 但箱里没有」的不可播记录。
    await box.put(_keyKey(chapter.itemId, chapter.toneId), chapter.keyHex);
    await box.put(_chapterKey(chapter.itemId, chapter.toneId), chapter.toMap());
    await box.flush();
    changes.value++;
  });

  @override
  Future<bool> isDownloaded(String itemId, {required String toneId}) =>
      _serialize((box) async {
        if (itemId.isEmpty || toneId.isEmpty) return false;
        return _isChapter(box.get(_chapterKey(itemId, toneId)));
      });

  @override
  Future<CachedAudioChapter?> chapter(
    String itemId, {
    required String toneId,
  }) => _serialize((box) async {
    if (itemId.isEmpty || toneId.isEmpty) return null;
    final raw = box.get(_chapterKey(itemId, toneId));
    if (!_isChapter(raw)) return null;
    final keyHex = box.get(_keyKey(itemId, toneId));
    return CachedAudioChapter.fromMap(
      raw,
      keyHex: keyHex is String ? keyHex : '',
    );
  });

  @override
  Future<Set<String>> downloadedIds(String bookId, {required String toneId}) =>
      _serialize((box) async {
        if (bookId.isEmpty || toneId.isEmpty) return <String>{};
        return <String>{
          for (final value in box.values)
            if (_isChapter(value) &&
                value['bookId'] == bookId &&
                value['toneId'] == toneId)
              value['itemId'] as String,
        };
      });

  @override
  Future<void> removeChapter(String itemId, {required String toneId}) =>
      _serialize((box) async {
        if (itemId.isEmpty || toneId.isEmpty) return;
        final raw = box.get(_chapterKey(itemId, toneId));
        if (_isChapter(raw)) await _deleteChapterFile(raw);
        await box.deleteAll([
          _chapterKey(itemId, toneId),
          _keyKey(itemId, toneId),
        ]);
        await box.flush();
        changes.value++;
      });

  @override
  Future<void> removeBook(String bookId, {required String toneId}) =>
      _serialize((box) async {
        if (bookId.isEmpty || toneId.isEmpty) return;
        final doomed = <String>[_bookKey(bookId, toneId)];
        for (final value in box.values) {
          if (!_isChapter(value) ||
              value['bookId'] != bookId ||
              value['toneId'] != toneId) {
            continue;
          }
          doomed
            ..add(_chapterKey(value['itemId'] as String, toneId))
            ..add(_keyKey(value['itemId'] as String, toneId));
          await _deleteChapterFile(value);
        }
        await box.deleteAll(doomed);
        changes.value++;
      });

  @override
  Future<AudioDownloadSummary> summary({String? bookId, String? toneId}) =>
      _serialize((box) async {
        var downloadedChapters = 0;
        var downloadedBytes = 0;
        var encryptedChapters = 0;
        var encryptedBytes = 0;
        String? latestExportLabel;
        var latestExportAt = -1;
        for (final value in box.values) {
          if (!_isChapter(value)) continue;
          if (bookId != null && value['bookId'] != bookId) continue;
          if (toneId != null && value['toneId'] != toneId) continue;
          final rawBytes = value['bytes'];
          final bytes = rawBytes is num && rawBytes.isFinite && rawBytes > 0
              ? rawBytes.toInt()
              : 0;
          downloadedChapters++;
          downloadedBytes += bytes;

          final plain = value['plain'] == true;
          final encryptedPath = value['encryptedPath'];
          final retainedEncrypted =
              !plain || encryptedPath is String && encryptedPath.isNotEmpty;
          if (retainedEncrypted) {
            encryptedChapters++;
            if (plain) {
              final rawEncryptedBytes = value['encryptedBytes'];
              if (rawEncryptedBytes is num &&
                  rawEncryptedBytes.isFinite &&
                  rawEncryptedBytes > 0) {
                encryptedBytes += rawEncryptedBytes.toInt();
              }
            } else {
              encryptedBytes += bytes;
            }
          }

          if (!plain) continue;
          final label = value['targetLabel'];
          if (label is! String || label.isEmpty) continue;
          final rawCachedAt = value['cachedAt'];
          final cachedAt = rawCachedAt is num && rawCachedAt.isFinite
              ? rawCachedAt.toInt()
              : 0;
          if (cachedAt >= latestExportAt) {
            latestExportAt = cachedAt;
            latestExportLabel = label;
          }
        }
        return AudioDownloadSummary(
          downloadedChapters: downloadedChapters,
          downloadedBytes: downloadedBytes,
          encryptedChapters: encryptedChapters,
          encryptedBytes: encryptedBytes,
          latestExportLabel: latestExportLabel,
        );
      });

  @override
  Future<List<CachedAudioEncryptedBook>> encryptedBooks() => _serialize((
    box,
  ) async {
    final books = <(String, String), CachedAudioBook>{};
    final grouped = <(String, String), List<CachedAudioChapter>>{};
    for (final key in box.keys) {
      if (key is! String) continue;
      final value = box.get(key);
      if (key.startsWith('book:')) {
        final book = CachedAudioBook.fromMap(value);
        if (book != null) books[(book.bookId, book.toneId)] = book;
        continue;
      }
      if (!key.startsWith('chapter:') || !_isChapter(value)) continue;
      final plain = value['plain'] == true;
      final encryptedPath = value['encryptedPath'];
      final hasEncrypted =
          !plain || (encryptedPath is String && encryptedPath.isNotEmpty);
      if (!hasEncrypted) continue;
      final chapter = CachedAudioChapter.fromMap(value);
      if (chapter == null) continue;
      grouped
          .putIfAbsent((
            chapter.bookId,
            chapter.toneId,
          ), () => <CachedAudioChapter>[])
          .add(chapter);
    }

    final result = <CachedAudioEncryptedBook>[];
    for (final entry in grouped.entries) {
      final chapters = entry.value
        ..sort((a, b) {
          final byIndex = a.index.compareTo(b.index);
          if (byIndex != 0) return byIndex;
          final byTitle = a.title.compareTo(b.title);
          if (byTitle != 0) return byTitle;
          return a.itemId.compareTo(b.itemId);
        });
      final first = chapters.first;
      final book = books[entry.key];
      final title = book == null || book.title.isEmpty ? '未知有声书' : book.title;
      result.add(
        CachedAudioEncryptedBook(
          bookId: first.bookId,
          toneId: first.toneId,
          title: title,
          toneName: book?.toneName ?? '',
          cover: book?.cover ?? '',
          chapters: chapters,
        ),
      );
    }
    result.sort((a, b) {
      final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      if (byTitle != 0) return byTitle;
      final byTone = a.toneName.toLowerCase().compareTo(
        b.toneName.toLowerCase(),
      );
      if (byTone != 0) return byTone;
      return a.toneId.compareTo(b.toneId);
    });
    return result;
  });

  @override
  Future<void> removeEncryptedChapter(
    String itemId, {
    required String toneId,
  }) => _serialize((box) async {
    if (itemId.isEmpty || toneId.isEmpty) return;
    final key = _chapterKey(itemId, toneId);
    final value = box.get(key);
    if (!_isChapter(value)) return;
    await _clearEncryptedRecord(box, key, value);
    await box.flush();
    changes.value++;
  });

  @override
  Future<void> clearEncryptedCache({String? bookId, String? toneId}) =>
      _serialize((box) async {
        var changed = false;
        for (final key in box.keys.toList()) {
          if (key is! String || !key.startsWith('chapter:')) continue;
          final value = box.get(key);
          if (!_isChapter(value)) continue;
          if (bookId != null && value['bookId'] != bookId) continue;
          if (toneId != null && value['toneId'] != toneId) continue;
          await _clearEncryptedRecord(box, key, value);
          changed = true;
        }
        if (!changed) return;
        await box.flush();
        changes.value++;
      });

  /// 把一条章节记录里的加密副本删掉。
  ///
  /// 有明文导出的记录只清掉 `encryptedPath`/`encryptedBytes`，`filePath`
  /// 仍指向 SAF 明文；只有加密缓存的记录则连章节记录和密钥一起删除。
  Future<void> _clearEncryptedRecord(
    Box<dynamic> box,
    String key,
    Map<dynamic, dynamic> value,
  ) async {
    final itemId = value['itemId'] as String;
    final toneId = value['toneId'] as String;
    if (value['plain'] == true) {
      final encryptedPath = value['encryptedPath'];
      if (encryptedPath is String && encryptedPath.isNotEmpty) {
        await _deleteOwnedFile(encryptedPath);
      }
      final next = Map<String, dynamic>.from(value)
        ..remove('encryptedPath')
        ..remove('encryptedBytes');
      await box.put(key, next);
      await box.delete(_keyKey(itemId, toneId));
      return;
    }
    final path = value['filePath'];
    if (path is String && path.isNotEmpty) await _deleteOwnedFile(path);
    await box.deleteAll([key, _keyKey(itemId, toneId)]);
  }

  @override
  Future<int> totalBytes() => _serialize((box) async {
    var bytes = 0;
    for (final value in box.values) {
      if (!_isChapter(value)) continue;
      final size = value['bytes'];
      if (size is num && size.isFinite && size > 0) bytes += size.toInt();
    }
    return bytes;
  });

  Future<void> _requireChapterFile(CachedAudioChapter chapter) async {
    if (chapter.plain) {
      // 明文导出是 SAF Document，不能用 File.exists 验证；导出通道在写入、
      // rename 前已经完成校验，这里只拒绝明显不完整的记录。保留的加密终稿
      // 由导出流程负责保证存在。
      if (chapter.filePath.isEmpty || chapter.bytes <= 0) {
        throw StateError('Exported audio record is incomplete');
      }
      return;
    }
    await _requireExistingFile(chapter.filePath, chapter.bytes);
  }

  Future<void> _deleteChapterFile(Map<dynamic, dynamic> value) async {
    final path = value['filePath'] as String;
    if (value['plain'] == true) {
      // 外部明文文件只通过 SAF 删除；删除失败时仍移除记录，避免把无法访问
      // 的目录永久卡在管理页里。
      if (AudioExportChannel.instance.isSupported) {
        await AudioExportChannel.instance.deleteExport(path);
      }
      // 明文导出后仍保留的加密终稿也归属这条记录；删除离线音频时一并回收。
      final encryptedPath = value['encryptedPath'];
      if (encryptedPath is String && encryptedPath.isNotEmpty) {
        await _deleteOwnedFile(encryptedPath);
      }
      return;
    }
    await _deleteOwnedFile(path);
  }

  Future<void> _requireExistingFile(String path, int bytes) async {
    final file = File(path);
    if (bytes <= 0 || !await file.exists()) {
      throw FileSystemException('Completed download file conflict', path);
    }
  }

  /// 只删属于本箱目录的文件。
  ///
  /// 记录里的路径可以被改箱内容的人指向任意位置，直接 `File(...).delete()`
  /// 就成了任意文件删除（短剧侧 CRIT 同源问题）。路径不在 `offline-audio`
  /// 根内时保留文件、只删记录。两边都解析成真实路径再比：`absolute` 不折叠
  /// `..`，`<root>/../x` 会被误判为根内。
  Future<void> _deleteOwnedFile(String filePath) async {
    try {
      final root = await (await directory()).resolveSymbolicLinks();
      final file = File(filePath);
      if (await FileSystemEntity.type(filePath, followLinks: false) ==
          FileSystemEntityType.notFound) {
        return;
      }
      final resolved = await file.resolveSymbolicLinks();
      if (!_within(root, resolved)) return;
      await file.delete();
      if (await file.exists()) {
        throw FileSystemException(
          'Download file deletion incomplete',
          filePath,
        );
      }
    } on ArgumentError catch (_) {
      // Invalid persisted paths do not authorize a file deletion.
    }
  }

  static bool _within(String root, String candidate) {
    final normalizedRoot = root.replaceAll('\\', '/').toLowerCase();
    final normalized = candidate.replaceAll('\\', '/').toLowerCase();
    return normalized == normalizedRoot ||
        normalized.startsWith('$normalizedRoot/');
  }
}
