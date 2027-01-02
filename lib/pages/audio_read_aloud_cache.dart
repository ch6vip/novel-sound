import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/legado_http_tts_cache.dart';
import '../services/read_aloud_cache_log.dart';
import '../services/system_tts.dart';
import '../widgets/home/home_design.dart';
import 'audio_read_aloud_background.dart';
import '../widgets/wenku/wenku_overlay.dart' show confirmArchiveAction;

Future<void> showReadAloudCacheSettings(
  BuildContext context,
  SystemTtsPlayback tts, {
  bool liquid = true,
}) => _panel(context, liquid, title: '朗读音频缓存', child: _CachePanel(tts));

Future<void> showReadAloudTaskLog(
  BuildContext context,
  SystemTtsPlayback tts, {
  bool liquid = true,
}) => _panel(context, liquid, title: '朗读任务日志', child: _TaskLogPanel(tts));

Future<void> _panel(
  BuildContext context,
  bool liquid, {
  required String title,
  required Widget child,
}) {
  final eink = HomePalette.of(context).eink;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ReadAloudGlassSurface(
        eink: eink,
        liquid: liquid,
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .84,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: Text(title),
                  trailing: IconButton(
                    tooltip: '关闭$title',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                    child: child,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

String _bytes(int value) {
  if (value >= 1024 * 1024 * 1024) {
    return '${(value / (1024 * 1024 * 1024)).toStringAsFixed(2)} GiB';
  }
  if (value >= 1024 * 1024) {
    return '${(value / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }
  if (value >= 1024) return '${(value / 1024).toStringAsFixed(1)} KiB';
  return '$value B';
}

/// Embeddable in mode settings. A saved change immediately wakes the existing
/// scheduler, without restarting or resuming the current narration session.
class ReadAloudPrefetchConcurrencyControl extends StatefulWidget {
  const ReadAloudPrefetchConcurrencyControl({super.key, required this.tts});
  final SystemTtsPlayback tts;

  @override
  State<ReadAloudPrefetchConcurrencyControl> createState() =>
      _ReadAloudPrefetchConcurrencyControlState();
}

class _ReadAloudPrefetchConcurrencyControlState
    extends State<ReadAloudPrefetchConcurrencyControl> {
  bool _ready = false, _saving = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await widget.tts.cacheSettings.load();
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      if (mounted) setState(() => _message = '读取预取设置失败，请重新打开');
    }
  }

  Future<void> _change(int value) async {
    setState(() => _saving = true);
    try {
      await widget.tts.cacheSettings.setConcurrency(value);
      if (mounted) setState(() => _message = '已保存，后续音频任务按新并发数调度');
    } catch (_) {
      if (mounted) setState(() => _message = '保存失败，原设置已保留');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.tts.cacheSettings,
    builder: (context, _) {
      final palette = HomePalette.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('预取并发数', style: TextStyle(color: palette.ink)),
              ),
              DropdownButton<int>(
                key: const ValueKey('read-aloud-prefetch-concurrency'),
                value: widget.tts.cacheSettings.concurrency,
                items: [
                  for (var count = 1; count <= 16; count++)
                    DropdownMenuItem(value: count, child: Text('$count')),
                ],
                onChanged: !_ready || _saving
                    ? null
                    : (value) {
                        if (value != null) unawaited(_change(value));
                      },
              ),
            ],
          ),
          Text(
            '影响音频准备任务的同时执行数量。调低时等待在途任务完成，系统文件引擎仍按平台要求串行合成。',
            style: TextStyle(color: palette.muted, fontSize: 12, height: 1.5),
          ),
          if (_message != null) ...[
            const SizedBox(height: 6),
            Text(
              _message!,
              style: TextStyle(color: palette.accentText, fontSize: 12),
            ),
          ],
        ],
      );
    },
  );
}

class _CachePanel extends StatefulWidget {
  const _CachePanel(this.tts);
  final SystemTtsPlayback tts;
  @override
  State<_CachePanel> createState() => _CachePanelState();
}

class _CachePanelState extends State<_CachePanel> {
  HttpTtsCacheUsage? _usage;
  bool _busy = true;
  String? _message;
  late final _capacity = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _capacity.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (mounted) setState(() => _busy = true);
    try {
      await widget.tts.cacheSettings.load();
      final usage = await widget.tts.audioCacheUsage();
      if (!mounted) return;
      _capacity.text = '${widget.tts.cacheSettings.capacityGiB}';
      setState(() => _usage = usage);
    } catch (_) {
      if (mounted) setState(() => _message = '暂时无法读取音频缓存用量');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveCapacity([int? preset]) async {
    final value = preset ?? int.tryParse(_capacity.text.trim());
    if (value == null || value < 1 || value > 1024) {
      setState(() => _message = '请输入 1 到 1024 的整数 GiB 容量');
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.tts.cacheSettings.setCapacityGiB(value);
      if (!mounted) return;
      setState(() => _message = '容量已保存，已租借的播放音频会在释放后参与回收');
    } catch (_) {
      if (mounted) setState(() => _message = '容量保存失败，原设置已保留');
    } finally {
      if (mounted) await _refresh();
    }
  }

  Future<void> _clearStoryboards() async {
    final confirmed = await confirmArchiveAction(
      context,
      title: '清理本书分镜？',
      message: '删除本书缓存的分镜和阶段记录，恢复本地识别。保留角色音色、手动校正与原文。',
      destructive: true,
      confirmLabel: '清理',
    );
    if (!mounted || !confirmed) return;
    setState(() => _busy = true);
    try {
      final count = await widget.tts.clearStoryboards();
      if (mounted) setState(() => _message = '已清理 $count 章分镜');
    } catch (_) {
      if (mounted) setState(() => _message = '未能完整清理分镜，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearBook() async {
    final confirmed = await confirmArchiveAction(
      context,
      title: '清理本书朗读缓存？',
      message: '取消本书尚未开始的预取并清理合成音频。正在播放或暂停使用的文件会在释放后删除，原著正文和角色配置会保留。',
      destructive: true,
      confirmLabel: '清理',
    );
    if (!mounted || !confirmed) return;
    setState(() => _busy = true);
    try {
      final result = await widget.tts.clearBookAudioCache();
      if (!mounted) return;
      setState(
        () => _message =
            '已清理 ${result.removedFiles} 个片段。'
            '正在准备、播放或暂停使用的片段会在释放后删除。',
      );
    } catch (_) {
      if (mounted) setState(() => _message = '部分音频未能清理，请刷新用量后重试');
    } finally {
      if (mounted) await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Column(
      key: const ValueKey('read-aloud-cache-panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (_usage case final usage?) ...[
          Text(
            '全部音频 ${_bytes(usage.totalBytes)} · ${usage.files} 个片段',
            style: TextStyle(color: palette.ink),
          ),
          const SizedBox(height: 8),
          Text(
            '本书音频 ${_bytes(usage.bookBytes)} · ${usage.bookFiles} 个片段',
            style: TextStyle(color: palette.ink),
          ),
          const SizedBox(height: 8),
          Text(
            '使用中的音频 ${_bytes(usage.pinnedBytes)}',
            style: TextStyle(color: palette.muted),
          ),
        ],
        const SizedBox(height: 18),
        TextField(
          key: const ValueKey('read-aloud-cache-capacity'),
          controller: _capacity,
          enabled: !_busy,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: '全局音频缓存容量',
            suffixText: 'GiB',
            helperText: '范围 1–1024 GiB，按最近使用时间回收',
            helperMaxLines: 3,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final value in [2, 5, 10, 20])
              ActionChip(
                label: Text('$value GiB'),
                onPressed: _busy ? null : () => unawaited(_saveCapacity(value)),
              ),
          ],
        ),
        const SizedBox(height: 12),
        FilledButton(
          key: const ValueKey('read-aloud-cache-save-capacity'),
          onPressed: _busy ? null : () => unawaited(_saveCapacity()),
          child: const Text('保存容量'),
        ),
        OutlinedButton(
          key: const ValueKey('read-aloud-cache-clear-book'),
          onPressed: _busy ? null : () => unawaited(_clearBook()),
          child: const Text('清理本书朗读缓存'),
        ),
        OutlinedButton(
          key: const ValueKey('read-aloud-clear-storyboards'),
          onPressed: _busy ? null : _clearStoryboards,
          child: const Text('清理本书分镜'),
        ),
        TextButton(
          key: const ValueKey('read-aloud-cache-refresh'),
          onPressed: _busy ? null : () => unawaited(_refresh()),
          child: const Text('刷新用量'),
        ),
        if (_message != null)
          Text(_message!, style: TextStyle(color: palette.accentText)),
        const SizedBox(height: 8),
        Text(
          '用量为打开或刷新时的磁盘统计。旧版共享缓存计入全部音频，无法按书定位。系统直接朗读没有音频文件缓存。',
          style: TextStyle(color: palette.muted, fontSize: 12, height: 1.5),
        ),
      ],
    );
  }
}

class _TaskLogPanel extends StatelessWidget {
  const _TaskLogPanel(this.tts);
  final SystemTtsPlayback tts;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: tts.taskLog,
    builder: (context, _) {
      final palette = HomePalette.of(context);
      final events = tts.taskLog.forBook(tts.book.bookId);
      return Column(
        key: const ValueKey('read-aloud-task-log'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '最近 ${events.length} 条阶段记录，仅保存在本次应用运行中。',
            style: TextStyle(color: palette.muted, fontSize: 12),
          ),
          const SizedBox(height: 6),
          Text(
            '不含正文、请求地址、密钥和原始异常。',
            style: TextStyle(color: palette.muted, fontSize: 12),
          ),
          TextButton(
            key: const ValueKey('read-aloud-task-log-clear'),
            onPressed: events.isEmpty
                ? null
                : () => tts.taskLog.clear(tts.book.bookId),
            child: const Text('清空本书日志'),
          ),
          if (events.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: Text('暂无朗读任务记录')),
            ),
          for (final event in events)
            ListTile(
              dense: true,
              leading: Icon(
                event.stage == ReadAloudTaskStage.failed
                    ? Icons.error_outline
                    : event.stage.terminal
                    ? Icons.check_circle_outline
                    : Icons.hourglass_top,
              ),
              title: Text(event.stage.label),
              subtitle: Text(
                '目录第 ${event.chapter + 1} 项 · '
                '${event.prefetch ? '预取' : '当前播放'} · 任务 ${event.id}',
              ),
              trailing: Text(
                '${event.elapsedMs} ms',
                style: TextStyle(color: palette.muted, fontSize: 11),
              ),
            ),
        ],
      );
    },
  );
}
