import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../services/read_aloud_background.dart';
import '../services/read_aloud_scene_assets.dart';
import '../widgets/external_url.dart';
import 'read_aloud_surface.dart';

enum _SceneAssetAction { load, download, importZip, remove }

/// Installation is optional. The renderer keeps its built-in scene until a
/// complete set of the pinned upstream files has been installed locally.
class ReadAloudSceneAssetControls extends StatefulWidget {
  const ReadAloudSceneAssetControls({
    super.key,
    required this.effect,
    this.assets,
    this.pickZip,
  });

  final ReadAloudMotionEffect effect;
  final ReadAloudSceneAssets? assets;
  final Future<Uint8List?> Function()? pickZip;

  @override
  State<ReadAloudSceneAssetControls> createState() =>
      _ReadAloudSceneAssetControlsState();
}

class _ReadAloudSceneAssetControlsState
    extends State<ReadAloudSceneAssetControls> {
  ReadAloudSceneAssets get assets =>
      widget.assets ?? ReadAloudSceneAssets.instance;
  bool _loading = true;
  bool _localBusy = false;
  String? _message;
  _SceneAssetAction? _retry;
  _SceneAssetAction? _action;
  int _generation = 0;

  String get _name => _nameOf(widget.effect);
  static String _nameOf(ReadAloudMotionEffect effect) => switch (effect) {
    ReadAloudMotionEffect.cats => '好奇猫咪',
    ReadAloudMotionEffect.sakura => '湖畔樱花',
    ReadAloudMotionEffect.rainNight => '雨夜',
    _ => throw ArgumentError.value(effect),
  };

  static ({String title, String id}) _source(ReadAloudMotionEffect effect) =>
      switch (effect) {
        ReadAloudMotionEffect.cats => (
          title: '4K Curious Cats (PHONE)',
          id: '3455074362',
        ),
        ReadAloudMotionEffect.sakura => (title: '樱花', id: '3056182945'),
        ReadAloudMotionEffect.rainNight => (
          title: 'Convenience Store in the Rain',
          id: '3503882817',
        ),
        _ => throw ArgumentError.value(effect),
      };

  String get _size =>
      '${(assets.sizeOf(widget.effect) / (1024 * 1024)).toStringAsFixed(2)} MiB';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(ReadAloudSceneAssetControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.effect != widget.effect ||
        oldWidget.assets != widget.assets) {
      _message = null;
      _retry = null;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _message = null;
      _retry = null;
    });
    try {
      await assets.load();
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _message = '无法读取本机素材，当前保留内置背景。';
        _retry = _SceneAssetAction.load;
      });
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _chooseSource() async {
    final effect = widget.effect;
    final service = assets;
    final generation = _generation;
    final source = _source(effect);
    final name = _name;
    final size = _size;
    final action = await showDialog<_SceneAssetAction>(
      context: context,
      builder: (context) => ReadAloudDialog(
        title: Text('使用 $name NG 原版素材'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('从 Legado NG 固定版本获取，约 $size，仅保存到本机。'),
            const SizedBox(height: 8),
            SelectableText(
              'joestar817/legado_NG · ${ReadAloudSceneAssets.upstream.substring(0, 8)}',
            ),
            TextButton(
              onPressed: () => launchExternalUrl(
                context,
                'https://github.com/joestar817/legado_NG/tree/'
                '${ReadAloudSceneAssets.upstream}/plugins',
              ),
              child: const Text('查看固定版本来源'),
            ),
            Text(
              '场景改编自 Wallpaper Engine 社区作品「${source.title}」。'
              '原作品著作权归原作者。',
            ),
            TextButton(
              onPressed: () => launchExternalUrl(
                context,
                'https://steamcommunity.com/sharedfiles/filedetails/'
                '?id=${source.id}',
              ),
              child: const Text('查看原作品与作者'),
            ),
            const Text(
              '请仅在自己有权使用时安装。也可选择对应场景的本地 NG 主题 ZIP，'
              '文件上限为 32 MiB。只导入通过校验的场景数据，不运行主题包代码。',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          OutlinedButton(
            key: const ValueKey('read-aloud-scene-import'),
            onPressed: () =>
                Navigator.pop(context, _SceneAssetAction.importZip),
            child: const Text('导入本地 ZIP'),
          ),
          FilledButton(
            key: const ValueKey('read-aloud-scene-download'),
            onPressed: () => Navigator.pop(context, _SceneAssetAction.download),
            child: const Text('从 GitHub 下载'),
          ),
        ],
      ),
    );
    if (action != null &&
        mounted &&
        generation == _generation &&
        effect == widget.effect &&
        identical(service, assets)) {
      await _run(action);
    }
  }

  Future<Uint8List?> _pickZip() async {
    final picker = widget.pickZip;
    if (picker != null) return picker();
    final selected = await openFile(
      acceptedTypeGroups: [
        const XTypeGroup(label: 'NG 主题 ZIP', extensions: ['zip']),
      ],
    );
    if (selected == null) return null;
    if (await selected.length() > ReadAloudSceneAssets.maxZipBytes) {
      throw const FormatException('请选择不超过 32 MiB 的 NG 主题 ZIP');
    }
    return selected.readAsBytes();
  }

  Future<void> _confirmRemove() async {
    final effect = widget.effect;
    final service = assets;
    final generation = _generation;
    final name = _name;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ReadAloudDialog(
        title: Text('卸载 $name 原版素材'),
        content: const Text('仅删除此设备上的原版场景文件，恢复内置背景。场景选择、强度和颜色设置都会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey('read-aloud-scene-remove-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('卸载'),
          ),
        ],
      ),
    );
    if (confirmed == true &&
        mounted &&
        generation == _generation &&
        effect == widget.effect &&
        identical(service, assets)) {
      await _run(_SceneAssetAction.remove);
    }
  }

  Future<void> _run(_SceneAssetAction action) async {
    if (action == _SceneAssetAction.load) return _load();
    if (_localBusy || assets.busy) return;
    final effect = widget.effect;
    final service = assets;
    final generation = _generation;
    setState(() {
      _localBusy = true;
      _action = action;
      _message = null;
      _retry = null;
    });
    try {
      switch (action) {
        case _SceneAssetAction.download:
          await service.download(effect);
        case _SceneAssetAction.importZip:
          final bytes = await _pickZip();
          if (bytes == null || !mounted) return;
          await service.importZip(effect, bytes);
        case _SceneAssetAction.remove:
          await service.remove(effect);
        case _SceneAssetAction.load:
          break;
      }
      if (mounted && generation == _generation) {
        setState(() {
          _message = action == _SceneAssetAction.remove
              ? '已卸载原版素材，当前使用内置背景。'
              : '原版素材已安装到本机。';
        });
      }
    } on SceneAssetCancelled {
      if (mounted && generation == _generation) {
        setState(() => _message = '已取消安装，原有背景已保留。');
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _message = error is FormatException
              ? error.message.toString()
              : '素材操作失败，原有背景已保留，请重试。';
          _retry = action;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _localBusy = false;
          _action = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: assets,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final installed = assets.installed(widget.effect);
      final installing = assets.installing;
      final busy = assets.busy || _localBusy;
      final activeHere = installing == widget.effect;
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: colors.outlineVariant),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'NG 原版场景素材',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 6),
                Text(
                  _loading
                      ? '正在读取本机素材…'
                      : installed
                      ? '已安装 · $_size · 仅存于本机'
                      : '尚未安装，当前保留内置背景。',
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
                if (installing != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    activeHere
                        ? _action == _SceneAssetAction.importZip
                              ? '正在导入并校验…'
                              : '正在下载并校验…'
                        : '正在安装「${_nameOf(installing)}」，请等待当前操作完成。',
                  ),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    key: const ValueKey('read-aloud-scene-progress'),
                    value: assets.progress.clamp(0.0, 1.0),
                    semanticsLabel: '${_nameOf(installing)}素材安装进度',
                    semanticsValue: '${(assets.progress * 100).round()}%',
                  ),
                  const SizedBox(height: 4),
                  Text('${(assets.progress * 100).round()}%'),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(
                      key: const ValueKey('read-aloud-scene-cancel'),
                      onPressed: assets.cancel,
                      child: const Text('取消安装'),
                    ),
                  ),
                ],
                if (_message != null) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _message!,
                      key: const ValueKey('read-aloud-scene-message'),
                      style: TextStyle(
                        color: _retry == null
                            ? colors.onSurfaceVariant
                            : colors.error,
                      ),
                    ),
                  ),
                ],
                if (_retry != null)
                  TextButton(
                    key: const ValueKey('read-aloud-scene-retry'),
                    onPressed: busy
                        ? null
                        : () => _retry == _SceneAssetAction.remove
                              ? _confirmRemove()
                              : _run(_retry!),
                    child: Text(
                      _retry == _SceneAssetAction.load ? '重试读取' : '重试',
                    ),
                  ),
                if (_retry != _SceneAssetAction.load && !_loading) ...[
                  const SizedBox(height: 8),
                  if (installed)
                    OutlinedButton(
                      key: const ValueKey('read-aloud-scene-remove'),
                      onPressed: busy ? null : _confirmRemove,
                      child: const Text('卸载本机原版素材'),
                    )
                  else
                    OutlinedButton(
                      key: ValueKey(
                        'read-aloud-scene-install-${widget.effect.name}',
                      ),
                      onPressed: busy ? null : _chooseSource,
                      child: const Text('使用 NG 原版素材'),
                    ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}
