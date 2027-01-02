import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/chapter_text_formatter.dart';
import '../services/read_aloud_character_art.dart';
import '../services/character_portrait_look.dart';
import '../widgets/app_motion.dart';
import 'read_aloud_character_art.dart';
import 'read_aloud_surface.dart';

/// Keep the gesture controller alive until the dialog's exit transition ends.
class _PortraitZoomController extends StatefulWidget {
  const _PortraitZoomController({required this.builder});
  final Widget Function(BuildContext, TransformationController, StateSetter)
  builder;

  @override
  State<_PortraitZoomController> createState() =>
      _PortraitZoomControllerState();
}

class _PortraitZoomControllerState extends State<_PortraitZoomController> {
  final _transform = TransformationController();

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _transform, setState);
}

/// Keeps the complete source body and converts its saved reading coordinate.
/// Appearance evidence is checked against this same text by the AI service.
({String text, int offset}) characterPortraitChapter({
  required ChapterContent content,
  required String title,
  required int sourceOffset,
}) {
  final body = content.readingBody(title);
  var source = title.isEmpty ? 0 : title.length + 1;
  var joined = 0, offset = 0;
  var found = false;
  final text = StringBuffer();
  for (final (index, block) in body.blocks.indexed) {
    final paragraph = block.readerText;
    source += body.sourceGapBefore(index);
    if (!found && sourceOffset <= source + paragraph.length) {
      offset = joined + (sourceOffset - source).clamp(0, paragraph.length);
      found = true;
    }
    if (index > 0) text.write('\n');
    text.write(paragraph);
    source += paragraph.length + 1;
    joined += paragraph.length + 1;
  }
  final chapter = text.toString();
  return (text: chapter, offset: found ? offset : chapter.length);
}

/// Portrait-first character details. All edits share the enclosing role draft.
class ReadAloudCharacterDetailPage extends StatefulWidget {
  const ReadAloudCharacterDetailPage({
    super.key,
    required this.draft,
    required this.name,
    required this.description,
    required this.eink,
    required this.isCurrent,
    required this.voiceLabel,
    required this.onVoice,
    required this.controls,
    this.bookId,
    this.chapterId,
    this.chapterTitle = '',
    this.chapterText = '',
    this.chapterOffset = 0,
    this.loadNeighbors,
    this.aliases = const [],
    this.session,
    this.displayName,
    this.automaticStyle,
  });

  final ReadAloudCharacterArtDraft draft;
  final String name, description, voiceLabel;
  final String? displayName;
  final bool eink;
  final bool Function() isCurrent;
  final VoidCallback onVoice;
  final Widget controls;
  final String? bookId, chapterId;
  final String chapterText, chapterTitle;
  final int chapterOffset;
  final PortraitNeighborLoader? loadNeighbors;
  final List<String> aliases;
  final Listenable? session;
  final CharacterSilhouetteStyle? automaticStyle;

  @override
  State<ReadAloudCharacterDetailPage> createState() =>
      _ReadAloudCharacterDetailPageState();
}

class _ReadAloudCharacterDetailPageState
    extends State<ReadAloudCharacterDetailPage> {
  final _editor = GlobalKey();
  final _album = GlobalKey();
  late final PageController _pages;
  String? _imageId;

  @override
  void initState() {
    super.initState();
    final art = widget.draft[widget.name];
    final cover = art.portraits.indexWhere(
      (image) => image.path == art.portraitPath,
    );
    _imageId = art.portraits.isEmpty
        ? null
        : art.portraits[math.max(0, cover)].id;
    _pages = PageController(initialPage: math.max(0, cover));
    widget.draft.addListener(_changed);
    widget.session?.addListener(_sessionChanged);
  }

  void _sessionChanged() {
    if (mounted) setState(() {});
  }

  void _changed() {
    if (!mounted) return;
    final art = widget.draft[widget.name];
    if (!art.portraits.any((image) => image.id == _imageId)) {
      _imageId =
          art.portraits
              .where((image) => image.path == art.portraitPath)
              .firstOrNull
              ?.id ??
          art.portraits.firstOrNull?.id;
    }
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pages.hasClients) return;
      final latest = widget.draft[widget.name].portraits;
      if (latest.isEmpty) return;
      final index = latest.indexWhere((image) => image.id == _imageId);
      if (index >= 0 && _pages.page?.round() != index) {
        _pages.jumpToPage(index);
      }
    });
  }

  @override
  void dispose() {
    widget.draft.removeListener(_changed);
    widget.session?.removeListener(_sessionChanged);
    _pages.dispose();
    super.dispose();
  }

  void _show(GlobalKey key) {
    final target = key.currentContext;
    final box = target?.findRenderObject();
    if (target == null || box == null || !box.attached) return;
    final position = Scrollable.of(target).position;
    // The portrait is edge-to-edge. Scroll only the form headings below the
    // status bar, even when the form is taller than the viewport.
    final top = RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset;
    final inset = MediaQuery.paddingOf(context).top + (key == _album ? 16 : 0);
    final offset = (top - inset)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if (widget.eink || !AppMotion.enabled(context)) {
      position.jumpTo(offset);
    } else {
      position.animateTo(
        offset,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeInOut,
      );
    }
  }

  Future<void> _preview(
    CharacterPortraitImage image,
    CharacterSilhouetteStyle style,
  ) => showDialog<void>(
    context: context,
    builder: (dialog) => _PortraitZoomController(
      builder: (context, transform, setPreviewState) {
        void zoom(double scale) => setPreviewState(() {
          final target = scale.clamp(1.0, 5.0).toDouble();
          transform.value = Matrix4.diagonal3Values(target, target, 1);
        });
        final scale = transform.value.getMaxScaleOnAxis();
        return ReadAloudDialog(
          title: Text(image.title.isEmpty ? '人物立绘' : image.title),
          content: SizedBox(
            height: MediaQuery.sizeOf(dialog).height * .6,
            child: InteractiveViewer(
              key: const ValueKey('read-aloud-character-portrait-zoom'),
              transformationController: transform,
              minScale: 1,
              maxScale: 5,
              onInteractionEnd: (_) => setPreviewState(() {}),
              child: ReadAloudCharacterPortrait(
                art: widget.draft[widget.name].copyWith(
                  portraitPath: image.path,
                ),
                style: style,
                eink: widget.eink,
              ),
            ),
          ),
          actions: [
            IconButton(
              tooltip: '缩小立绘',
              onPressed: scale > 1 ? () => zoom(scale - 1) : null,
              icon: const Icon(Icons.zoom_out),
            ),
            IconButton(
              tooltip: '放大立绘',
              onPressed: scale < 5 ? () => zoom(scale + 1) : null,
              icon: const Icon(Icons.zoom_in),
            ),
            TextButton(onPressed: () => zoom(1), child: const Text('重置缩放')),
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final art = widget.draft[widget.name];
    final images = art.portraits;
    final active = images.where((image) => image.id == _imageId).firstOrNull;
    final style = widget.draft.style == CharacterSilhouetteStyle.auto
        ? widget.automaticStyle ??
              detectCharacterSilhouetteStyle(widget.description)
        : widget.draft.style;
    final colors = Theme.of(context).colorScheme;
    final ink = widget.eink ? Colors.black : Colors.white;
    final overlay = widget.eink
        ? Colors.white
        : Colors.black.withValues(alpha: .57);
    final enabled = widget.isCurrent();
    final compactActions =
        MediaQuery.textScalerOf(context).scale(13) * 8 + 186 >
        MediaQuery.sizeOf(context).width;
    Widget action(
      String id,
      String label,
      String tooltip,
      IconData icon,
      GlobalKey target,
    ) => Tooltip(
      message: tooltip,
      child: FilledButton(
        key: ValueKey('read-aloud-character-detail-$id'),
        onPressed: enabled ? () => _show(target) : null,
        style: FilledButton.styleFrom(
          backgroundColor: overlay,
          foregroundColor: ink,
          minimumSize: const Size(0, 36),
          padding: EdgeInsets.symmetric(
            horizontal: compactActions ? 6 : 12,
            vertical: 4,
          ),
          shape: const StadiumBorder(),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 13,
                  height: 16 / 13,
                  fontWeight: FontWeight.w500,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
    return Scaffold(
      key: const ValueKey('read-aloud-character-detail'),
      backgroundColor: colors.surface,
      body: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: math.max(480, MediaQuery.sizeOf(context).height),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (images.isEmpty)
                    ReadAloudCharacterPortrait(
                      art: art,
                      style: style,
                      eink: widget.eink,
                      fill: true,
                    )
                  else
                    PageView.builder(
                      key: const ValueKey('read-aloud-character-portraits'),
                      controller: _pages,
                      itemCount: images.length,
                      findChildIndexCallback: (key) {
                        if (key is! ValueKey<String>) return null;
                        final index = images.indexWhere(
                          (image) =>
                              'read-aloud-character-portrait-${image.id}' ==
                              key.value,
                        );
                        return index < 0 ? null : index;
                      },
                      onPageChanged: (index) =>
                          setState(() => _imageId = images[index].id),
                      itemBuilder: (_, index) => Semantics(
                        key: ValueKey(
                          'read-aloud-character-portrait-${images[index].id}',
                        ),
                        label: '${widget.name}立绘 ${index + 1}/${images.length}',
                        image: true,
                        button: true,
                        child: InkWell(
                          onTap: () => _preview(images[index], style),
                          child: ReadAloudCharacterPortrait(
                            art: art.copyWith(portraitPath: images[index].path),
                            style: style,
                            eink: widget.eink,
                            fill: true,
                          ),
                        ),
                      ),
                    ),
                  if (!widget.eink)
                    Align(
                      alignment: Alignment.topCenter,
                      child: Container(
                        height: MediaQuery.paddingOf(context).top,
                        color: Colors.black.withValues(alpha: .30),
                      ),
                    ),
                  if (active != null)
                    Positioned(
                      top: MediaQuery.paddingOf(context).top + 62,
                      right: 12,
                      child: IconButton(
                        key: const ValueKey(
                          'read-aloud-character-detail-preview',
                        ),
                        tooltip: '查看立绘大图',
                        onPressed: () => _preview(active, style),
                        style: IconButton.styleFrom(
                          backgroundColor: overlay,
                          foregroundColor: ink,
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.zoom_in),
                      ),
                    ),
                  Align(
                    alignment: Alignment.topCenter,
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(9, 2, 13, 0),
                        child: Row(
                          children: [
                            IconButton(
                              key: const ValueKey(
                                'read-aloud-character-detail-back',
                              ),
                              tooltip: '返回角色管理',
                              onPressed: () => Navigator.pop(context),
                              padding: const EdgeInsets.all(6),
                              icon: CircleAvatar(
                                radius: 18,
                                backgroundColor: overlay,
                                child: Icon(
                                  LucideIcons.chevron_left,
                                  size: 28,
                                  color: ink,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  Flexible(
                                    flex: compactActions ? 2 : 3,
                                    child: action(
                                      'generate',
                                      compactActions ? '生成' : '生成立绘',
                                      '生成立绘',
                                      LucideIcons.sparkles,
                                      _album,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    flex: 2,
                                    child: action(
                                      'edit',
                                      '编辑',
                                      '编辑角色形象',
                                      LucideIcons.pencil,
                                      _editor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: SafeArea(
                      top: false,
                      child: Container(
                        width: double.infinity,
                        constraints: BoxConstraints(
                          maxHeight: math.max(
                            125,
                            MediaQuery.sizeOf(context).height * .35,
                          ),
                        ),
                        margin: const EdgeInsets.fromLTRB(12, 0, 12, 20),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: overlay,
                          borderRadius: BorderRadius.circular(16),
                          border: widget.eink
                              ? Border.all(color: Colors.black)
                              : null,
                        ),
                        child: SingleChildScrollView(
                          child: DefaultTextStyle(
                            style: Theme.of(context).textTheme.bodyMedium!
                                .copyWith(
                                  color: ink,
                                  fontSize: 14,
                                  height: 1.5,
                                ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth:
                                            MediaQuery.sizeOf(context).width *
                                            .32,
                                      ),
                                      child: Text(
                                        widget.displayName ?? widget.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 20,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                    if (art.role !=
                                        CharacterArtRole.neutral) ...[
                                      const SizedBox(width: 6),
                                      DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: widget.eink
                                              ? Colors.black
                                              : art.role ==
                                                    CharacterArtRole.support
                                              ? const Color(0xff536896)
                                              : art.gender ==
                                                    CharacterArtGender.female
                                              ? const Color(0xffa64970)
                                              : const Color(0xff3b679e),
                                          borderRadius: BorderRadius.circular(
                                            art.role == CharacterArtRole.lead
                                                ? 3
                                                : 12,
                                          ),
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                          ),
                                          child: Text(
                                            art.role.label,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: TextButton(
                                        onPressed: enabled
                                            ? () => _show(_album)
                                            : null,
                                        style: TextButton.styleFrom(
                                          foregroundColor: ink,
                                          minimumSize: const Size(0, 32),
                                          padding: EdgeInsets.zero,
                                        ),
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.end,
                                          children: [
                                            Flexible(
                                              child: Text(
                                                active?.title.isNotEmpty == true
                                                    ? active!.title
                                                    : active == null
                                                    ? '立绘相册'
                                                    : '未命名立绘',
                                                style: const TextStyle(
                                                  fontSize: 13,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            if (images.length > 1)
                                              Text(
                                                '  ${images.indexOf(active!) + 1}/${images.length}',
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                ),
                                              ),
                                            const Icon(
                                              LucideIcons.chevron_right,
                                              size: 16,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (active?.description.isNotEmpty == true ||
                                    art.imagePrompt.isNotEmpty)
                                  Text(
                                    active?.description.isNotEmpty == true
                                        ? active!.description
                                        : art.imagePrompt,
                                  ),
                                if (widget.aliases.isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    '别名 ${widget.aliases.join(' · ')}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      height: 1.33,
                                    ),
                                  ),
                                ],
                                TextButton(
                                  onPressed: enabled ? widget.onVoice : null,
                                  style: TextButton.styleFrom(
                                    foregroundColor: ink,
                                    alignment: Alignment.centerLeft,
                                    padding: EdgeInsets.zero,
                                    minimumSize: const Size(0, 24),
                                  ),
                                  child: Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          widget.voiceLabel,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            height: 1.33,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      const Icon(
                                        LucideIcons.chevron_right,
                                        size: 14,
                                      ),
                                    ],
                                  ),
                                ),
                                if (!enabled)
                                  const Text('章节或朗读引擎已改变，请返回后重新打开。'),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              key: _editor,
              padding: const EdgeInsets.all(16),
              child: ReadAloudCharacterArtEditor(
                draft: widget.draft,
                name: widget.name,
                description: widget.description,
                eink: widget.eink,
                isCurrent: widget.isCurrent,
                bookId: widget.bookId,
                chapterId: widget.chapterId,
                chapterTitle: widget.chapterTitle,
                chapterText: widget.chapterText,
                chapterOffset: widget.chapterOffset,
                loadNeighbors: widget.loadNeighbors,
                aliases: widget.aliases,
                albumKey: _album,
                automaticStyle: widget.automaticStyle,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: widget.controls,
            ),
          ],
        ),
      ),
    );
  }
}
