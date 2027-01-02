import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/read_aloud_music.dart';
import '../services/read_aloud_music_import.dart';
import '../services/read_aloud_music_sources.dart';
import 'read_aloud_surface.dart';

class ReadAloudMusicImportPage extends StatefulWidget {
  const ReadAloudMusicImportPage({
    super.key,
    required this.library,
    required this.owner,
    this.controller,
  });
  final ReadAloudMusicLibrary library;
  final String owner;
  final ReadAloudMusicImport? controller;
  @override
  State<ReadAloudMusicImportPage> createState() =>
      _ReadAloudMusicImportPageState();
}

class _ReadAloudMusicImportPageState extends State<ReadAloudMusicImportPage>
    with WidgetsBindingObserver {
  late final controller =
      widget.controller ?? ReadAloudMusicImport(widget.library);
  final page = 'music-directory-${DateTime.now().microsecondsSinceEpoch}';
  bool _picking = false, _visible = false;
  String? _message;
  Timer? _timer;
  ReadAloudMusicProgress? _preview;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visibility();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _visibility();

  void _visibility() {
    final next =
        (WidgetsBinding.instance.lifecycleState == null ||
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed) &&
        ModalRoute.of(context)?.isCurrent != false;
    if (next == _visible) return;
    _visible = next;
    if (!next) {
      _timer?.cancel();
      _preview = null;
    }
    unawaited(
      ReadAloudMusicControl.visible(
        widget.owner,
        page,
        next,
      ).catchError((Object _) {}),
    );
  }

  Future<void> _chooseDirectory() async {
    if (_picking || controller.adding) return;
    if (controller.selected.isNotEmpty) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => ReadAloudDialog(
          scrollable: true,
          title: const Text('更换音乐目录？'),
          content: const Text('更换根目录会清空当前选择，已加入曲库的音乐会保留。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('继续'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
    }
    setState(() => _picking = true);
    try {
      final selected = await controller.sources.pickDirectory();
      if (selected != null && mounted) {
        unawaited(controller.scan(selected.uri, selected.name));
      }
    } catch (_) {
      if (mounted) setState(() => _message = '目录选择未完成，请重试。');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _previewCandidate(ReadAloudMusicCandidate row) async {
    try {
      await ReadAloudMusicControl.previewCandidate(widget.owner, page, row);
      await _poll();
    } catch (_) {
      if (mounted) setState(() => _message = '试听失败，请检查音频文件或重新授权。');
    }
  }

  Future<void> _poll() async {
    _timer?.cancel();
    if (!mounted || !_visible) return;
    final progress = await ReadAloudMusicProgress.read(owner: widget.owner);
    if (!mounted || !_visible) return;
    setState(() {
      _preview = progress.preview;
      _message = progress.previewError;
    });
    if (_preview?.playing == true || _preview?.loading == true) {
      _timer = Timer(
        const Duration(milliseconds: 250),
        () => unawaited(_poll().catchError((Object _) {})),
      );
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(
      ReadAloudMusicControl.visible(
        widget.owner,
        page,
        false,
      ).catchError((Object _) {}),
    );
    if (widget.controller == null) controller.dispose();
    super.dispose();
  }

  String _duration(int? milliseconds) => milliseconds == null
      ? '时长未知'
      : '${milliseconds ~/ 60000}:${((milliseconds ~/ 1000) % 60).toString().padLeft(2, '0')}';
  String _size(int? value) => value == null
      ? '大小未知'
      : value >= 1024 * 1024
      ? '${(value / (1024 * 1024)).toStringAsFixed(1)} MB'
      : '${(value / 1024).toStringAsFixed(1)} KB';
  String _sortLabel(ReadAloudMusicSort value) => switch (value) {
    ReadAloudMusicSort.name => '歌曲名称',
    ReadAloudMusicSort.artist => '歌手',
    ReadAloudMusicSort.duration => '时长',
    ReadAloudMusicSort.size => '大小',
    ReadAloudMusicSort.modified => '修改时间',
  };

  Widget _directoryNavigation() => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => controller.root == null
        ? const SizedBox.shrink()
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: const ValueKey('read-aloud-music-directory-up'),
                tooltip: '上一级目录',
                onPressed:
                    controller.adding || controller.parentDirectory == null
                    ? null
                    : () => controller.navigateTo(controller.parentDirectory!),
                icon: const Icon(LucideIcons.arrow_up, size: 20),
              ),
              IconButton(
                key: const ValueKey('read-aloud-music-directory-root'),
                tooltip: '返回根目录',
                onPressed:
                    controller.adding ||
                        controller.currentDirectory == controller.root
                    ? null
                    : () => controller.navigateTo(controller.root!),
                icon: const Icon(LucideIcons.house, size: 20),
              ),
            ],
          ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('添加本地音乐', maxLines: 1, overflow: TextOverflow.ellipsis),
      actions: [_directoryNavigation()],
    ),
    body: SafeArea(
      child: AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          final rows = controller.visible;
          final directories = controller.visibleDirectories;
          final preview = controller.candidates[_preview?.trackId];
          return PopScope<void>(
            canPop: controller.adding || controller.parentDirectory == null,
            onPopInvokedWithResult: (didPop, _) {
              final parent = controller.parentDirectory;
              if (!didPop && parent != null) controller.navigateTo(parent);
            },
            child: LayoutBuilder(
              builder: (context, bounds) {
                // Keep the primary action anchored above the keyboard. Extra
                // footer details scroll instead of taking the file viewport.
                final footerHeight = math.min(
                  bounds.maxHeight * .75,
                  math.max(64.0, bounds.maxHeight * .45),
                );
                return Column(
                  children: [
                    Expanded(
                      child: CustomScrollView(
                        key: const ValueKey('read-aloud-music-directory-list'),
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        slivers: [
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  OutlinedButton.icon(
                                    key: const ValueKey(
                                      'read-aloud-music-directory',
                                    ),
                                    onPressed: _picking || controller.adding
                                        ? null
                                        : _chooseDirectory,
                                    icon: const Icon(
                                      LucideIcons.folder_open,
                                      size: 20,
                                    ),
                                    label: Text(
                                      controller.rootName ?? '选择音乐目录',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (controller.root != null)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 8,
                                      ),
                                      child: Text(
                                        controller.currentPath.join(' / '),
                                        key: const ValueKey(
                                          'read-aloud-music-directory-path',
                                        ),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ),
                                  TextField(
                                    key: const ValueKey(
                                      'read-aloud-music-directory-search',
                                    ),
                                    onChanged: (value) =>
                                        controller.updateView(query: value),
                                    decoration: const InputDecoration(
                                      hintText: '搜索歌曲、歌手或文件名',
                                      prefixIcon: Icon(
                                        LucideIcons.search,
                                        size: 20,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Wrap(
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    spacing: 4,
                                    children: [
                                      SizedBox(
                                        width: 186,
                                        child: ReadAloudSegments<bool>(
                                          value:
                                              controller.includeSubdirectories,
                                          items: const {
                                            false: '当前目录',
                                            true: '含子目录',
                                          },
                                          keyFor: (recursive) => ValueKey(
                                            recursive
                                                ? 'read-aloud-music-directory-recursive'
                                                : 'read-aloud-music-directory-current',
                                          ),
                                          onChanged: controller.adding
                                              ? null
                                              : (value) =>
                                                    controller.updateView(
                                                      includeSubdirectories:
                                                          value,
                                                    ),
                                        ),
                                      ),
                                      PopupMenuButton<ReadAloudMusicSort>(
                                        tooltip: '排序',
                                        icon: const Icon(
                                          LucideIcons.arrow_up_down,
                                          size: 20,
                                        ),
                                        onSelected: (value) =>
                                            controller.updateView(sort: value),
                                        itemBuilder: (_) => [
                                          for (final sort
                                              in ReadAloudMusicSort.values)
                                            CheckedPopupMenuItem(
                                              value: sort,
                                              checked: controller.sort == sort,
                                              child: Text(_sortLabel(sort)),
                                            ),
                                        ],
                                      ),
                                      PopupMenuButton<String>(
                                        tooltip: '筛选',
                                        icon: const Icon(
                                          LucideIcons.list_filter,
                                          size: 20,
                                        ),
                                        onSelected: (value) {
                                          if (value == 'hidden') {
                                            controller.updateView(
                                              includeHidden:
                                                  !controller.includeHidden,
                                            );
                                          }
                                          if (value == 'recordings') {
                                            controller.updateView(
                                              includeRecordings:
                                                  !controller.includeRecordings,
                                            );
                                          }
                                          if (value == 'short') {
                                            controller.updateView(
                                              minimumSeconds:
                                                  controller.minimumSeconds == 0
                                                  ? 30
                                                  : 0,
                                            );
                                          }
                                        },
                                        itemBuilder: (_) => [
                                          CheckedPopupMenuItem(
                                            value: 'hidden',
                                            checked: controller.includeHidden,
                                            child: const Text('显示隐藏文件'),
                                          ),
                                          CheckedPopupMenuItem(
                                            value: 'recordings',
                                            checked:
                                                controller.includeRecordings,
                                            child: const Text('包含录音'),
                                          ),
                                          CheckedPopupMenuItem(
                                            value: 'short',
                                            checked:
                                                controller.minimumSeconds > 0,
                                            child: const Text('仅显示至少 30 秒'),
                                          ),
                                        ],
                                      ),
                                      if (controller.root != null)
                                        IconButton(
                                          tooltip: controller.scanning
                                              ? '停止扫描'
                                              : '重新扫描',
                                          onPressed: controller.adding
                                              ? null
                                              : () => controller.scanning
                                                    ? controller.stopScan()
                                                    : controller.scan(
                                                        controller.root!,
                                                        controller.rootName!,
                                                      ),
                                          icon: Icon(
                                            controller.scanning
                                                ? Icons.stop
                                                : Icons.refresh,
                                          ),
                                        ),
                                      Text(
                                        '${rows.length} 项  已检查 ${controller.checked}/${controller.scanned}',
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ],
                                  ),
                                  if (controller.scanning)
                                    const LinearProgressIndicator(),
                                  if (controller.error != null)
                                    Text(controller.error!),
                                  if (_message != null) Text(_message!),
                                ],
                              ),
                            ),
                          ),
                          if (rows.isEmpty && directories.isEmpty)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Text(
                                    controller.root == null
                                        ? '选择目录后扫描其中及子目录中的音频，原文件会保留。'
                                        : controller.scanning
                                        ? '正在检查音频编码和文件信息。'
                                        : '没有匹配的音频。',
                                  ),
                                ),
                              ),
                            )
                          else
                            SliverList.builder(
                              itemCount: directories.length + rows.length,
                              itemBuilder: (context, index) {
                                if (index < directories.length) {
                                  final directory = directories[index];
                                  return ListTile(
                                    key: ValueKey(
                                      'read-aloud-music-folder-${directory.uri}',
                                    ),
                                    leading: const Icon(
                                      LucideIcons.folder,
                                      size: 20,
                                    ),
                                    title: Text(
                                      directory.name,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    trailing: const Icon(
                                      LucideIcons.chevron_right,
                                      size: 20,
                                    ),
                                    onTap: controller.adding
                                        ? null
                                        : () => controller.navigateTo(
                                            directory.uri,
                                          ),
                                  );
                                }
                                final row = rows[index - directories.length],
                                    exists = controller.alreadyAdded(
                                      rows[index - directories.length],
                                    );
                                return ListTile(
                                  key: ValueKey(
                                    'read-aloud-music-candidate-${row.uri}',
                                  ),
                                  leading: Checkbox(
                                    semanticLabel: row.title,
                                    value:
                                        exists ||
                                        controller.selected.contains(row.uri),
                                    onChanged:
                                        controller.adding ||
                                            !controller.selectable(row)
                                        ? null
                                        : (_) => controller.toggle(row.uri),
                                  ),
                                  title: Text(
                                    row.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    [
                                      if (row.artist.isNotEmpty) row.artist,
                                      if (row.relativePath.length > 1)
                                        row.relativePath
                                            .take(row.relativePath.length - 1)
                                            .join(' / '),
                                      '${_duration(row.durationMs)} · ${_size(row.size)}',
                                      if (exists) '已添加',
                                      if (!row.supported) row.reason ?? '无法解码',
                                      if (controller.failed.containsKey(
                                        row.uri,
                                      ))
                                        '添加失败，可重试',
                                    ].join('\n'),
                                  ),
                                  trailing: IconButton(
                                    tooltip: '试听',
                                    onPressed:
                                        !row.supported || controller.adding
                                        ? null
                                        : () => _previewCandidate(row),
                                    icon: Icon(
                                      _preview?.trackId == row.uri &&
                                              _preview?.playing == true
                                          ? Icons.pause
                                          : Icons.play_arrow,
                                    ),
                                  ),
                                  onTap:
                                      controller.adding ||
                                          !controller.selectable(row)
                                      ? null
                                      : () => controller.toggle(row.uri),
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: footerHeight),
                      child: SingleChildScrollView(
                        key: const ValueKey(
                          'read-aloud-music-directory-footer',
                        ),
                        primary: false,
                        reverse: true,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (preview != null)
                              ListTile(
                                dense: true,
                                title: Text(
                                  '试听 ${preview.title}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: IconButton(
                                  tooltip: '关闭试听',
                                  onPressed: () async {
                                    await ReadAloudMusicControl.stopPreview(
                                      widget.owner,
                                    );
                                    await _poll();
                                  },
                                  icon: const Icon(LucideIcons.x, size: 20),
                                ),
                              ),
                            if (controller.adding || controller.total > 0)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (controller.adding)
                                      LinearProgressIndicator(
                                        value: controller.total == 0
                                            ? 0
                                            : (controller.total -
                                                      controller.unprocessed) /
                                                  controller.total,
                                      ),
                                    if (controller.currentName != null)
                                      Text(
                                        controller.currentName!,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    Text(
                                      '新增 ${controller.added} · 重复 ${controller.duplicates} · 失败 ${controller.failed.length} · 未处理 ${controller.unprocessed}',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 2,
                              ),
                              child: Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    '已选 ${controller.selected.length}',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  IconButton(
                                    tooltip: '全选当前结果',
                                    onPressed: controller.adding
                                        ? null
                                        : () => controller.selectVisible(),
                                    icon: const Icon(Icons.select_all),
                                  ),
                                  IconButton(
                                    tooltip: '反选当前结果',
                                    onPressed: controller.adding
                                        ? null
                                        : () => controller.selectVisible(
                                            invert: true,
                                          ),
                                    icon: const Icon(Icons.flip),
                                  ),
                                  FilledButton(
                                    key: const ValueKey(
                                      'read-aloud-music-directory-add',
                                    ),
                                    onPressed: controller.adding
                                        ? controller.stopAdding
                                        : controller.selected.isEmpty
                                        ? null
                                        : controller.addSelected,
                                    child: Text(
                                      controller.adding
                                          ? '停止添加'
                                          : controller.failed.isNotEmpty
                                          ? '重试所选'
                                          : '添加所选',
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          );
        },
      ),
    ),
  );
}
