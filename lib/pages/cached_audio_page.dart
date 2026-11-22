import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/audio_download_store.dart';
import '../services/chapter_cache_store.dart' show formatCacheBytes;
import '../widgets/cache/cache_page_widgets.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/shelf/shelf_design.dart';
import '../widgets/wenku/wenku_ui.dart';

/// 「设置 → 数据 → 听书音频缓存」。
///
/// 这里管理的是应用私有的加密音频，不是用户选择目录里导出的明文 M4A。
/// 下载时仍会先落加密终稿；开启明文导出后明文文件另行保存，加密终稿保留，
/// 因此两边的占用需要分开显示、分开清理。
class CachedAudioPage extends StatefulWidget {
  const CachedAudioPage({super.key, this.store});

  /// 测试注入用；生产走单例。
  final AudioDownloadStore? store;

  @override
  State<CachedAudioPage> createState() => _CachedAudioPageState();
}

class _CachedAudioPageState extends State<CachedAudioPage> {
  late final AudioDownloadStore _store =
      widget.store ?? HiveAudioDownloadStore.instance;

  List<CachedAudioEncryptedBook> _books = const [];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _store.changes.addListener(_reload);
    unawaited(_reload());
  }

  @override
  void dispose() {
    _store.changes.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final books = await _store.encryptedBooks();
      if (!mounted) return;
      setState(() {
        _books = books;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '无法读取听书音频缓存：$error';
      });
    }
  }

  Future<void> _clearAll() async {
    if (_busy || _books.isEmpty) return;
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '清理全部加密音频缓存',
      message:
          '只会删除应用私有的加密音频；已导出的通用 M4A 不受影响。'
          '未导出的集删除后需要联网重新下载。',
      confirmLabel: '清理',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      await _store.clearEncryptedCache();
      await _reload();
    } catch (error) {
      if (mounted) setState(() => _error = '清理失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _open(CachedAudioEncryptedBook book) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CachedAudioBookPage(
          bookId: book.bookId,
          toneId: book.toneId,
          title: book.title,
          toneName: book.toneName,
          store: widget.store,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final totalChapters = _books.fold<int>(
      0,
      (sum, book) => sum + book.chapterCount,
    );
    final totalBytes = _books.fold<int>(0, (sum, book) => sum + book.bytes);
    final uniqueBooks = _books.map((book) => book.bookId).toSet().length;
    return SettingsArchivePage(
      title: '听书音频缓存',
      code: 'AUDIO / OFFLINE CACHE',
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: featurePadding(context),
                  children: [
                    CacheSummaryCard(
                      icon: CupertinoIcons.headphones,
                      title: uniqueBooks == 0
                          ? '暂无加密音频缓存'
                          : '已缓存 $uniqueBooks 本有声书 · 共 $totalChapters 集',
                      subtitle: uniqueBooks == 0
                          ? '下载听书音频后会在这里按书显示'
                          : '占用空间：${formatCacheBytes(totalBytes)} · 点击一本查看分集',
                    ),
                    const SizedBox(height: 16),
                    const SettingsHint(
                      '下载听书音频时会先在应用内保存一份加密缓存，用于断线续传和'
                      '离线回放。开启明文导出后，通用 M4A 会另外写入你选择的目录，'
                      '这份加密缓存仍会保留。这里只管理加密缓存，不删除已导出的文件。',
                    ),
                    if (_books.isEmpty) ...[
                      const SizedBox(height: 36),
                      const Center(
                        child: Icon(CupertinoIcons.headphones, size: 42),
                      ),
                      const SizedBox(height: 12),
                      const Center(
                        child: Text(
                          '暂无加密音频缓存',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ] else ...[
                      const SizedBox(height: 20),
                      for (final book in _books) _bookRow(book),
                      const SizedBox(height: 12),
                      Center(
                        child: SettingsAction(
                          label: '清理全部加密音频缓存',
                          icon: LucideIcons.trash,
                          style: SettingsActionStyle.outlined,
                          expand: true,
                          onPressed: _busy ? null : _clearAll,
                        ),
                      ),
                    ],
                    if (_error case final error?) ...[
                      const SizedBox(height: 12),
                      SettingsNotice(
                        icon: CupertinoIcons.exclamationmark_triangle,
                        classicIcon: LucideIcons.circle_alert,
                        title: '操作失败',
                        message: error,
                      ),
                    ],
                  ],
                ),
              ),
            ),
    );
  }

  Widget _bookRow(CachedAudioEncryptedBook book) {
    final tone = _shortTone(book.toneName);
    final subtitle = StringBuffer()
      ..write('${book.chapterCount} 集 · ${formatCacheBytes(book.bytes)}');
    if (tone.isNotEmpty) {
      subtitle
        ..write(' · 音色 ')
        ..write(tone);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SettingsGroupCard(
        showDividers: false,
        children: [
          SettingsRow(
            icon: CupertinoIcons.headphones,
            iconTile: true,
            title: book.title,
            subtitle: subtitle.toString(),
            onTap: () => _open(book),
          ),
        ],
      ),
    );
  }

  static String _shortTone(String toneName) {
    final tone = toneName.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (tone.length <= 22) return tone;
    return '${tone.substring(0, 22)}…';
  }
}

/// 单本有声书的加密分集列表。
class CachedAudioBookPage extends StatefulWidget {
  const CachedAudioBookPage({
    super.key,
    required this.bookId,
    required this.toneId,
    required this.title,
    this.toneName = '',
    this.store,
  });

  final String bookId;
  final String toneId;
  final String title;
  final String toneName;
  final AudioDownloadStore? store;

  @override
  State<CachedAudioBookPage> createState() => _CachedAudioBookPageState();
}

class _CachedAudioBookPageState extends State<CachedAudioBookPage> {
  late final AudioDownloadStore _store =
      widget.store ?? HiveAudioDownloadStore.instance;

  CachedAudioEncryptedBook? _book;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _store.changes.addListener(_reload);
    unawaited(_reload());
  }

  @override
  void dispose() {
    _store.changes.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final books = await _store.encryptedBooks();
      CachedAudioEncryptedBook? found;
      for (final book in books) {
        if (book.bookId == widget.bookId && book.toneId == widget.toneId) {
          found = book;
          break;
        }
      }
      if (!mounted) return;
      setState(() {
        _book = found;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '无法读取分集缓存：$error';
      });
    }
  }

  Future<void> _delete(CachedAudioChapter episode) async {
    if (_busy) return;
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '删除这一集的加密音频',
      message:
          '已导出的通用 M4A 不会被删除；这一集如果只有加密缓存，'
          '删除后将无法离线播放，联网后可重新下载。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      await _store.removeEncryptedChapter(
        episode.itemId,
        toneId: episode.toneId,
      );
      await _reload();
    } catch (error) {
      if (mounted) setState(() => _error = '删除失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = _book;
    final chapters = book?.chapters ?? const <CachedAudioChapter>[];
    final bytes = book?.bytes ?? 0;
    final toneName = book != null && book.toneName.isNotEmpty
        ? book.toneName
        : widget.toneName;
    final tone = _CachedAudioPageState._shortTone(toneName);
    return SettingsArchivePage(
      title: widget.title.isEmpty ? '有声书' : widget.title,
      code: 'AUDIO / OFFLINE CACHE',
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: featurePadding(context),
                  children: [
                    CacheSummaryCard(
                      icon: CupertinoIcons.headphones,
                      title: chapters.isEmpty
                          ? '暂无加密音频'
                          : '已缓存 ${chapters.length} 集',
                      subtitle: chapters.isEmpty
                          ? '这一本在当前音色下没有加密缓存'
                          : '占用空间：${formatCacheBytes(bytes)}'
                                '${tone.isEmpty ? '' : ' · 音色 $tone'}',
                    ),
                    const SizedBox(height: 16),
                    const SettingsHint(
                      '列表只显示应用内加密音频。删除单集会同时删除对应的加密文件；'
                      '已经导出的 M4A 不会受影响。',
                    ),
                    if (chapters.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      SettingsGroupCard(
                        children: [
                          for (final episode in chapters)
                            SettingsRow(
                              title: _episodeTitle(episode),
                              subtitle:
                                  '${episode.plain ? '已导出明文' : '仅加密缓存'}'
                                  ' · ${formatCacheBytes(episode.retainedEncryptedBytes)}',
                              trailing: IconButton(
                                key: ValueKey(
                                  'audio_encrypted_delete_${episode.itemId}',
                                ),
                                tooltip: '删除这一集的加密音频',
                                onPressed: _busy
                                    ? null
                                    : () => unawaited(_delete(episode)),
                                icon: Icon(
                                  LucideIcons.trash,
                                  size: 20,
                                  color: HomePalette.of(context).eink
                                      ? Colors.black
                                      : ShelfTokens.deleteRed,
                                ),
                              ),
                              showChevron: false,
                            ),
                        ],
                      ),
                    ],
                    if (_error case final error?) ...[
                      const SizedBox(height: 12),
                      SettingsNotice(
                        icon: CupertinoIcons.exclamationmark_triangle,
                        classicIcon: LucideIcons.circle_alert,
                        title: '操作失败',
                        message: error,
                      ),
                    ],
                  ],
                ),
              ),
            ),
    );
  }

  static String _episodeTitle(CachedAudioChapter episode) {
    final title = episode.title.trim();
    final number = episode.index + 1;
    if (title.isEmpty) return '第 $number 集';
    return '第 $number 集 · $title';
  }
}
