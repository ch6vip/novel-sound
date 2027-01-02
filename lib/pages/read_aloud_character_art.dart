import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/read_aloud_character_art.dart';
import '../services/character_portrait_look.dart';
import '../widgets/home/home_archive.dart' show einkCoverFilter;
import 'read_aloud_character_silhouette.dart';
import 'read_aloud_surface.dart';
import 'read_aloud_character_album.dart';

/// Local character art uses the surrounding drawer palette and has a fully
/// grayscale artwork on e-ink screens.
class ReadAloudCharacterAvatar extends StatelessWidget {
  const ReadAloudCharacterAvatar({
    super.key,
    required this.name,
    required this.art,
    required this.style,
    required this.eink,
    this.size = 46,
    this.active = false,
    this.initialsFallback = false,
  });
  final String name;
  final ReadAloudCharacterArt art;
  final CharacterSilhouetteStyle style;
  final bool eink, active, initialsFallback;
  final double size;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final silhouette = _CharacterSilhouette(art: art, style: style, eink: eink);
    final fallback = !initialsFallback
        ? silhouette
        : ColoredBox(
            color: eink
                ? Colors.white
                : switch (art.gender) {
                    CharacterArtGender.male => const Color(0xff7eaccb),
                    CharacterArtGender.female => const Color(0xffce97aa),
                    CharacterArtGender.unknown => const Color(0xffd2e5ed),
                  },
            child: Center(
              child: Text(
                name.characters.firstOrNull ?? '?',
                maxLines: 1,
                style: TextStyle(
                  fontSize: size / 2,
                  height: 1,
                  color: eink
                      ? Colors.black
                      : art.gender == CharacterArtGender.unknown
                      ? const Color(0xff294863)
                      : Colors.white,
                ),
              ),
            ),
          );
    return Semantics(
      image: true,
      label: '$name头像',
      child: Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: eink
                ? Colors.black
                : active
                ? colors.primary
                : colors.onSurface.withValues(alpha: .16),
            width: active ? 1.5 : 1,
          ),
        ),
        child: ClipOval(
          child: art.avatarPath == null
              ? fallback
              : _CharacterImage(
                  path: art.avatarPath!,
                  eink: eink,
                  fit: BoxFit.cover,
                  fallback: fallback,
                ),
        ),
      ),
    );
  }
}

class ReadAloudCharacterPortrait extends StatelessWidget {
  const ReadAloudCharacterPortrait({
    super.key,
    required this.art,
    required this.style,
    required this.eink,
    this.fill = false,
  });
  final ReadAloudCharacterArt art;
  final CharacterSilhouetteStyle style;
  final bool eink;
  final bool fill;
  @override
  Widget build(BuildContext context) {
    final fallback = _CharacterSilhouette(art: art, style: style, eink: eink);
    final background = characterSilhouetteAsset(
      gender: art.gender,
      role: art.role,
      style: style,
      hasPortrait: art.portraitPath != null,
    ).background;
    final picture = ClipRRect(
      borderRadius: BorderRadius.circular(fill ? 0 : 12),
      child: ColoredBox(
        color: eink ? Colors.white : background,
        child: art.portraitPath == null
            ? fallback
            : _CharacterImage(
                path: art.portraitPath!,
                eink: eink,
                fit: BoxFit.cover,
                fallback: fallback,
              ),
      ),
    );
    return fill ? picture : AspectRatio(aspectRatio: 2 / 3, child: picture);
  }
}

class _CharacterImage extends StatelessWidget {
  const _CharacterImage({
    required this.path,
    required this.eink,
    required this.fit,
    required this.fallback,
  });
  final String path;
  final bool eink;
  final BoxFit fit;
  final Widget fallback;
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, bounds) {
        final scale = MediaQuery.devicePixelRatioOf(context);
        int limit(double logical) => logical.isFinite
            ? (logical * scale).ceil().clamp(64, 2048).toInt()
            : 2048;
        return Image(
          image: ResizeImage(
            FileImage(File(path)),
            width: limit(bounds.maxWidth),
            height: limit(bounds.maxHeight),
            policy: ResizeImagePolicy.fit,
          ),
          fit: fit,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => fallback,
          frameBuilder: eink
              ? (context, child, frame, synchronouslyLoaded) =>
                    ColorFiltered(colorFilter: einkCoverFilter, child: child)
              : null,
        );
      },
    );
  }
}

class _CharacterSilhouette extends StatelessWidget {
  const _CharacterSilhouette({
    required this.art,
    required this.style,
    required this.eink,
  });
  final ReadAloudCharacterArt art;
  final CharacterSilhouetteStyle style;
  final bool eink;
  @override
  Widget build(BuildContext context) {
    return CharacterSilhouetteImage(
      gender: art.gender,
      role: art.role,
      style: style,
      hasPortrait: art.portraitPath != null,
      eink: eink,
    );
  }
}

class ReadAloudCharacterArtEditor extends StatefulWidget {
  const ReadAloudCharacterArtEditor({
    super.key,
    required this.draft,
    required this.name,
    required this.description,
    required this.eink,
    required this.isCurrent,
    this.bookId,
    this.chapterId,
    this.chapterTitle = '',
    this.chapterText = '',
    this.chapterOffset = 0,
    this.loadNeighbors,
    this.aliases = const [],
    this.albumKey,
    this.automaticStyle,
  });
  final ReadAloudCharacterArtDraft draft;
  final String name, description;
  final bool eink;
  final bool Function() isCurrent;
  final String? bookId, chapterId;
  final String chapterText, chapterTitle;
  final int chapterOffset;
  final PortraitNeighborLoader? loadNeighbors;
  final List<String> aliases;
  final Key? albumKey;
  final CharacterSilhouetteStyle? automaticStyle;
  @override
  State<ReadAloudCharacterArtEditor> createState() =>
      _ReadAloudCharacterArtEditorState();
}

class _ReadAloudCharacterArtEditorState
    extends State<ReadAloudCharacterArtEditor> {
  bool _busy = false;
  String? _error;
  CharacterSilhouetteStyle get _style =>
      widget.draft.style == CharacterSilhouetteStyle.auto
      ? widget.automaticStyle ??
            detectCharacterSilhouetteStyle(widget.description)
      : widget.draft.style;
  Future<void> _image({
    required bool avatar,
    bool portraitSource = false,
    String? sourcePath,
  }) async {
    if (_busy || !widget.isCurrent()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      Uint8List bytes;
      if (portraitSource) {
        final path = sourcePath ?? widget.draft[widget.name].portraitPath;
        if (path == null) return;
        bytes = await File(path).readAsBytes();
      } else {
        final file = await openFile(
          acceptedTypeGroups: [
            const XTypeGroup(
              label: '角色图片',
              extensions: ['png', 'jpg', 'jpeg', 'webp', 'gif', 'bmp'],
              mimeTypes: [
                'image/png',
                'image/jpeg',
                'image/webp',
                'image/gif',
                'image/bmp',
              ],
            ),
          ],
        );
        if (file == null || !mounted || !widget.isCurrent()) return;
        if (await file.length() > ReadAloudCharacterArtStore.maxImageBytes) {
          throw const FormatException('请选择不超过 32 MB 的图片');
        }
        bytes = await file.readAsBytes();
      }
      bytes = await prepareCharacterImage(bytes);
      if (!mounted || !widget.isCurrent()) return;
      if (avatar) {
        final cropped = await showDialog<Uint8List>(
          context: context,
          builder: (_) =>
              _CharacterAvatarCropDialog(bytes: bytes, eink: widget.eink),
        );
        if (cropped == null || !mounted || !widget.isCurrent()) return;
        bytes = cropped;
      }
      await widget.draft.setImage(widget.name, bytes, avatar: avatar);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is FormatException
              ? error.message.toString()
              : '图片未能载入，原有图片已保留。',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.draft,
    builder: (context, _) {
      final art = widget.draft[widget.name],
          colors = Theme.of(context).colorScheme;
      final enabled = !_busy && widget.isCurrent();
      Widget field<T>(
        String label,
        T value,
        List<T> values,
        String Function(T) title,
        ValueChanged<T> changed,
      ) => InputDecorator(
        decoration: InputDecoration(labelText: label),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            isExpanded: true,
            isDense: true,
            value: value,
            items: [
              for (final option in values)
                DropdownMenuItem(value: option, child: Text(title(option))),
            ],
            onChanged: enabled
                ? (value) {
                    if (value != null) changed(value);
                  }
                : null,
          ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('角色形象', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ReadAloudCharacterAvatar(
                name: widget.name,
                art: art,
                style: _style,
                eink: widget.eink,
                size: 72,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    TextButton.icon(
                      key: ValueKey('read-aloud-role-avatar-${widget.name}'),
                      onPressed: enabled ? () => _image(avatar: true) : null,
                      icon: const Icon(LucideIcons.image, size: 17),
                      label: const Text('设置头像'),
                    ),
                    if (art.avatarPath != null)
                      TextButton(
                        key: ValueKey(
                          'read-aloud-role-avatar-reset-${widget.name}',
                        ),
                        onPressed: enabled
                            ? () => widget.draft.set(
                                widget.name,
                                art.copyWith(clearAvatar: true),
                              )
                            : null,
                        child: const Text('重置头像'),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 86,
                child: ReadAloudCharacterPortrait(
                  art: art,
                  style: _style,
                  eink: widget.eink,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    TextButton.icon(
                      key: ValueKey('read-aloud-role-portrait-${widget.name}'),
                      onPressed: enabled ? () => _image(avatar: false) : null,
                      icon: const Icon(LucideIcons.image_plus, size: 17),
                      label: const Text('设置立绘'),
                    ),
                    if (art.portraitPath != null) ...[
                      TextButton(
                        key: ValueKey('read-aloud-role-crop-${widget.name}'),
                        onPressed: enabled
                            ? () => _image(avatar: true, portraitSource: true)
                            : null,
                        child: const Text('从立绘裁剪头像'),
                      ),
                      TextButton(
                        key: ValueKey(
                          'read-aloud-role-portrait-reset-${widget.name}',
                        ),
                        onPressed: enabled
                            ? () => widget.draft.set(
                                widget.name,
                                art.copyWith(clearCover: true),
                              )
                            : null,
                        child: const Text('清除立绘封面'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          ReadAloudCharacterAlbum(
            key: widget.albumKey,
            draft: widget.draft,
            name: widget.name,
            style: _style,
            eink: widget.eink,
            isCurrent: widget.isCurrent,
            bookId: widget.bookId,
            chapterId: widget.chapterId,
            chapterTitle: widget.chapterTitle,
            chapterText: widget.chapterText,
            chapterOffset: widget.chapterOffset,
            loadNeighbors: widget.loadNeighbors,
            aliases: widget.aliases,
            inputBusy: _busy,
            onImport: () => _image(avatar: false),
            onCrop: (path) =>
                _image(avatar: true, portraitSource: true, sourcePath: path),
            onBusyChanged: (value) {
              if (mounted) setState(() => _busy = value);
            },
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, bounds) {
              final fields = [
                field(
                  '性别',
                  art.gender,
                  CharacterArtGender.values,
                  (value) => value.label,
                  (value) => widget.draft.set(
                    widget.name,
                    art.copyWith(gender: value),
                  ),
                ),
                field(
                  '身份',
                  art.role,
                  CharacterArtRole.values,
                  (value) => value.label,
                  (value) =>
                      widget.draft.set(widget.name, art.copyWith(role: value)),
                ),
              ];
              return bounds.maxWidth < 320 ||
                      MediaQuery.textScalerOf(context).scale(14) > 21
                  ? Column(
                      children: [
                        fields[0],
                        const SizedBox(height: 16),
                        fields[1],
                      ],
                    )
                  : Row(
                      children: [
                        Expanded(child: fields[0]),
                        const SizedBox(width: 12),
                        Expanded(child: fields[1]),
                      ],
                    );
            },
          ),
          const SizedBox(height: 10),
          Text(
            '未设置图片时显示剪影。头像和立绘分别保存，点击角色管理的“应用”后生效。',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          if (_busy)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '正在处理图片…',
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: TextStyle(color: colors.error)),
            ),
        ],
      );
    },
  );
}

class _CharacterAvatarCropDialog extends StatefulWidget {
  const _CharacterAvatarCropDialog({required this.bytes, required this.eink});
  final Uint8List bytes;
  final bool eink;
  @override
  State<_CharacterAvatarCropDialog> createState() =>
      _CharacterAvatarCropDialogState();
}

class _CharacterAvatarCropDialogState
    extends State<_CharacterAvatarCropDialog> {
  ui.Image? _image;
  CharacterAvatarCrop _crop = const CharacterAvatarCrop();
  double _gestureScale = 1;
  Offset _gestureFocus = Offset.zero;
  bool _busy = false;
  String? _error;
  Size get _size => Size(_image!.width.toDouble(), _image!.height.toDouble());
  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(widget.bytes);
      ui.ImageDescriptor? descriptor;
      ui.Codec? codec;
      late ui.FrameInfo frame;
      try {
        descriptor = await ui.ImageDescriptor.encoded(buffer);
        final longest = math.max(descriptor.width, descriptor.height);
        final scale = math.min(1.0, 2048 / longest);
        codec = await descriptor.instantiateCodec(
          targetWidth: math.max(1, (descriptor.width * scale).round()),
          targetHeight: math.max(1, (descriptor.height * scale).round()),
        );
        frame = await codec.getNextFrame();
      } finally {
        codec?.dispose();
        descriptor?.dispose();
        buffer.dispose();
      }
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _image = frame.image;
        _crop = CharacterAvatarCrop.initial(_size);
      });
    } catch (_) {
      if (mounted) setState(() => _error = '图片无法解码，请更换图片。');
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || _image == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final bytes = await cropCharacterAvatar(widget.bytes, _crop);
      if (mounted) Navigator.pop(context, bytes);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '头像未能裁剪，请重试。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: ReadAloudDialog(
      title: const Text('裁剪角色头像'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_image != null)
            AspectRatio(
              aspectRatio: 1,
              child: LayoutBuilder(
                builder: (context, bounds) {
                  final diameter = bounds.maxWidth * .74,
                      center = Offset(
                        bounds.maxWidth / 2,
                        bounds.maxHeight / 2,
                      );
                  return GestureDetector(
                    onScaleStart: _busy
                        ? null
                        : (details) {
                            _gestureScale = 1;
                            _gestureFocus = details.localFocalPoint;
                          },
                    onScaleUpdate: _busy
                        ? null
                        : (details) {
                            final next = _crop.transform(
                              _size,
                              diameter,
                              _gestureFocus - center,
                              details.localFocalPoint - _gestureFocus,
                              details.scale / _gestureScale,
                            );
                            _gestureScale = details.scale;
                            _gestureFocus = details.localFocalPoint;
                            setState(() => _crop = next);
                          },
                    child: CustomPaint(
                      key: const ValueKey('read-aloud-avatar-crop-preview'),
                      painter: _AvatarCropPainter(
                        image: _image!,
                        crop: _crop,
                        eink: widget.eink,
                      ),
                    ),
                  );
                },
              ),
            )
          else
            const Padding(padding: EdgeInsets.all(20), child: Text('正在载入图片…')),
          if (_image != null)
            Row(
              children: [
                const Icon(LucideIcons.zoom_out, size: 18),
                Expanded(
                  child: Slider(
                    key: const ValueKey('read-aloud-avatar-crop-zoom'),
                    min: 1,
                    max: 10,
                    value: _crop.zoom,
                    semanticFormatterCallback: (value) =>
                        '${value.toStringAsFixed(1)} 倍',
                    onChanged: _busy
                        ? null
                        : (value) => setState(
                            () => _crop = CharacterAvatarCrop(
                              zoom: value,
                              center: _crop.center,
                            ),
                          ),
                  ),
                ),
                const Icon(LucideIcons.zoom_in, size: 18),
              ],
            ),
          const Text('双指缩放或拖动图片，让头像位于圆框内。'),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('read-aloud-avatar-crop-cancel'),
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('read-aloud-avatar-crop-save'),
          onPressed: _busy || _image == null ? null : _save,
          child: Text(_busy ? '保存中…' : '设为头像'),
        ),
      ],
    ),
  );
}

class _AvatarCropPainter extends CustomPainter {
  const _AvatarCropPainter({
    required this.image,
    required this.crop,
    required this.eink,
  });
  final ui.Image image;
  final CharacterAvatarCrop crop;
  final bool eink;
  @override
  void paint(Canvas canvas, Size size) {
    final frame = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: math.min(size.width, size.height) * .37,
    );
    final bounds = crop.bounds(
      Size(image.width.toDouble(), image.height.toDouble()),
    );
    final scale = frame.width / bounds.width;
    final topLeft = frame.center - bounds.center * scale;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawColor(
      eink ? Colors.white : const Color(0xff121212),
      BlendMode.srcOver,
    );
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(
        topLeft.dx,
        topLeft.dy,
        image.width * scale,
        image.height * scale,
      ),
      Paint()
        ..filterQuality = FilterQuality.medium
        ..colorFilter = eink ? einkCoverFilter : null,
    );
    final mask = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addOval(frame);
    canvas.drawPath(
      mask,
      Paint()
        ..color = eink ? Colors.white : Colors.black.withValues(alpha: .62),
    );
    canvas.drawOval(
      frame,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = eink ? Colors.black : Colors.white,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_AvatarCropPainter old) =>
      old.image != image || old.crop != crop || old.eink != eink;
}
