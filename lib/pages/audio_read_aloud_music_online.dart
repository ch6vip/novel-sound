import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/music/music_models.dart';
import '../services/music/music_online_controller.dart';
import '../services/music/music_phone_protocol.dart';
import '../services/narration_mix.dart';
import '../services/read_aloud_music.dart';
import '../widgets/home/home_design.dart';
import 'music_security_verification.dart';
import 'read_aloud_surface.dart';

Future<bool?> showReadAloudMusicLoginDialog(
  BuildContext context,
  MusicOnlineController controller,
) => showDialog<bool>(
  context: context,
  builder: (_) => ReadAloudMusicLoginDialog(controller: controller),
);

Future<bool?> showReadAloudMusicAccountDialog(
  BuildContext context,
  MusicOnlineController controller,
) => showDialog<bool>(
  context: context,
  builder: (_) => ReadAloudMusicAccountDialog(controller: controller),
);

String _musicTime(int? milliseconds) {
  final value = Duration(milliseconds: milliseconds ?? 0);
  if (value <= Duration.zero) return '--:--';
  return '${value.inMinutes}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';
}

String _playlistKind(MusicPlaylist playlist) => switch (playlist.kind) {
  MusicPlaylistKind.system => '系统歌单',
  MusicPlaylistKind.owned => '我创建的',
  MusicPlaylistKind.collected => '我收藏的',
  MusicPlaylistKind.unknown => '其他歌单',
};

Widget _cover(
  BuildContext context,
  String url, {
  double size = 48,
  IconData icon = LucideIcons.disc_3,
  bool round = false,
}) {
  final scheme = Theme.of(context).colorScheme;
  final placeholder = ColoredBox(
    color: scheme.surfaceContainerHighest,
    child: Center(
      child: Icon(icon, size: size * .46, color: scheme.onSurfaceVariant),
    ),
  );
  return ClipRRect(
    borderRadius: BorderRadius.circular(round ? size / 2 : 12),
    child: SizedBox.square(
      dimension: size,
      child: url.isEmpty
          ? placeholder
          : Image.network(
              url,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => placeholder,
            ),
    ),
  );
}

Widget _musicLoading(BuildContext context, {double size = 20}) {
  if (ReadAloudSurfaceStyle.maybeOf(context)?.eink == true ||
      HomePalette.of(context).eink ||
      MediaQuery.disableAnimationsOf(context)) {
    return Icon(
      LucideIcons.loader_circle,
      size: size,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
  }
  return SizedBox.square(
    dimension: size,
    child: const CircularProgressIndicator(strokeWidth: 2),
  );
}

Widget _musicNotice(
  BuildContext context,
  String message, {
  IconData icon = LucideIcons.headphones,
  bool loading = false,
  Widget? action,
}) {
  final theme = Theme.of(context);
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 28),
    child: Column(
      children: [
        if (loading)
          _musicLoading(context, size: 26)
        else
          Icon(icon, size: 28, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Text(
          message,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            height: 1.5,
          ),
        ),
        if (action != null) ...[const SizedBox(height: 16), action],
      ],
    ),
  );
}

Widget _musicDialogTitle(
  BuildContext context,
  String title, {
  IconData icon = LucideIcons.disc_3,
  VoidCallback? onClose,
}) => Row(
  children: [
    Icon(icon, size: 22, color: Theme.of(context).colorScheme.onSurfaceVariant),
    const SizedBox(width: 12),
    Expanded(child: Text(title)),
    if (onClose != null)
      IconButton(
        tooltip: '关闭',
        onPressed: onClose,
        icon: const Icon(LucideIcons.x, size: 20),
      ),
  ],
);

Widget _musicMenuLabel(IconData icon, String label) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    Icon(icon, size: 18),
    const SizedBox(width: 12),
    Flexible(child: Text(label)),
  ],
);

/// Compact online search / playlist browser embedded in the background music
/// panel. All network operations live in [MusicOnlineController].
class ReadAloudOnlinePanel extends StatefulWidget {
  const ReadAloudOnlinePanel({
    super.key,
    required this.controller,
    required this.progress,
    required this.enabled,
    required this.onPreview,
    required this.onQueue,
    this.onQueueBatch,
    required this.onAddToPlaylist,
    required this.onLogin,
    required this.onAccount,
  });

  final MusicOnlineController controller;
  final ValueListenable<ReadAloudMusicProgress> progress;
  final bool enabled;
  final Future<void> Function(LocalNarrationTrack track) onPreview;
  final Future<void> Function(MusicTrack track, bool choose) onQueue;
  final Future<bool> Function(List<MusicTrack> tracks)? onQueueBatch;
  final Future<void> Function(MusicTrack track) onAddToPlaylist;
  final Future<void> Function() onLogin;
  final Future<void> Function() onAccount;

  @override
  State<ReadAloudOnlinePanel> createState() => _ReadAloudOnlinePanelState();
}

class _ReadAloudOnlinePanelState extends State<ReadAloudOnlinePanel> {
  final _search = TextEditingController();
  String _lastQuery = '';
  final _selected = <String>{};
  bool _selecting = false, _saving = false;
  String? _selectionSource;

  String get _sourceKey =>
      controller.activePlaylist?.key ??
      (controller.showPlaylists ? 'playlists' : 'query:${controller.query}');

  void _resetSelection() {
    _selected.clear();
    _selectionSource = null;
    _selecting = false;
  }

  void _toggleTrack(MusicTrack track) {
    if (_saving) return;
    setState(() {
      _selectionSource = _sourceKey;
      _selecting = true;
      if (!_selected.remove(track.key)) _selected.add(track.key);
    });
  }

  Future<void> _queueSelection(List<MusicTrack> rows) async {
    final save = widget.onQueueBatch;
    if (save == null || _saving || !widget.enabled) return;
    final origin = controller;
    final source = _sourceKey;
    final selection = rows.where((t) => _selected.contains(t.key)).toList();
    if (selection.isEmpty) return;
    setState(() => _saving = true);
    try {
      if (await save(selection) &&
          mounted &&
          controller == origin &&
          _sourceKey == source) {
        setState(_resetSelection);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _selectionBar(List<MusicTrack> rows) {
    if (widget.onQueueBatch == null || rows.isEmpty) {
      return const SizedBox.shrink();
    }
    final enabled = widget.enabled && !_saving;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton(
          key: const ValueKey('read-aloud-online-select'),
          onPressed: !enabled
              ? null
              : () => setState(() {
                  if (_selecting) {
                    _resetSelection();
                  } else {
                    _selecting = true;
                    _selectionSource = _sourceKey;
                  }
                }),
          child: Text(_selecting ? '取消选择' : '批量选择'),
        ),
        if (_selecting) ...[
          TextButton(
            onPressed: !enabled
                ? null
                : () =>
                      setState(() => _selected.addAll(rows.map((t) => t.key))),
            child: const Text('全选已加载'),
          ),
          TextButton(
            onPressed: !enabled
                ? null
                : () => setState(() {
                    for (final key in rows.map((t) => t.key).toSet()) {
                      if (!_selected.remove(key)) _selected.add(key);
                    }
                  }),
            child: const Text('反选'),
          ),
          FilledButton(
            key: const ValueKey('read-aloud-online-add-selected'),
            onPressed: !enabled || _selected.isEmpty
                ? null
                : () => _queueSelection(rows),
            child: Text('加入队列（${_selected.length}）'),
          ),
        ],
      ],
    );
  }

  MusicOnlineController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _search.text = controller.query;
    _lastQuery = controller.query;
    controller.addListener(_controllerChanged);
  }

  @override
  void didUpdateWidget(covariant ReadAloudOnlinePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _resetSelection();
      oldWidget.controller.removeListener(_controllerChanged);
      widget.controller.addListener(_controllerChanged);
      _search.text = widget.controller.query;
      _lastQuery = widget.controller.query;
    }
  }

  void _controllerChanged() {
    if (_selectionSource != _sourceKey ||
        controller.searching && controller.results.isEmpty) {
      _resetSelection();
    } else if (_selecting) {
      final rows = controller.activePlaylist == null
          ? controller.results
          : controller.playlistTracks;
      _selected.retainAll(rows.map((t) => t.key));
    }
    if (controller.query != _lastQuery) {
      _lastQuery = controller.query;
      if (_search.text != controller.query) _search.text = controller.query;
    }
  }

  @override
  void dispose() {
    controller.removeListener(_controllerChanged);
    _search.dispose();
    super.dispose();
  }

  Future<void> _submitSearch() async {
    final value = _search.text.trim();
    if (value.isEmpty) return;
    setState(_resetSelection);
    _showSearch();
    if (RegExp(r'https?://', caseSensitive: false).hasMatch(value)) {
      _search.clear();
    }
    await controller.searchTracks(value);
  }

  void _showSearch() {
    if (controller.activePlaylist != null) controller.closePlaylist();
    controller.setShowPlaylists(false);
  }

  Future<void> _togglePlaylists() async {
    if (controller.showPlaylists) {
      _showSearch();
      return;
    }
    controller.setShowPlaylists(true);
    if (controller.loggedIn && controller.playlists.isEmpty) {
      await controller.loadPlaylists();
    }
  }

  Future<void> _createPlaylist() async {
    final title = TextEditingController();
    final created = await showDialog<String>(
      context: context,
      builder: (context) => ReadAloudDialog(
        title: _musicDialogTitle(context, '新建歌单', icon: LucideIcons.list_plus),
        content: TextField(
          key: const ValueKey('music-playlist-title'),
          controller: title,
          maxLength: 40,
          autofocus: true,
          decoration: const InputDecoration(labelText: '歌单名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, title.text),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    title.dispose();
    if (created == null || !mounted) return;
    await controller.createPlaylist(created);
  }

  Future<void> _editPlaylist(MusicPlaylist playlist) async {
    final title = TextEditingController(text: playlist.title);
    final description = TextEditingController(text: playlist.description);
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => ReadAloudDialog(
        title: _musicDialogTitle(context, '编辑歌单', icon: LucideIcons.pencil),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('music-playlist-edit-title'),
              controller: title,
              maxLength: 40,
              decoration: const InputDecoration(labelText: '歌单名称'),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('music-playlist-edit-description'),
              controller: description,
              maxLength: 1000,
              maxLines: 3,
              decoration: const InputDecoration(labelText: '简介'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (saved == true && mounted) {
      await controller.editPlaylist(playlist, title.text, description.text);
    }
    title.dispose();
    description.dispose();
  }

  Future<void> _confirmRemovePlaylist(MusicPlaylist playlist) async {
    final unsubscribe =
        playlist.collected && controller.provider.supportsPlaylistUnsubscribe;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ReadAloudDialog(
        title: _musicDialogTitle(
          context,
          unsubscribe ? '取消收藏歌单？' : '删除歌单？',
          icon: unsubscribe ? LucideIcons.bookmark_minus : LucideIcons.trash,
        ),
        content: Text('「${playlist.title}」· ${playlist.trackCount} 首'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: Text(unsubscribe ? '取消收藏' : '删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (unsubscribe) {
      await controller.unsubscribePlaylist(playlist);
    } else {
      await controller.deletePlaylist(playlist);
    }
  }

  Future<void> _confirmRemoveTrack(
    MusicPlaylist playlist,
    MusicTrack track,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ReadAloudDialog(
        title: _musicDialogTitle(context, '从歌单移除歌曲？', icon: LucideIcons.list_x),
        content: Text('「${track.title}」将从「${playlist.title}」移除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await controller.removeFromPlaylist(playlist, [track]);
  }

  Widget _previewButton(MusicTrack track) {
    return ValueListenableBuilder<ReadAloudMusicProgress>(
      valueListenable: widget.progress,
      builder: (context, progress, _) {
        final queue = LocalNarrationTrack.fromMusicTrack(track);
        final preview = progress.preview;
        final same = preview?.trackId == queue.nativeTrackId;
        final playing = same && preview?.playing == true;
        final loading = same && preview?.loading == true;
        return IconButton(
          key: ValueKey('read-aloud-online-preview-${track.key}'),
          tooltip: playing
              ? '暂停试听'
              : loading
              ? '停止试听'
              : '试听',
          onPressed: !widget.enabled ? null : () => widget.onPreview(queue),
          icon: Icon(
            playing
                ? LucideIcons.pause
                : loading
                ? LucideIcons.square
                : LucideIcons.play,
            size: 20,
            color: playing && widget.enabled
                ? Theme.of(context).colorScheme.primary
                : null,
          ),
        );
      },
    );
  }

  Widget _trackTile(
    MusicTrack track, {
    MusicPlaylist? playlist,
    required bool allowRemove,
  }) {
    final actions = <PopupMenuEntry<String>>[
      PopupMenuItem(
        value: 'select',
        child: _musicMenuLabel(LucideIcons.headphones, '选为配乐'),
      ),
      PopupMenuItem(
        value: 'queue',
        child: _musicMenuLabel(LucideIcons.list_plus, '加入队列'),
      ),
      if (playlist == null)
        PopupMenuItem(
          value: 'playlist',
          child: _musicMenuLabel(LucideIcons.list_music, '加入歌单'),
        ),
      if (allowRemove)
        PopupMenuItem(
          value: 'remove',
          child: _musicMenuLabel(LucideIcons.list_x, '从歌单移除'),
        ),
    ];
    Future<void> handle(String action) async {
      switch (action) {
        case 'select':
          await widget.onQueue(track, true);
        case 'queue':
          await widget.onQueue(track, false);
        case 'playlist':
          await widget.onAddToPlaylist(track);
        case 'remove':
          if (playlist != null) await _confirmRemoveTrack(playlist, track);
      }
    }

    final theme = Theme.of(context);
    Widget controls() => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _previewButton(track),
        PopupMenuButton<String>(
          key: ValueKey('read-aloud-online-menu-${track.key}'),
          tooltip: '歌曲操作',
          enabled: widget.enabled,
          icon: const Icon(LucideIcons.ellipsis, size: 20),
          onSelected: (action) => unawaited(handle(action)),
          itemBuilder: (_) => actions,
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth < 320 ||
            MediaQuery.textScalerOf(context).scale(14) > 20;
        return InkWell(
          key: ValueKey('read-aloud-online-track-${track.key}'),
          onLongPress: widget.enabled && widget.onQueueBatch != null
              ? () => _toggleTrack(track)
              : null,
          onTap: !widget.enabled
              ? null
              : _selecting
              ? () => _toggleTrack(track)
              : () => widget.onQueue(track, false),
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              crossAxisAlignment: stacked
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                if (_selecting)
                  Checkbox(
                    value: _selected.contains(track.key),
                    semanticLabel: track.title,
                    onChanged: !widget.enabled || _saving
                        ? null
                        : (_) => _toggleTrack(track),
                  )
                else
                  _cover(context, track.coverUrl),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          if (track.artist.isNotEmpty) track.artist,
                          if (track.album.isNotEmpty) track.album,
                          _musicTime(track.durationMs),
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.45,
                        ),
                      ),
                      if (track.isVip == true)
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Text(
                            'VIP',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: theme.colorScheme.onSurfaceVariant,
                              letterSpacing: .8,
                            ),
                          ),
                        ),
                      if (stacked && !_selecting) controls(),
                    ],
                  ),
                ),
                if (!stacked && !_selecting) ...[
                  const SizedBox(width: 4),
                  controls(),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _searchView() {
    if (controller.searching && controller.results.isEmpty) {
      return _musicNotice(context, '正在搜索…', loading: true);
    }
    if (!controller.searched) {
      return _musicNotice(
        context,
        '搜索歌曲并试听、加入队列或添加到歌单。',
        icon: LucideIcons.disc_3,
      );
    }
    if (controller.results.isEmpty) {
      return _musicNotice(context, '没有找到匹配的歌曲。', icon: LucideIcons.search);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _selectionBar(controller.results),
        for (final track in controller.results)
          _trackTile(track, allowRemove: false),
        if (controller.resultsNext != null)
          TextButton(
            key: const ValueKey('read-aloud-online-load-more'),
            onPressed: controller.searching
                ? null
                : () => controller.loadMoreSearch(),
            child: Text(controller.searching ? '加载中…' : '加载更多'),
          ),
      ],
    );
  }

  Widget _playlistsView() {
    if (!controller.loggedIn) {
      return _musicNotice(
        context,
        '登录后可查看平台歌单。',
        icon: LucideIcons.list_music,
        action: FilledButton.icon(
          key: const ValueKey('read-aloud-online-login-cta'),
          onPressed: widget.enabled ? widget.onLogin : null,
          icon: const Icon(LucideIcons.user_round, size: 18),
          label: const Text('登录'),
        ),
      );
    }
    if (controller.loadingPlaylists && controller.playlists.isEmpty) {
      return _musicNotice(context, '正在加载歌单…', icon: LucideIcons.loader_circle);
    }
    if (controller.playlists.isEmpty) {
      return _musicNotice(context, '暂无歌单。', icon: LucideIcons.list_music);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final playlist in controller.playlists)
          ListTile(
            key: ValueKey('read-aloud-playlist-${playlist.key}'),
            contentPadding: EdgeInsets.zero,
            minVerticalPadding: 12,
            horizontalTitleGap: 12,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            leading: _cover(
              context,
              playlist.coverUrl,
              icon: LucideIcons.list_music,
            ),
            title: Text(
              playlist.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              '${playlist.trackCount} 首 · ${_playlistKind(playlist)}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            onTap: () => controller.openPlaylist(playlist),
            trailing: PopupMenuButton<String>(
              key: ValueKey('read-aloud-playlist-menu-${playlist.key}'),
              tooltip: '歌单操作',
              enabled: !controller.busy,
              icon: const Icon(LucideIcons.ellipsis, size: 20),
              onSelected: (action) {
                if (action == 'edit') unawaited(_editPlaylist(playlist));
                if (action == 'delete') {
                  unawaited(_confirmRemovePlaylist(playlist));
                }
              },
              itemBuilder: (_) => [
                if (playlist.editable &&
                    controller.provider.supportsPlaylistEditing)
                  const PopupMenuItem(value: 'edit', child: Text('编辑歌单')),
                if (playlist.editable)
                  const PopupMenuItem(value: 'delete', child: Text('删除歌单')),
                if (playlist.collected &&
                    controller.provider.supportsPlaylistUnsubscribe)
                  const PopupMenuItem(value: 'delete', child: Text('取消收藏')),
              ],
            ),
          ),
        if (controller.playlistsNext != null)
          TextButton(
            key: const ValueKey('read-aloud-playlists-more'),
            onPressed: controller.loadingPlaylists
                ? null
                : () => controller.loadPlaylists(more: true),
            child: Text(controller.loadingPlaylists ? '加载中…' : '加载更多歌单'),
          ),
      ],
    );
  }

  Widget _playlistDetail(MusicPlaylist playlist) {
    final theme = Theme.of(context);
    final editable =
        playlist.editable && controller.provider.supportsPlaylistEditing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              key: const ValueKey('read-aloud-playlist-back'),
              tooltip: '返回歌单列表',
              onPressed: controller.closePlaylist,
              icon: const Icon(LucideIcons.arrow_left, size: 20),
            ),
            Expanded(
              child: Text(
                '歌单详情',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (playlist.editable ||
                playlist.collected &&
                    controller.provider.supportsPlaylistUnsubscribe)
              PopupMenuButton<String>(
                key: const ValueKey('read-aloud-playlist-detail-menu'),
                tooltip: '歌单操作',
                enabled: !controller.busy,
                icon: const Icon(LucideIcons.ellipsis, size: 20),
                onSelected: (action) {
                  if (action == 'edit') unawaited(_editPlaylist(playlist));
                  if (action == 'delete') {
                    unawaited(_confirmRemovePlaylist(playlist));
                  }
                },
                itemBuilder: (_) => [
                  if (editable)
                    const PopupMenuItem(value: 'edit', child: Text('编辑歌单')),
                  if (playlist.editable)
                    const PopupMenuItem(value: 'delete', child: Text('删除歌单')),
                  if (playlist.collected &&
                      controller.provider.supportsPlaylistUnsubscribe)
                    const PopupMenuItem(value: 'delete', child: Text('取消收藏')),
                ],
              ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _cover(
              context,
              playlist.coverUrl,
              size: 64,
              icon: LucideIcons.list_music,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    playlist.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    playlist.shared
                        ? '已加载 ${controller.playlistTracks.length} 首 · 只读'
                        : '${playlist.trackCount} 首 · ${_playlistKind(playlist)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (playlist.description.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              playlist.description,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ),
        const SizedBox(height: 12),
        if (controller.loadingTracks && controller.playlistTracks.isEmpty)
          _musicNotice(context, '正在加载歌曲…', icon: LucideIcons.loader_circle)
        else if (controller.playlistTracks.isEmpty)
          _musicNotice(context, '歌单里还没有歌曲。', icon: LucideIcons.list_music),
        _selectionBar(controller.playlistTracks),
        for (final track in controller.playlistTracks)
          _trackTile(track, playlist: playlist, allowRemove: editable),
        if (controller.playlistNext != null)
          TextButton(
            key: const ValueKey('read-aloud-playlist-tracks-more'),
            onPressed: controller.loadingTracks
                ? null
                : () => controller.loadMorePlaylistTracks(),
            child: Text(controller.loadingTracks ? '加载中…' : '加载更多歌曲'),
          ),
      ],
    );
  }

  Widget _accountHeader(MusicAccountProfile? profile, String accountLabel) {
    final theme = Theme.of(context);
    final identity = Row(
      children: [
        _cover(
          context,
          profile?.avatarUrl ?? '',
          size: 40,
          round: true,
          icon: LucideIcons.user_round,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                controller.platform.label,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                accountLabel,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    final actions = Wrap(
      spacing: 4,
      runSpacing: 4,
      alignment: WrapAlignment.end,
      children: [
        TextButton.icon(
          key: ValueKey('read-aloud-online-auth-${controller.platform.name}'),
          onPressed: !widget.enabled || controller.busy
              ? null
              : (controller.loggedIn ? widget.onAccount : widget.onLogin),
          icon: const Icon(LucideIcons.user_round, size: 16),
          label: Text(controller.loggedIn ? '账号' : '登录'),
        ),
        TextButton.icon(
          key: const ValueKey('read-aloud-online-refresh-account'),
          onPressed: !widget.enabled || controller.busy
              ? null
              : () => controller.refreshAccount(),
          icon: const Icon(LucideIcons.refresh_cw, size: 16),
          label: const Text('刷新'),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 400 ||
            MediaQuery.textScalerOf(context).scale(14) > 20) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [identity, const SizedBox(height: 6), actions],
          );
        }
        return Row(
          children: [
            Expanded(child: identity),
            actions,
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final profile = controller.profile;
        final accountLabel = controller.loggedIn
            ? (profile == null || profile.nickname.isEmpty
                  ? '已登录'
                  : '已登录：${profile.nickname}')
            : (controller.accountLoaded ? '未登录' : '正在检查登录状态');
        final active = controller.activePlaylist;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _accountHeader(profile, accountLabel),
            const SizedBox(height: 16),
            TextField(
              key: ValueKey(
                'read-aloud-online-search-${controller.platform.name}',
              ),
              controller: _search,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: '搜索歌曲或粘贴分享链接',
                suffixIcon: IconButton(
                  key: const ValueKey('read-aloud-online-search-submit'),
                  tooltip: '搜索',
                  onPressed: !widget.enabled || controller.searching
                      ? null
                      : () => unawaited(_submitSearch()),
                  icon: const Icon(LucideIcons.search, size: 20),
                ),
              ),
              onSubmitted: (_) => unawaited(_submitSearch()),
            ),
            const SizedBox(height: 16),
            ReadAloudSegments<bool>(
              value: controller.showPlaylists,
              items: const {false: '曲库', true: '歌单'},
              onChanged: (value) {
                if (value) {
                  unawaited(_togglePlaylists());
                } else {
                  _showSearch();
                }
              },
            ),
            if (controller.showPlaylists && controller.loggedIn)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  alignment: WrapAlignment.end,
                  children: [
                    TextButton.icon(
                      key: const ValueKey('read-aloud-playlist-create'),
                      onPressed: !widget.enabled || controller.busy
                          ? null
                          : () => unawaited(_createPlaylist()),
                      icon: const Icon(LucideIcons.plus, size: 16),
                      label: const Text('新建歌单'),
                    ),
                    TextButton.icon(
                      key: const ValueKey('read-aloud-playlists-refresh'),
                      onPressed: !widget.enabled || controller.loadingPlaylists
                          ? null
                          : () => unawaited(controller.loadPlaylists()),
                      icon: const Icon(LucideIcons.refresh_cw, size: 16),
                      label: const Text('刷新歌单'),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            if (controller.errorText.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      LucideIcons.circle_alert,
                      size: 18,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        controller.errorText,
                        key: const ValueKey('read-aloud-online-error'),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (active != null)
              _playlistDetail(active)
            else if (controller.showPlaylists)
              _playlistsView()
            else
              _searchView(),
          ],
        );
      },
    );
  }
}

enum _LoginMode { qr, wechat, phone }

String _loginError(Object error) =>
    error is MusicProviderException ? error.message : '操作未完成，请稍后重试';

class ReadAloudMusicLoginDialog extends StatefulWidget {
  const ReadAloudMusicLoginDialog({super.key, required this.controller});
  final MusicOnlineController controller;

  @override
  State<ReadAloudMusicLoginDialog> createState() =>
      _ReadAloudMusicLoginDialogState();
}

class _ReadAloudMusicLoginDialogState extends State<ReadAloudMusicLoginDialog> {
  _LoginMode _mode = _LoginMode.qr;
  MusicLoginChallenge? _challenge;
  MusicLoginState? _loginState;
  String _qrMessage = '';
  bool _startingQr = false;
  Timer? _pollTimer;
  bool _polling = false;
  int _generation = 0;
  final _country = TextEditingController(text: '86');
  final _phone = TextEditingController();
  final _code = TextEditingController();
  MusicPhoneLoginSession? _session;
  bool _sendingCode = false, _submitting = false, _codeSent = false;
  String _phoneMessage = '';
  String _securityUrl = '';
  bool _verifying = false;

  MusicOnlineController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(_beginQr());
  }

  @override
  void dispose() {
    _generation++;
    _pollTimer?.cancel();
    final provider = controller.provider;
    final challenge = _challenge;
    if (challenge != null) provider.cancelLogin(challenge);
    final session = _session;
    if (session != null) provider.cancelPhoneLogin(session);
    _country.dispose();
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  void _cancelCurrent() {
    _pollTimer?.cancel();
    final provider = controller.provider;
    final challenge = _challenge;
    if (challenge != null) provider.cancelLogin(challenge);
    _challenge = null;
    final session = _session;
    if (session != null) provider.cancelPhoneLogin(session);
    _session = null;
  }

  Future<void> _beginQr({bool wechat = false}) async {
    final gen = ++_generation;
    _pollTimer?.cancel();
    final provider = controller.provider;
    final oldChallenge = _challenge;
    if (oldChallenge != null) provider.cancelLogin(oldChallenge);
    final oldSession = _session;
    if (oldSession != null) provider.cancelPhoneLogin(oldSession);
    if (!mounted) return;
    setState(() {
      _challenge = null;
      _session = null;
      _loginState = null;
      _qrMessage = '';
      _startingQr = true;
      _codeSent = false;
      _phoneMessage = '';
    });
    try {
      final challenge = wechat
          ? await provider.beginWechatLogin()
          : await provider.beginLogin();
      if (!mounted || gen != _generation) {
        provider.cancelLogin(challenge);
        return;
      }
      setState(() {
        _challenge = challenge;
        _startingQr = false;
        _loginState = MusicLoginState.waitingScan;
      });
      _pollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(_pollQr(gen)),
      );
      unawaited(_pollQr(gen));
    } on MusicCancelled {
      if (mounted && gen == _generation) {
        setState(() => _startingQr = false);
      }
    } catch (error) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _startingQr = false;
        _qrMessage = _loginError(error);
      });
    }
  }

  Future<void> _pollQr(int gen) async {
    final challenge = _challenge;
    if (_polling || challenge == null || !mounted) return;
    _polling = true;
    try {
      final result = await controller.provider.pollLogin(challenge);
      if (!mounted || gen != _generation || challenge != _challenge) return;
      setState(() {
        _loginState = result.state;
        _qrMessage = result.message;
      });
      if (result.state == MusicLoginState.authenticated) {
        _pollTimer?.cancel();
        Navigator.of(context).pop(true);
      } else if (result.state == MusicLoginState.expired ||
          result.state == MusicLoginState.failed) {
        _pollTimer?.cancel();
      }
    } on MusicCancelled {
      // A replaced/cancelled flow never publishes its late result.
    } catch (error) {
      if (!mounted || gen != _generation) return;
      setState(() => _qrMessage = _loginError(error));
    } finally {
      _polling = false;
    }
  }

  void _switchMode(_LoginMode mode) {
    if (_mode == mode) return;
    _generation++;
    _cancelCurrent();
    setState(() {
      _mode = mode;
      _securityUrl = '';
      _verifying = _sendingCode = _submitting = false;
      _loginState = null;
      _qrMessage = '';
      _phoneMessage = '';
      _startingQr = false;
      _codeSent = false;
      _code.clear();
    });
    if (mode == _LoginMode.qr) unawaited(_beginQr());
    if (mode == _LoginMode.wechat) unawaited(_beginQr(wechat: true));
  }

  Future<void> _sendCode() async {
    if (_sendingCode || _submitting || _verifying) return;
    final provider = controller.provider;
    final country = _country.text.trim().replaceFirst('+', '');
    final phone = _phone.text.trim();
    setState(() {
      _phoneMessage = '';
      _sendingCode = true;
      _securityUrl = '';
      _codeSent = false;
    });
    var session = _session;
    if (session == null ||
        session.phone != phone ||
        session.countryCode != country) {
      if (session != null) provider.cancelPhoneLogin(session);
      session = MusicPhoneLoginSession(phone, country);
      _session = session;
      _codeSent = false;
    }
    try {
      final result = await provider.sendPhoneCode(session);
      if (!mounted || _session != session) return;
      setState(() {
        _codeSent = result.state == MusicPhoneCodeState.sent;
        _securityUrl =
            controller.platform == MusicPlatform.qq &&
                result.state == MusicPhoneCodeState.securityRequired
            ? MusicPhoneProtocol.safeSecurityUrl(
                result.securityUrl,
                controller.platform,
              )
            : '';
        _phoneMessage = result.message;
      });
    } on MusicCancelled {
      // Cancelled while sending.
    } catch (error) {
      if (!mounted || _session != session) return;
      setState(() {
        _codeSent = false;
        _phoneMessage = _loginError(error);
      });
    } finally {
      if (mounted && _session == session) setState(() => _sendingCode = false);
    }
  }

  Future<void> _verifySecurity() async {
    final session = _session;
    if (_verifying ||
        session == null ||
        _securityUrl.isEmpty ||
        !_phoneSessionMatchesInputs(session)) {
      return;
    }
    setState(() => _verifying = true);
    try {
      await showMusicSecurityVerification(context, _securityUrl);
      if (!mounted || session != _session) return;
      setState(() => _phoneMessage = '如已完成安全验证，请重新获取验证码');
    } catch (_) {
      if (!mounted || session != _session) return;
      setState(() => _phoneMessage = '安全验证页打开失败，请重试或切换登录方式');
    } finally {
      if (mounted && session == _session) setState(() => _verifying = false);
    }
  }

  bool _phoneSessionMatchesInputs(MusicPhoneLoginSession session) =>
      session.phone == _phone.text.trim() &&
      session.countryCode == _country.text.trim().replaceFirst('+', '');

  void _phoneInputChanged() {
    final session = _session;
    if (session == null || _phoneSessionMatchesInputs(session)) return;
    controller.provider.cancelPhoneLogin(session);
    setState(() {
      _session = null;
      _codeSent = false;
      _securityUrl = '';
      _verifying = false;
      _code.clear();
      _phoneMessage = '';
    });
  }

  Future<void> _loginPhone() async {
    if (_submitting || _sendingCode) return;
    final session = _session;
    if (session == null || !_codeSent || !_phoneSessionMatchesInputs(session)) {
      _phoneInputChanged();
      setState(() => _phoneMessage = '请先获取验证码');
      return;
    }
    setState(() {
      _submitting = true;
      _phoneMessage = '';
    });
    try {
      final result = await controller.provider.loginPhoneCode(
        session,
        _code.text,
      );
      if (!mounted || _session != session) return;
      if (result.state == MusicLoginState.authenticated) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _phoneMessage = result.message);
      }
    } on MusicCancelled {
      // Cancelled while verifying.
    } catch (error) {
      if (!mounted || _session != session) return;
      setState(() => _phoneMessage = _loginError(error));
    } finally {
      if (mounted && _session == session) setState(() => _submitting = false);
    }
  }

  Widget _qrBody() {
    if (_startingQr) {
      return _musicNotice(context, '正在获取二维码…', loading: true);
    }
    final challenge = _challenge;
    if (challenge == null) {
      return _musicNotice(
        context,
        _qrMessage,
        icon: LucideIcons.qr_code,
        action: FilledButton.icon(
          key: const ValueKey('music-login-qr-retry'),
          onPressed: () => _beginQr(wechat: _mode == _LoginMode.wechat),
          icon: const Icon(LucideIcons.refresh_cw, size: 18),
          label: const Text('获取二维码'),
        ),
      );
    }
    final state = _loginState;
    final status = switch (state) {
      MusicLoginState.waitingConfirmation =>
        _qrMessage.isEmpty ? '请在手机上确认登录' : _qrMessage,
      MusicLoginState.expired => _qrMessage.isEmpty ? '二维码已过期' : _qrMessage,
      MusicLoginState.failed => _qrMessage.isEmpty ? '登录失败' : _qrMessage,
      MusicLoginState.authenticated => '登录成功',
      _ =>
        _mode == _LoginMode.wechat
            ? '请使用微信扫描二维码'
            : '请使用${controller.platform.label}扫描二维码',
    };
    final expired =
        state == MusicLoginState.expired || state == MusicLoginState.failed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 212),
            child: AspectRatio(
              aspectRatio: 1,
              child: Semantics(
                label: '登录二维码',
                image: true,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: ColoredBox(
                    color: Colors.white,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: challenge.qrContent.isNotEmpty
                          ? QrImageView(
                              data: challenge.qrContent,
                              backgroundColor: Colors.white,
                            )
                          : Image.memory(
                              challenge.image ?? Uint8List(0),
                              fit: BoxFit.contain,
                              gaplessPlayback: true,
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          status,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: expired
                ? Theme.of(context).colorScheme.error
                : Theme.of(context).colorScheme.onSurfaceVariant,
            height: 1.5,
          ),
        ),
        if (state == MusicLoginState.waitingConfirmation &&
            _qrMessage.isNotEmpty &&
            _qrMessage != status)
          Text(
            _qrMessage,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        const SizedBox(height: 8),
        TextButton.icon(
          key: const ValueKey('music-login-qr-refresh'),
          onPressed: () => _beginQr(wechat: _mode == _LoginMode.wechat),
          icon: const Icon(LucideIcons.refresh_cw, size: 16),
          label: Text(expired ? '刷新二维码' : '重新获取二维码'),
        ),
      ],
    );
  }

  Widget _phoneBody() {
    final country = TextField(
      key: const ValueKey('music-login-country'),
      controller: _country,
      enabled: !_sendingCode && !_submitting,
      onChanged: (_) => _phoneInputChanged(),
      keyboardType: TextInputType.number,
      decoration: const InputDecoration(labelText: '区号'),
    );
    final phone = TextField(
      key: const ValueKey('music-login-phone'),
      controller: _phone,
      enabled: !_sendingCode && !_submitting,
      onChanged: (_) => _phoneInputChanged(),
      keyboardType: TextInputType.phone,
      decoration: const InputDecoration(labelText: '手机号'),
    );
    final code = TextField(
      key: const ValueKey('music-login-code'),
      controller: _code,
      enabled: !_sendingCode && !_submitting,
      keyboardType: TextInputType.number,
      decoration: const InputDecoration(labelText: '验证码'),
    );
    final send = TextButton.icon(
      key: const ValueKey('music-login-send-code'),
      onPressed: _sendingCode || _submitting || _verifying ? null : _sendCode,
      icon: const Icon(LucideIcons.message_circle, size: 16),
      label: Text(_sendingCode ? '发送中…' : '获取验证码'),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth < 300 ||
            MediaQuery.textScalerOf(context).scale(14) > 20;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (stacked) ...[
              country,
              const SizedBox(height: 16),
              phone,
            ] else
              Row(
                children: [
                  SizedBox(width: 90, child: country),
                  const SizedBox(width: 12),
                  Expanded(child: phone),
                ],
              ),
            const SizedBox(height: 16),
            if (stacked) ...[
              code,
              const SizedBox(height: 8),
              Align(alignment: Alignment.centerRight, child: send),
            ] else
              Row(
                children: [
                  Expanded(child: code),
                  const SizedBox(width: 8),
                  send,
                ],
              ),
            if (_phoneMessage.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _phoneMessage,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
              ),
            if (_securityUrl.isNotEmpty)
              TextButton(
                key: const ValueKey('music-login-security'),
                onPressed: _verifying ? null : _verifySecurity,
                child: const Text('打开安全验证'),
              ),
            SizedBox(height: MediaQuery.sizeOf(context).height < 500 ? 10 : 20),
            FilledButton(
              key: const ValueKey('music-login-phone-submit'),
              onPressed: _submitting || _sendingCode || !_codeSent
                  ? null
                  : _loginPhone,
              child: Text(_submitting ? '登录中…' : '登录'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = controller.provider;
    return ReadAloudDialog(
      title: _musicDialogTitle(
        context,
        '${controller.platform.label}登录',
        icon: LucideIcons.user_round,
        onClose: () => Navigator.maybePop(context, false),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ReadAloudSegments<_LoginMode>(
            value: _mode,
            items: {
              _LoginMode.qr: '扫码登录',
              if (provider.supportsWechatLogin) _LoginMode.wechat: '微信扫码',
              _LoginMode.phone: '手机登录',
            },
            onChanged: _switchMode,
          ),
          SizedBox(height: MediaQuery.sizeOf(context).height < 500 ? 12 : 24),
          if (_mode == _LoginMode.phone) _phoneBody() else _qrBody(),
        ],
      ),
    );
  }
}

class ReadAloudMusicAccountDialog extends StatefulWidget {
  const ReadAloudMusicAccountDialog({super.key, required this.controller});
  final MusicOnlineController controller;

  @override
  State<ReadAloudMusicAccountDialog> createState() =>
      _ReadAloudMusicAccountDialogState();
}

class _ReadAloudMusicAccountDialogState
    extends State<ReadAloudMusicAccountDialog> {
  MusicOnlineController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(controller.refreshAccount());
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ReadAloudDialog(
        title: _musicDialogTitle(context, '退出登录？', icon: LucideIcons.log_out),
        content: Text('将清除当前${controller.platform.label}账号的登录状态。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('退出登录'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await controller.logout();
    if (mounted) Navigator.of(context).pop(true);
  }

  Widget _stats(MusicAccountProfile profile) {
    final rows = <String>[
      if (profile.followingCount != null) '关注 ${profile.followingCount}',
      if (profile.followerCount != null) '粉丝 ${profile.followerCount}',
      if (profile.playlistCount != null) '歌单 ${profile.playlistCount}',
      if (profile.listenSongs != null) '听歌 ${profile.listenSongs}',
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Wrap(
        spacing: 20,
        runSpacing: 12,
        alignment: WrapAlignment.center,
        children: [
          for (final row in rows)
            Text(
              row,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }

  Widget _extras() {
    final extras = controller.extras;
    if (controller.extrasLoading) {
      return Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Text(
          '正在读取会员与等级…',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    if (extras == null) return const SizedBox.shrink();
    final membership = extras.membership;
    final musicLevel = extras.musicLevel;
    if (membership == null && musicLevel == null) {
      return const SizedBox.shrink();
    }
    Widget detail(String label, String iconUrl, IconData fallback) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (iconUrl.isNotEmpty)
          Image.network(
            iconUrl,
            width: 20,
            height: 20,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => Icon(
              fallback,
              size: 20,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          )
        else
          Icon(
            fallback,
            size: 20,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (membership != null)
            detail(
              '${membership.label.isNotEmpty ? membership.label : 'Lv.${membership.level}'}'
              '${membership.isActive == false ? '（未生效）' : ''}',
              membership.iconUrl,
              LucideIcons.crown,
            ),
          if (membership != null && musicLevel != null)
            const SizedBox(height: 12),
          if (musicLevel != null)
            detail(
              '音响力 S$musicLevel',
              extras.musicLevelIconUrl,
              LucideIcons.audio_lines,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final profile = controller.profile;
        return ReadAloudDialog(
          scrollable: false,
          title: _musicDialogTitle(
            context,
            '${controller.platform.label}账号',
            icon: LucideIcons.user_round,
            onClose: () => Navigator.maybePop(context, false),
          ),
          content: SizedBox(
            width: 340,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (controller.busy && profile == null)
                    _musicNotice(context, '正在读取账号…', loading: true)
                  else if (profile == null)
                    _musicNotice(
                      context,
                      controller.loggedIn ? '账号资料暂不可用' : '登录已失效，请重新登录。',
                      icon: LucideIcons.user_round,
                    )
                  else ...[
                    Center(
                      child: _cover(
                        context,
                        profile.avatarUrl,
                        size: 72,
                        round: true,
                        icon: LucideIcons.user_round,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      profile.nickname.isEmpty ? '未命名用户' : profile.nickname,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (profile.signature.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          profile.signature,
                          textAlign: TextAlign.center,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                                height: 1.5,
                              ),
                        ),
                      ),
                    if (profile.level != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Lv.${profile.level}',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                      ),
                    _stats(profile),
                    _extras(),
                  ],
                  if (controller.errorText.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        controller.errorText,
                        key: const ValueKey('music-account-error'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  const SizedBox(height: 24),
                  if (controller.loggedIn)
                    OutlinedButton.icon(
                      key: const ValueKey('music-account-logout'),
                      onPressed: controller.busy ? null : _logout,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Theme.of(context).colorScheme.error,
                      ),
                      icon: const Icon(LucideIcons.log_out, size: 18),
                      label: const Text('退出登录'),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
