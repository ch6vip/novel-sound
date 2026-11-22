import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/media_item.dart';
import '../../services/audio_download_preferences.dart';
import '../../services/audio_download_store.dart';
import '../../services/audio_downloader.dart';
import '../../services/audio_export_channel.dart';

/// 听书页「下载」弹层里的**离线音频**区块。
///
/// 文本缓存与音频缓存是两件事：用户在这一页听到的是真人讲书/智能朗读的
/// 加密音频流，只把章节正文存下来，离线时依然打不开播放（issue #81）。
/// 这个区块把当前音色的音频按章下载到本地，播放器命中后即可离线回放。
class AudioOfflineSection extends StatefulWidget {
  const AudioOfflineSection({
    super.key,
    required this.bookId,
    required this.title,
    required this.cover,
    required this.toneId,
    required this.chapters,
    this.toneName = '',
    this.downloader,
    this.store,
    this.plainExportReadyOverride,
  });

  final String bookId;
  final String title;
  final String cover;

  /// 当前音色。同一章在不同音色下是两份资源，因此下载也按音色区分。
  final String toneId;
  final List<Chapter> chapters;

  /// 导出目录使用的音色显示名，可为空。
  final String toneName;

  /// 测试注入用；生产走单例。
  final AudioDownloader? downloader;
  final AudioDownloadStore? store;

  /// 仅测试用：覆盖“明文导出已就绪”的判断，避免测试环境没有 Android SAF。
  final bool? plainExportReadyOverride;

  @override
  State<AudioOfflineSection> createState() => _AudioOfflineSectionState();
}

class _AudioOfflineSectionState extends State<AudioOfflineSection> {
  AudioDownloader get _downloader =>
      widget.downloader ?? AudioDownloader.instance;
  AudioDownloadStore get _store =>
      widget.store ?? HiveAudioDownloadStore.instance;

  Set<String> _downloaded = const {};
  Set<String> _exportable = const {};
  int _encryptedChapters = 0;
  int _encryptedBytes = 0;
  String? _exportLabel;
  String? _error;
  String? _rangeLabel;
  List<Chapter>? _batch;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _downloader.addListener(_onChanged);
    _store.changes.addListener(_onStoreChanged);
    AudioDownloadPreferences.instance.value.addListener(_onPreferencesChanged);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _downloader.removeListener(_onChanged);
    _store.changes.removeListener(_onStoreChanged);
    AudioDownloadPreferences.instance.value.removeListener(
      _onPreferencesChanged,
    );
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    // 下载完成会写 store（那边也会通知），这里只在队列清空时刷一次体积。
    if (!_downloader.value.any(
      (task) =>
          task.status == AudioDownloadStatus.downloading ||
          task.status == AudioDownloadStatus.exporting ||
          task.status == AudioDownloadStatus.waiting,
    )) {
      unawaited(_refresh());
    }
  }

  void _onStoreChanged() {
    if (!mounted) return;
    unawaited(_refresh());
  }

  void _onPreferencesChanged() {
    if (!mounted) return;
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    try {
      final summary = await _store.summary(
        bookId: widget.bookId,
        toneId: widget.toneId,
      );
      final books = await _store.encryptedBooks();
      var exportReady = widget.plainExportReadyOverride ?? false;
      if (widget.plainExportReadyOverride == null &&
          AudioExportChannel.instance.isSupported) {
        try {
          final settings = await AudioDownloadPreferences.instance.load();
          exportReady = settings.plainExport && settings.hasDirectory;
        } catch (_) {
          // 设置读取失败时不影响离线缓存本身。
        }
      }
      final exportable = <String>{
        if (exportReady)
          for (final book in books)
            if (book.bookId == widget.bookId && book.toneId == widget.toneId)
              for (final chapter in book.chapters)
                if (!chapter.plain) chapter.itemId,
      };
      final currentIds = <String>{
        for (final chapter in widget.chapters) chapter.itemId,
      };
      // “已下载”只认仍然存在的加密音频。只有明文导出、没有加密副本的
      // 记录不算音频缓存；用户重新选到这些集时会正常下载并再次导出。
      final encryptedIds = <String>{
        for (final book in books)
          if (book.bookId == widget.bookId && book.toneId == widget.toneId)
            for (final chapter in book.chapters)
              if (currentIds.contains(chapter.itemId)) chapter.itemId,
      };
      if (!mounted) return;
      setState(() {
        _downloaded = encryptedIds;
        _exportable = exportable;
        _encryptedChapters = summary.encryptedChapters;
        _encryptedBytes = summary.encryptedBytes;
        _exportLabel = summary.latestExportLabel;
        _error = null;
      });
    } catch (_) {
      if (mounted) setState(() => _error = '无法读取离线音频记录');
    }
  }

  List<Chapter> get _pending => [
    for (final chapter in widget.chapters)
      if (!_downloaded.contains(chapter.itemId) ||
          _exportable.contains(chapter.itemId))
        chapter,
  ];

  List<AudioDownloadTask> get _mine => [
    for (final task in _downloader.value)
      if (task.bookId == widget.bookId && task.toneId == widget.toneId) task,
  ];

  /// 选中范围内需要处理的章节：没有加密缓存的，以及已有加密缓存、只待导出明文的。
  List<Chapter> _pendingInRange(int from, int to) => [
    for (var i = 0; i < widget.chapters.length; i++)
      if (i + 1 >= from &&
          i + 1 <= to &&
          (!_downloaded.contains(widget.chapters[i].itemId) ||
              _exportable.contains(widget.chapters[i].itemId)))
        widget.chapters[i],
  ];

  Future<void> _startDownload(
    List<Chapter> chapters, {
    String? rangeLabel,
  }) async {
    if (chapters.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _rangeLabel = rangeLabel;
      _batch = chapters;
    });
    try {
      await _downloader.enqueue(
        book: CachedAudioBook(
          bookId: widget.bookId,
          title: widget.title,
          cover: widget.cover,
          toneId: widget.toneId,
          chapters: widget.chapters,
          toneName: widget.toneName,
        ),
        chapters: chapters,
      );
    } on ArgumentError catch (error) {
      if (mounted) setState(() => _error = '无法下载：${error.message}');
    } on Exception catch (error) {
      if (mounted) setState(() => _error = '无法下载：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 自定义起止集数。用文本输入而不是预设档位：一本书可能上千集，
  /// 用户经常只想补下某一段（例如 1-100）。
  Future<void> _showRangePicker() async {
    final total = widget.chapters.length;
    if (total == 0 || _pending.isEmpty) return;
    final firstPending = widget.chapters.indexWhere(
      (chapter) =>
          !_downloaded.contains(chapter.itemId) ||
          _exportable.contains(chapter.itemId),
    );
    final defaultFrom = firstPending < 0 ? 1 : firstPending + 1;
    final defaultTo = math.min(total, defaultFrom + 99);
    var fromText = '$defaultFrom';
    var toText = '$defaultTo';
    String? error;
    final range = await showDialog<({int from, int to})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('选择集数范围'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('本书共 $total 集，已导出明文的集会跳过，已有加密缓存的集会直接导出。'),
              const SizedBox(height: 12),
              TextFormField(
                key: const Key('audio_offline_range_from'),
                initialValue: fromText,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: '起始集',
                  hintText: '1',
                ),
                onChanged: (value) => fromText = value,
              ),
              const SizedBox(height: 8),
              TextFormField(
                key: const Key('audio_offline_range_to'),
                initialValue: toText,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  labelText: '结束集',
                  hintText: '$total',
                ),
                onChanged: (value) => toText = value,
              ),
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const Key('audio_offline_range_confirm'),
              onPressed: () {
                final from = int.tryParse(fromText.trim());
                final to = int.tryParse(toText.trim());
                if (from == null || to == null) {
                  setLocal(() => error = '请输入数字');
                  return;
                }
                if (from < 1 || to > total || from > to) {
                  setLocal(() => error = '范围需在 1-$total 内，且起始不大于结束');
                  return;
                }
                if (_pendingInRange(from, to).isEmpty) {
                  setLocal(() => error = '该范围没有需要处理的集');
                  return;
                }
                Navigator.of(dialogContext).pop((from: from, to: to));
              },
              child: const Text('开始下载'),
            ),
          ],
        ),
      ),
    );
    if (range == null || !mounted) return;
    final selected = _pendingInRange(range.from, range.to);
    if (selected.isEmpty) return;
    await _startDownload(selected, rangeLabel: '第 ${range.from}-${range.to} 集');
  }

  Future<void> _removeEncrypted() async {
    final count = _encryptedChapters;
    if (count == 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除加密音频'),
        content: Text(
          '将删除本书当前音色的 $count 集加密音频缓存；已导出的通用 M4A '
          '不会被删除。只有加密缓存的集会失去离线播放，联网后可重新下载。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('audio_offline_remove_encrypted_confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _store.clearEncryptedCache(
        bookId: widget.bookId,
        toneId: widget.toneId,
      );
      await _refresh();
    } on Exception catch (error) {
      if (mounted) setState(() => _error = '删除失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = widget.chapters.length;
    final tasks = _mine;
    final active = tasks.where(
      (task) =>
          task.status == AudioDownloadStatus.downloading ||
          task.status == AudioDownloadStatus.exporting ||
          task.status == AudioDownloadStatus.waiting,
    );
    final running = active.isNotEmpty;
    final failed = tasks.firstWhere(
      (task) => task.status == AudioDownloadStatus.failed,
      orElse: () => const AudioDownloadTask(
        bookId: '',
        itemId: '',
        toneId: '',
        title: '',
        index: 0,
        status: AudioDownloadStatus.completed,
      ),
    );
    final pending = _pending;
    final batch = _batch;
    final pendingDownload = pending
        .where((chapter) => !_exportable.contains(chapter.itemId))
        .length;
    final pendingExport = pending.length - pendingDownload;
    final batchDone = batch == null
        ? 0
        : batch.where((chapter) {
            final id = chapter.itemId;
            return _downloaded.contains(id) && !_exportable.contains(id);
          }).length;
    final downloadedLabel = _encryptedChapters == 0
        ? '尚未缓存加密音频'
        : '已下载加密音频 $_encryptedChapters / $total 集';
    final encryptedLabel = '加密缓存占用：${_formatBytes(_encryptedBytes)}';
    late final String audioActionLabel;
    if (pending.isEmpty) {
      audioActionLabel = '本音色已全部下载';
    } else if (pendingExport == 0) {
      audioActionLabel = '下载剩余 $pendingDownload 集音频';
    } else if (pendingDownload == 0) {
      audioActionLabel = '导出明文 $pendingExport 集';
    } else {
      audioActionLabel = '下载 $pendingDownload 集 · 导出 $pendingExport 集';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(height: 32),
        Text('离线音频', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(downloadedLabel, key: const Key('audio_offline_summary')),
        if (_encryptedChapters > 0) ...[
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(encryptedLabel, key: const Key('audio_offline_encrypted')),
              TextButton.icon(
                key: const Key('audio_offline_remove_encrypted'),
                onPressed: running ? null : () => unawaited(_removeEncrypted()),
                icon: const Icon(LucideIcons.trash, size: 16),
                label: const Text('删除加密音频'),
              ),
            ],
          ),
        ],
        const SizedBox(height: 6),
        Text(
          '断网也能继续听。默认另存明文 M4A；已有加密缓存的集直接导出，'
          '关闭明文导出或未选目录时只保存加密缓存。',
          style: theme.textTheme.bodySmall,
        ),
        if (_exportLabel case final exportLabel?) ...[
          const SizedBox(height: 6),
          Text(
            '已导出：${_exportFileName(exportLabel)}',
            key: const Key('audio_offline_export_file'),
            style: theme.textTheme.bodySmall,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (_exportFolder(exportLabel) case final folder?) ...[
            const SizedBox(height: 2),
            Text(
              '目录：$folder',
              key: const Key('audio_offline_export_folder'),
              style: theme.textTheme.bodySmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (running)
              FilledButton.tonalIcon(
                key: const Key('audio_offline_pause'),
                onPressed: () {
                  for (final task in active) {
                    _downloader.pause(task.itemId, toneId: task.toneId);
                  }
                },
                icon: const Icon(Icons.pause_circle_outline),
                label: const Text('暂停下载'),
              )
            else ...[
              FilledButton(
                key: const Key('audio_offline_start'),
                onPressed: _busy || pending.isEmpty
                    ? null
                    : () => unawaited(_startDownload(pending)),
                child: Text(audioActionLabel),
              ),
              OutlinedButton(
                key: const Key('audio_offline_range'),
                onPressed: _busy || pending.isEmpty
                    ? null
                    : () => unawaited(_showRangePicker()),
                child: const Text('自定义集数范围'),
              ),
              if (tasks.any(
                (task) =>
                    task.status == AudioDownloadStatus.paused ||
                    task.status == AudioDownloadStatus.failed,
              ))
                OutlinedButton(
                  key: const Key('audio_offline_resume'),
                  onPressed: _downloader.resumeAll,
                  child: const Text('继续下载'),
                ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        Text('按目录顺序从 1 开始，已缓存的集会跳过。', style: theme.textTheme.bodySmall),
        if (running) ...[
          const SizedBox(height: 12),
          if (_rangeLabel != null) Text('正在下载 $_rangeLabel'),
          Text(
            batch == null || batch.isEmpty
                ? '正在下载 ${total - pending.length} / $total 集'
                : '正在下载 $batchDone / ${batch.length} 集',
            key: const Key('audio_offline_progress'),
          ),
        ],
        if (failed.error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '${failed.title}：${failed.error}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _error!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
      ],
    );
  }

  static String _exportFileName(String label) {
    final slash = label.lastIndexOf('/');
    return slash < 0 ? label : label.substring(slash + 1);
  }

  static String? _exportFolder(String label) {
    final slash = label.lastIndexOf('/');
    if (slash <= 0) return null;
    return label.substring(0, slash);
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
