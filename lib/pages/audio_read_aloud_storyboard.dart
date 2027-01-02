import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/chapter_text_formatter.dart';
import '../services/read_aloud_local_chapter.dart';

import '../services/ai_reading/ai_client.dart' show AiNetworkException;
import '../services/narration_roles.dart';
import '../services/read_aloud_storyboard.dart';
import '../services/reader_chapter_order.dart';
import '../services/reader_ai_features.dart';
import '../services/system_tts.dart';
import '../widgets/home/home_design.dart';
import '../widgets/wenku/wenku_overlay.dart' show confirmArchiveAction;
import 'read_aloud_surface.dart';

/// Restrict the excerpt to the previous *logical* chapter. EPUB anchors are
/// offsets in title + original blocks, including images and code. These
/// blocks occupy coordinates but are not part of spoken context.
Future<String> previousStoryboardTail(
  SystemTtsBook book,
  NarrationRoles roles,
  Future<ChapterContent?> Function(String) readLocal,
) async {
  final index = roles.position.chapter;
  if (book.bookId != roles.bookId ||
      index < 0 ||
      index >= book.chapters.length) {
    return '';
  }
  final current = book.chapters[index];
  final reversed = ReaderChapterOrder.instance.isReversed(book.bookId);
  final outline = book.outline?.ordered(reversed);
  if (outline == null || outline.section(index).isEmpty) {
    final previousIndex = index + (reversed ? 1 : -1);
    if (previousIndex < 0 ||
        previousIndex >= book.chapters.length ||
        roles.chapterId != current.itemId ||
        roles.position.base != 0 ||
        !roles.source.needsPreviousChapter(current.title)) {
      return '';
    }
    final previous = book.chapters[previousIndex];
    final content = await readLocal(previous.itemId);
    if (content == null) return '';
    return StoryboardSource.previousTail(
      content
          .withoutLeadingTitle(previous.title)
          .blocks
          .whereType<ChapterParagraph>()
          .map((p) => p.text),
    );
  }
  final active = outline
      .section(index)
      .where(
        (node) =>
            node.sectionIndex == index &&
            roles.chapterId == '${current.itemId}@${node.start}',
      )
      .singleOrNull;
  if (active == null || !roles.source.needsPreviousChapter(active.label)) {
    return '';
  }
  final ordinal = outline.readableIndex(active);
  if (ordinal <= 0) return '';
  final previous = outline.readable[ordinal - 1];
  final section = previous.sectionIndex!;
  final tail = <String>[];
  for (final part in [section, ...previous.continuations].reversed) {
    if (part < 0 || part >= book.chapters.length) return '';
    final item = book.chapters[part];
    final content = await readLocal(item.itemId);
    if (content == null) return '';
    final start = part == section ? previous.start! : 0;
    final end = part == section ? previous.end : null;
    if (start < 0 ||
        (end != null && end <= start) ||
        (part == index && (end == null || end > active.start!))) {
      return '';
    }
    final omitted = content.leadingTitleIndex(item.title, exactOnly: true);
    var cursor = item.title.length;
    final lines = <String>[];
    for (final (i, block) in content.blocks.indexed) {
      if (i == omitted) continue;
      if (cursor != 0) cursor++;
      final from = cursor;
      cursor += block.readerText.length;
      if (block is! ChapterParagraph ||
          cursor <= start ||
          (end != null && from >= end)) {
        continue;
      }
      final value = block.text.substring(
        (start - from).clamp(0, block.text.length),
        ((end ?? cursor) - from).clamp(0, block.text.length),
      );
      if (value.trim().isNotEmpty) lines.add(value);
    }
    if (end != null && end > cursor) return '';
    tail.insertAll(0, lines);
    if (tail.length >= 7 || tail.join('\n').length >= 500) break;
  }
  return StoryboardSource.previousTail(tail);
}

Future<void> showReadAloudStoryboard(
  BuildContext context,
  SystemTtsPlayback tts, {
  required bool liquid,
  bool openCatalog = false,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (context) => Scaffold(
        backgroundColor: HomePalette.of(context).canvas,
        body: ReadAloudPageBackdrop(
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: _Storyboard(tts, openCatalog: openCatalog, liquid: liquid),
            ),
          ),
        ),
      ),
    ),
  );
}

class _Storyboard extends StatefulWidget {
  const _Storyboard(
    this.tts, {
    required this.openCatalog,
    required this.liquid,
  });
  final SystemTtsPlayback tts;
  final bool openCatalog, liquid;
  @override
  State<_Storyboard> createState() => _StoryboardState();
}

class _StoryboardState extends State<_Storyboard> {
  ReaderAiRequestCancellation? _request;
  String? _notice;
  List<StoryboardChapter> _chapters = const [];
  StoryboardChapter? _selected;
  StoryboardSource? _cachedSource;
  NarrationRoles? _cachedRoles;
  bool _readingCache = false;
  bool _loadingCache = true, _deletingCache = false, _confirmingDelete = false;
  bool _cacheSelection = false;
  bool _preparing = false;
  final _selectedCacheIds = <String>{};
  int _view = 0, _readGeneration = 0, _reloadGeneration = 0;
  String? _sceneSource;
  final _collapsedScenes = <int>{};
  final _expandedSegments = <int>{};
  SystemTtsPlayback get tts => widget.tts;
  bool get _cacheBusy =>
      _preparing ||
      _loadingCache ||
      _deletingCache ||
      _confirmingDelete ||
      _request != null;
  bool _current(NarrationRoles roles) =>
      mounted && !tts.closed && identical(tts.roles, roles);

  @override
  void initState() {
    super.initState();
    if (widget.openCatalog) _view = 2;
    unawaited(_reload());
  }

  Future<void> _reload() async {
    final generation = ++_reloadGeneration;
    if (mounted) setState(() => _loadingCache = true);
    try {
      final chapters = await StoryboardCache.chapters(tts.book.bookId);
      if (!mounted || generation != _reloadGeneration) return;
      setState(() {
        _chapters = chapters;
        final ids = chapters.map((chapter) => chapter.cacheId).toSet();
        _selectedCacheIds.retainAll(ids);
        final selected = _selected;
        if (selected != null) {
          final refreshed = chapters
              .where((chapter) => chapter.cacheId == selected.cacheId)
              .firstOrNull;
          if (refreshed == null || refreshed.signature != selected.signature) {
            _readGeneration++;
            _selected = null;
            _cachedSource = null;
            _cachedRoles = null;
            _readingCache = false;
          } else {
            _selected = refreshed;
          }
        }
      });
    } catch (_) {
      if (mounted && generation == _reloadGeneration) {
        setState(() => _notice = '无法读取本地分镜缓存，请刷新重试');
      }
    } finally {
      if (mounted && generation == _reloadGeneration) {
        setState(() => _loadingCache = false);
      }
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    _readGeneration++;
    _reloadGeneration++;
    super.dispose();
  }

  Future<void> _generate(NarrationRoles roles) async {
    if (_cacheBusy || !_current(roles)) return;
    setState(() => _preparing = true);
    var previous = '';
    try {
      previous = await previousStoryboardTail(tts.book, roles, _localChapter);
    } catch (error) {
      // A missing local excerpt must never cause an online chapter fetch.
      debugPrint(
        'Previous storyboard context unavailable: ${error.runtimeType}',
      );
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
    if (!mounted || _cacheBusy || !_current(roles)) return;
    final service = ReaderAiFeaturesStore.instance;
    final destination = service.portraitDestination(ReaderAiFeature.characters);
    final approved = await confirmArchiveAction(
      context,
      title: '生成本章分镜？',
      message:
          '将本章朗读文本（${roles.text.runes.length} 字）、本书角色称呼表及已缓存的身体阶段与主线时间证据发送给「人物卡提取」配置的服务商。'
          '${previous.isEmpty ? '' : '同时发送本机已有的前章末尾（${previous.runes.length} 字），仅供判断对话衔接。'}'
          '分镜格式错误时会自动重试一次，每次请求都可能收费。手动校正优先。',
      destructive: false,
      confirmLabel: '发送并生成',
    );
    if (!approved || _cacheBusy || !_current(roles)) return;
    final token = ReaderAiRequestCancellation();
    setState(() {
      _request = token;
      _notice = null;
    });
    bool valid() => _current(roles) && !token.isCancelled;
    try {
      await NarrationRoles.prepareNames();
      if (!valid()) return;
      final source = roles.generationSource;
      final result = await service.generateStoryboardResult(
        bookId: roles.bookId,
        chapterId: roles.chapterId,
        chapter: source,
        previousTail: previous,
        performanceFields: tts.storyboardPerformanceFields,
        allowStructuralRepair: true,
        confirmedDestination: destination,
        position: roles.position,
        hints: roles.speakerHints,
        canSend: valid,
        cancellation: token,
        confirmWindowedRequests: (requests, maximumRequests) async {
          if (!valid() || !mounted) return false;
          final approved = await confirmArchiveAction(
            context,
            title: '长章需要分段生成',
            message:
                '本章超过配置的模型窗口，将完整分成 $requests 段依次发送。'
                '预计 $requests 次请求，每段格式错误最多重试一次，总上限 $maximumRequests 次，每次都可能收费。'
                '后段会发送已生成的人名、阶段和前段末尾作为衔接。全部成功后才保存本章分镜，取消或失败保留原缓存。',
            destructive: false,
            confirmLabel: '同意这些请求并生成',
          );
          return approved && valid();
        },
      );
      if (!valid()) return;
      await roles.storyboardCache.save(
        result.source ?? source,
        result.parts,
        title: tts.chapterTitle,
        scenes: result.scenes,
        stageEvidence: result.stageEvidence,
        performances: result.performances,
        speakerProfiles: result.speakerProfiles,
        aliasHints: result.aliasHints,
      );
      if (!valid()) return;
      final draft = roles.draft();
      await draft.reloadStoryboard();
      await tts.applyRoles(draft);
      if (mounted && identical(tts.roles, draft)) {
        setState(
          () => _notice = result.optionalWarnings == 0
              ? '本章分镜已保存'
              : '本章分镜已保存，已忽略 ${result.optionalWarnings} 项无效的可选标注',
        );
      }
      await _reload();
    } on AiNetworkException catch (e) {
      if (valid()) setState(() => _notice = e.message);
    } on FormatException catch (error) {
      if (valid()) setState(() => _notice = '${error.message}，原朗读设置已保留');
    } catch (_) {
      if (valid()) setState(() => _notice = '未能生成或应用分镜，请重试');
    } finally {
      if (mounted) setState(() => _request = null);
    }
  }

  void _showCurrent() {
    _readGeneration++;
    setState(() {
      _selected = null;
      _cachedSource = null;
      _cachedRoles = null;
      _readingCache = false;
      _view = 0;
      _cacheSelection = false;
      _selectedCacheIds.clear();
    });
  }

  void _changeView(int view) {
    setState(() {
      _view = view;
      if (view != 2) {
        _cacheSelection = false;
        _selectedCacheIds.clear();
      }
    });
  }

  void _enterCacheSelection([String? cacheId]) {
    if (_cacheBusy || _chapters.isEmpty) return;
    setState(() {
      _cacheSelection = true;
      _selectedCacheIds.clear();
      if (cacheId != null &&
          _chapters.any((chapter) => chapter.cacheId == cacheId)) {
        _selectedCacheIds.add(cacheId);
      }
    });
  }

  void _exitCacheSelection() {
    setState(() {
      _cacheSelection = false;
      _selectedCacheIds.clear();
    });
  }

  void _toggleCacheSelection(String cacheId) {
    if (_cacheBusy || !_cacheSelection) return;
    setState(() {
      if (!_selectedCacheIds.remove(cacheId)) _selectedCacheIds.add(cacheId);
    });
  }

  void _selectCachedChapters({bool invert = false}) {
    if (_cacheBusy) return;
    final ids = _chapters.map((chapter) => chapter.cacheId).toSet();
    if (invert) ids.removeAll(_selectedCacheIds);
    setState(() {
      _selectedCacheIds
        ..clear()
        ..addAll(ids);
    });
  }

  Future<void> _deleteCachedChapters(List<StoryboardChapter> chapters) async {
    if (_cacheBusy || chapters.isEmpty) return;
    final ids = chapters.map((chapter) => chapter.cacheId).toSet();
    final batch = _cacheSelection;
    setState(() => _confirmingDelete = true);
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) => ReadAloudDialog(
        title: Text(batch ? '删除 ${ids.length} 章分镜缓存？' : '删除分镜缓存？'),
        content: Text(
          '${batch ? '将删除选中的 ${ids.length} 章分镜缓存。' : '将删除「${chapters.single.displayTitle}」的分镜缓存。'}'
          '后续章节的身体阶段将按剩余证据重新计算。正文、角色音色和手动校正会保留，当前朗读不会切章。',
        ),
        actions: [
          TextButton(
            key: const ValueKey('read-aloud-story-cache-delete-cancel'),
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey('read-aloud-story-cache-delete-confirm'),
            onPressed: () => Navigator.pop(dialog, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(dialog).colorScheme.error,
            ),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    setState(() => _confirmingDelete = false);
    if (approved != true) return;
    setState(() {
      _deletingCache = true;
      _cacheSelection = false;
      _selectedCacheIds.clear();
      _notice = null;
      _readGeneration++;
      _readingCache = false;
      // A cached preview can depend on an earlier chapter's stage evidence.
      // Drop every preview after deletion so a later visit loads fresh state.
      _selected = null;
      _cachedSource = null;
      _cachedRoles = null;
    });
    String message;
    try {
      final count = await tts.clearStoryboards(cacheIds: ids);
      message = count == 0 ? '所选分镜缓存已不存在' : '已删除 $count 章分镜缓存';
    } on StoryboardCacheDeleteException catch (error) {
      message =
          '已删除 ${error.deletedCacheIds.length} 章，'
          '${error.failedCacheIds.length} 章删除失败，请重试';
    } catch (_) {
      message = '分镜缓存操作未完全完成，请刷新检查并重试';
    }
    if (!mounted) return;
    await _reload();
    if (!mounted) return;
    setState(() {
      _deletingCache = false;
      _notice = message;
    });
  }

  Future<void> _openCached(StoryboardChapter chapter) async {
    final active = tts.roles;
    if (chapter.chapterId == active?.chapterId &&
        chapter.signature == active?.source.signature) {
      _showCurrent();
      return;
    }
    final generation = ++_readGeneration;
    setState(() {
      _selected = chapter;
      _cachedSource = null;
      _cachedRoles = null;
      _readingCache = true;
      _view = 0;
    });
    bool valid() => mounted && generation == _readGeneration && !tts.closed;
    try {
      final source = await _readLocalSource(chapter);
      if (!valid()) return;
      NarrationRoles? script;
      if (source != null && chapter.chapterId != null) {
        script = NarrationRoles(
          tts.book.bookId,
          chapter.chapterId!,
          source.text,
          active?.engine,
          position: chapter.position,
        );
        // sourceFor already verified the original text and unit coordinates.
        await script.load(previewSource: source);
        if (script.source.signature != chapter.signature ||
            script.storyboard == null) {
          script = null;
        }
        if (!valid()) return;
      }
      setState(() {
        _cachedSource = source;
        _cachedRoles = script;
      });
    } catch (_) {
      // Browsing annotations must never fetch missing text from the network.
    } finally {
      if (valid()) setState(() => _readingCache = false);
    }
  }

  Future<ChapterContent?> _localChapter(String physicalId) =>
      cachedNarrationChapter(tts.book, physicalId);

  Future<StoryboardSource?> _readLocalSource(StoryboardChapter chapter) async {
    final id = chapter.chapterId;
    if (id == null || chapter.units.isEmpty) return null;
    var physicalId = id;
    final marker = id.lastIndexOf('@');
    if (marker >= 0 && int.tryParse(id.substring(marker + 1)) != null) {
      physicalId = id.substring(0, marker);
    }
    final matches = tts.book.chapters.where(
      (item) => item.itemId == physicalId,
    );
    final title = matches.firstOrNull?.title ?? chapter.title;
    final content = await _localChapter(physicalId);
    if (content == null) return null;
    final spoken = systemTtsSpokenText(
      title,
      content.withoutLeadingTitle(title).blocks,
    ).text;
    final candidates = <String>[spoken];
    final base = chapter.position.base;
    if (base >= 0 && base < spoken.length) {
      if (base > 0) candidates.add(spoken.substring(base));
      final end = base + chapter.units.last.end;
      if (end <= spoken.length) candidates.add(spoken.substring(base, end));
    }
    for (final text in candidates) {
      final source = chapter.sourceFor(text);
      if (source != null) return source;
    }
    return null;
  }

  Future<void> _correct(NarrationRoles roles, int unit) async {
    if (!_current(roles) || _request != null) return;
    final line = roles.lines.indexWhere(
      (line) => line.start == roles.source.units[unit].start,
    );
    var name = roles.roleFor(line < 0 ? null : line);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, update) => ReadAloudDialog(
          title: const Text('校正说话人'),
          scrollable: true,
          content: TextFormField(
            key: const ValueKey('read-aloud-story-correction-name'),
            initialValue: name,
            maxLength: NarrationRoles.nameLimit,
            decoration: const InputDecoration(
              labelText: '角色名',
              helperText: '填“旁白”使用旁白音色，校正只影响本段',
            ),
            onChanged: (value) => update(() => name = value.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, ''),
              child: const Text('恢复自动'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed:
                  name.isEmpty ||
                      name.characters.length > NarrationRoles.nameLimit ||
                      name.contains(RegExp(r'[\x00-\x1f]'))
                  ? null
                  : () => Navigator.pop(dialogContext, name),
              child: const Text('保存校正'),
            ),
          ],
        ),
      ),
    );
    if (!_current(roles) || result == null) return;
    try {
      final draft = roles.draft()
        ..correctStoryboardUnit(unit, result.isEmpty ? null : result);
      await tts.applyRoles(draft);
      if (mounted && identical(tts.roles, draft)) {
        setState(() => _notice = '说话人校正已保存');
      }
    } catch (_) {
      if (mounted) setState(() => _notice = '校正保存失败，原配置已保留');
    }
  }

  bool get _backToCatalog => widget.openCatalog && _view != 2;

  void _back() {
    if (_cacheSelection) {
      _exitCacheSelection();
    } else if (_backToCatalog) {
      _changeView(2);
    } else {
      Navigator.pop(context);
    }
  }

  Widget _titleBar() {
    final palette = HomePalette.of(context);
    return ReadAloudSurfaceStyle(
      eink: palette.eink,
      liquid: widget.liquid,
      child: ReadAloudSurface(
        radius: 12,
        child: Row(
          children: [
            IconButton(
              tooltip: _cacheSelection
                  ? '退出分镜多选'
                  : _backToCatalog
                  ? '返回分镜列表'
                  : '关闭分镜',
              icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
              onPressed: _back,
            ),
            Expanded(
              child: Text(
                _view == 2
                    ? '分镜'
                    : _view == 1
                    ? '阶段时间线'
                    : _selected?.displayTitle ?? '本章分镜',
                style: TextStyle(
                  fontWeight: FontWeight.normal,
                  fontSize: 18,
                  color: palette.ink,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_view == 2 && !_cacheSelection)
              PopupMenuButton<String>(
                tooltip: '分镜管理',
                icon: const Icon(Icons.settings_outlined, size: 20),
                onSelected: (key) {
                  if (key == 'reload') unawaited(_reload());
                  if (key == 'select') _enterCacheSelection();
                  if (key == 'timeline') _changeView(1);
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'reload',
                    enabled: !_cacheBusy,
                    child: const Text('刷新分镜缓存'),
                  ),
                  PopupMenuItem(
                    value: 'select',
                    enabled: !_cacheBusy && _chapters.isNotEmpty,
                    child: const Text('批量管理'),
                  ),
                  const PopupMenuItem(value: 'timeline', child: Text('阶段时间线')),
                ],
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: tts,
    builder: (context, _) {
      final roles = tts.roles;
      if (roles == null || !roles.enabled || tts.closed) {
        return const SafeArea(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text('请在多人朗读模式下查看分镜'),
          ),
        );
      }
      return PopScope<void>(
        canPop: !_cacheSelection && !_backToCatalog,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && (_cacheSelection || _backToCatalog)) _back();
        },
        child: Column(
          children: [
            _titleBar(),
            const SizedBox(height: 8),
            if (_view != 2)
              Text(
                _selected == null ? tts.chapterTitle : '仅查看缓存，不改变当前朗读',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            if (_view != 2 || !widget.openCatalog)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final (i, label) in ['分镜明细', '阶段时间线', '本书缓存'].indexed)
                      ChoiceChip(
                        key: ValueKey('read-aloud-story-view-$i'),
                        label: Text(label),
                        selected: _view == i,
                        onSelected: (_) => _changeView(i),
                      ),
                  ],
                ),
              ),
            if (_notice != null)
              Padding(padding: const EdgeInsets.all(12), child: Text(_notice!)),
            if (_request != null || _readingCache || _deletingCache)
              HomePalette.of(context).eink
                  ? Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(_deletingCache ? '正在删除分镜缓存' : '正在读取分镜'),
                    )
                  : const LinearProgressIndicator(),
            if (_view != 2) const Divider(height: 1),
            Expanded(
              child: switch (_view) {
                1 => _timeline(roles),
                2 => _cacheList(roles),
                _ => _details(roles),
              },
            ),
          ],
        ),
      );
    },
  );

  Widget _details(NarrationRoles current) {
    final cached = _selected;
    final roles = cached == null ? current : _cachedRoles;
    final source = cached == null ? current.source : _cachedSource;
    final parts = cached == null ? current.storyboard : cached.parts;
    final selected =
        cached ??
        _chapters
            .where(
              (chapter) =>
                  chapter.chapterId == current.chapterId &&
                  chapter.signature == current.source.signature,
            )
            .firstOrNull;
    final scenes = selected?.scenes ?? const <StoryScene>[];
    final units = source?.units ?? cached?.units ?? const <StoryUnit>[];
    final sceneSource =
        '${cached?.cacheId ?? current.chapterId}:${source?.signature}:'
        '${scenes.map((scene) => '${scene.start}-${scene.end}').join(',')}';
    if (_sceneSource != sceneSource) {
      _sceneSource = sceneSource;
      _expandedSegments.clear();
      final currentUnit = cached == null
          ? units.indexWhere(
              (unit) =>
                  tts.spokenOffset >= unit.start && tts.spokenOffset < unit.end,
            )
          : -1;
      final initial =
          scenes
              .where(
                (scene) =>
                    currentUnit >= scene.start && currentUnit < scene.end,
              )
              .firstOrNull ??
          scenes.firstOrNull;
      _collapsedScenes
        ..clear()
        ..addAll(
          scenes.where((scene) => scene != initial).map((scene) => scene.start),
        );
    }
    final indices =
        units.isNotEmpty
              ? List<int>.generate(units.length, (index) => index)
              : (parts?.keys.toList() ?? <int>[])
          ..sort();
    final rows = <Object>[];
    for (final index in indices) {
      for (final scene in scenes.where((scene) => scene.start == index)) {
        rows.add(scene);
      }
      if (!scenes.any(
        (scene) =>
            _collapsedScenes.contains(scene.start) &&
            index >= scene.start &&
            index < scene.end,
      )) {
        rows.add(index);
      }
    }
    final lines = {
      if (roles != null)
        for (final (i, line) in roles.lines.indexed) line.start: i,
    };
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                cached != null
                    ? '已缓存 · ${indices.length} 段'
                    : current.storyboard == null
                    ? '本地识别 · ${indices.length} 段'
                    : '已缓存 · ${indices.length} 段',
              ),
              if (cached != null)
                TextButton(onPressed: _showCurrent, child: const Text('返回当前章')),
              if (cached == null)
                TextButton(
                  onPressed: _request != null
                      ? () => _request?.cancel()
                      : !_cacheBusy
                      ? () => _generate(current)
                      : null,
                  child: Text(
                    _request != null
                        ? '取消生成'
                        : current.storyboard == null
                        ? '生成分镜'
                        : '重新生成',
                  ),
                ),
            ],
          ),
        ),
        if (cached != null && source == null && !_readingCache)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('本地正文缺失或与分镜签名不符，仅显示标签和原文坐标。旧缓存可能没有坐标。'),
          ),
        Expanded(
          child: rows.isEmpty
              ? const Center(child: Text('本章暂无可显示的标注'))
              : ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, rowIndex) {
                    final row = rows[rowIndex];
                    if (row is StoryScene) {
                      final expanded = !_collapsedScenes.contains(row.start);
                      return Semantics(
                        expanded: expanded,
                        child: ListTile(
                          key: ValueKey('read-aloud-story-scene-${row.start}'),
                          title: Text(
                            row.title,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          subtitle: Text(
                            [
                              if (row.time.isNotEmpty) row.time,
                              if (row.location.isNotEmpty) row.location,
                              '第 ${row.start + 1}–${row.end} 段',
                            ].join(' · '),
                          ),
                          trailing: Icon(
                            expanded ? Icons.expand_less : Icons.expand_more,
                          ),
                          onTap: () => setState(() {
                            if (!_collapsedScenes.remove(row.start)) {
                              _collapsedScenes.add(row.start);
                            }
                          }),
                        ),
                      );
                    }
                    final i = row as int;
                    final unit = i < units.length ? units[i] : null;
                    final line = unit == null ? null : lines[unit.start];
                    final part = parts?[i];
                    final name = roles != null
                        ? roles.roleFor(line)
                        : part?.speaker ?? '旁白';
                    final kind = roles != null
                        ? roles.kindAt(line)
                        : part?.kind;
                    final stage = roles != null && line != null
                        ? roles.stageAt(line)
                        : part?.stage;
                    final corrected = roles?.manual.containsKey(line) == true;
                    final performance = cached != null
                        ? cached.performances[i]?.description
                        : selected?.performances[i]?.description ??
                              current.performances[i]?.description;
                    final live = cached == null;
                    final hasDetails = performance?.isNotEmpty == true;
                    final expanded = _expandedSegments.contains(i);
                    void preview() {
                      if (!_current(current) || unit == null) return;
                      tts.seekToSentence(current.chapterId, unit.start);
                      Navigator.pop(context);
                    }

                    return Semantics(
                      expanded: hasDetails ? expanded : null,
                      child: ListTile(
                        key: ValueKey('read-aloud-story-$i'),
                        selected:
                            live &&
                            unit != null &&
                            tts.spokenOffset >= unit.start &&
                            tts.spokenOffset < unit.end,
                        title: Text(
                          [
                            name,
                            if (kind == SpeechKind.thought) '心声',
                            if (kind == SpeechKind.temporary) '临时人物',
                            ?stage,
                            if (corrected) '已校正',
                          ].join(' · '),
                        ),
                        subtitle: Text(
                          [
                            source != null && unit != null
                                ? source.text
                                      .substring(unit.start, unit.end)
                                      .trim()
                                : unit == null
                                ? '第 ${i + 1} 段 · 旧缓存无坐标'
                                : '第 ${i + 1} 段 · UTF-16 ${unit.start}–${unit.end}',
                            if (expanded && hasDetails) performance,
                          ].join('\n'),
                        ),
                        trailing: live
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (unit != null && tts.canSeekSentence)
                                    IconButton(
                                      key: ValueKey(
                                        'read-aloud-story-preview-$i',
                                      ),
                                      tooltip: '从第 ${i + 1} 段开始朗读',
                                      icon: const Icon(
                                        Icons.headphones_outlined,
                                      ),
                                      onPressed: preview,
                                    ),
                                  IconButton(
                                    key: ValueKey(
                                      'read-aloud-story-correct-$i',
                                    ),
                                    tooltip: '校正第 ${i + 1} 段说话人',
                                    icon: const Icon(Icons.edit_outlined),
                                    onPressed: _request == null
                                        ? () => _correct(current, i)
                                        : null,
                                  ),
                                ],
                              )
                            : null,
                        onTap: hasDetails
                            ? () => setState(() {
                                if (!_expandedSegments.remove(i)) {
                                  _expandedSegments.add(i);
                                }
                              })
                            : null,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  bool _isCurrentCache(StoryboardChapter chapter, NarrationRoles roles) =>
      chapter.signature == roles.source.signature &&
      (chapter.chapterId == roles.chapterId ||
          chapter.chapterId == null && chapter.position == roles.position);

  Widget _cacheList(NarrationRoles roles) {
    final colors = Theme.of(context).colorScheme;
    final ordered = List<StoryboardChapter>.of(_chapters)
      ..sort((a, b) {
        final aCurrent = _isCurrentCache(a, roles);
        final bCurrent = _isCurrentCache(b, roles);
        if (aCurrent != bCurrent) return aCurrent ? -1 : 1;
        final chapter = b.position.chapter.compareTo(a.position.chapter);
        final base = b.position.base.compareTo(a.position.base);
        return chapter != 0
            ? chapter
            : base != 0
            ? base
            : a.cacheId.compareTo(b.cacheId);
      });
    final hasCurrent = ordered.any(
      (chapter) => _isCurrentCache(chapter, roles),
    );
    return Column(
      children: [
        if (_cacheSelection || !widget.openCatalog)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _cacheSelection ? '选择分镜缓存' : '本书已缓存分镜',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(
                  '${_chapters.length} 个章节 · 当前章置顶，其余倒序，不联网补正文',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (_cacheSelection)
                      TextButton(
                        key: const ValueKey(
                          'read-aloud-story-cache-selection-done',
                        ),
                        onPressed: _exitCacheSelection,
                        child: const Text('完成'),
                      )
                    else
                      TextButton.icon(
                        key: const ValueKey('read-aloud-story-cache-manage'),
                        onPressed: !_cacheBusy && _chapters.isNotEmpty
                            ? _enterCacheSelection
                            : null,
                        icon: const Icon(Icons.checklist),
                        label: const Text('批量管理'),
                      ),
                    IconButton(
                      tooltip: '刷新分镜缓存',
                      icon: const Icon(Icons.refresh),
                      onPressed: _cacheBusy ? null : _reload,
                    ),
                  ],
                ),
              ],
            ),
          ),
        Expanded(
          child: _loadingCache && _chapters.isEmpty
              ? const Center(child: Text('正在加载分镜缓存…'))
              : RefreshIndicator(
                  onRefresh: _cacheBusy ? () async {} : _reload,
                  child: ListView.builder(
                    key: const ValueKey('read-aloud-story-cache-list'),
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.only(top: 4, bottom: 16),
                    itemCount: ordered.length + (hasCurrent ? 0 : 1),
                    itemBuilder: (context, index) {
                      if (!hasCurrent && index == 0) {
                        return _cacheRow(roles, null);
                      }
                      return _cacheRow(
                        roles,
                        ordered[index - (hasCurrent ? 0 : 1)],
                      );
                    },
                  ),
                ),
        ),
        if (_cacheSelection)
          Container(
            key: const ValueKey('read-aloud-story-cache-selection-dock'),
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            decoration: BoxDecoration(
              color: colors.surfaceContainer,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: colors.outlineVariant),
            ),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '已选 ${_selectedCacheIds.length} 项',
                  key: const ValueKey('read-aloud-story-cache-selected-count'),
                ),
                TextButton(
                  key: const ValueKey('read-aloud-story-cache-select-all'),
                  onPressed: _cacheBusy || _chapters.isEmpty
                      ? null
                      : () => _selectCachedChapters(),
                  child: const Text('全选'),
                ),
                TextButton(
                  key: const ValueKey(
                    'read-aloud-story-cache-invert-selection',
                  ),
                  onPressed: _cacheBusy || _chapters.isEmpty
                      ? null
                      : () => _selectCachedChapters(invert: true),
                  child: const Text('反选'),
                ),
                PopupMenuButton<String>(
                  key: const ValueKey('read-aloud-story-cache-selection-menu'),
                  tooltip: '所选分镜操作',
                  enabled: !_cacheBusy && _selectedCacheIds.isNotEmpty,
                  icon: const Icon(Icons.more_horiz),
                  onSelected: (_) => _deleteCachedChapters([
                    for (final chapter in _chapters)
                      if (_selectedCacheIds.contains(chapter.cacheId)) chapter,
                  ]),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'delete',
                      child: Text('删除', style: TextStyle(color: colors.error)),
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _cacheRow(NarrationRoles roles, StoryboardChapter? chapter) {
    final colors = Theme.of(context).colorScheme;
    final current = chapter == null || _isCurrentCache(chapter, roles);
    final badge =
        current &&
        !_cacheSelection &&
        MediaQuery.sizeOf(context).width >= 320 &&
        MediaQuery.textScalerOf(context).scale(12) <= 17;
    final selected =
        chapter != null && _selectedCacheIds.contains(chapter.cacheId);
    final row = Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ReadAloudSurfaceStyle(
        eink: HomePalette.of(context).eink,
        liquid: widget.liquid,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: selected
                ? Border.all(color: colors.primary, width: 1.5)
                : null,
          ),
          child: ReadAloudSurface(
            radius: 12,
            child: ListTile(
              key: ValueKey(
                chapter == null
                    ? 'read-aloud-story-cache-current-uncached'
                    : 'read-aloud-story-cache-${chapter.cacheId}',
              ),
              selected: selected,
              selectedColor: colors.onSurface,
              contentPadding: const EdgeInsets.only(right: 10),
              horizontalTitleGap: 0,
              minLeadingWidth: 42,
              minTileHeight: 60,
              // Flutter may use the stacked two-line layout when its default
              // baselines overlap. It then uses padding instead of minTileHeight.
              minVerticalPadding: 11,
              leading: SizedBox(
                width: 42,
                height: 40,
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${(chapter?.position.chapter ?? roles.position.chapter) + 1}',
                      style: TextStyle(color: colors.primary, fontSize: 17),
                    ),
                  ),
                ),
              ),
              title: Text(
                chapter?.displayTitle ?? tts.chapterTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 17,
                  height: 22 / 17,
                ),
              ),
              subtitle: Text(
                '${current && !badge ? '当前章 · ' : ''}'
                '${chapter == null ? '尚未生成' : '${chapter.scenes.length} 个场景 · ${chapter.unitCount} 个片段'}'
                '${chapter != null && chapter.chapterId == null ? ' · 旧缓存' : ''}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 13,
                  height: 17 / 13,
                ),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (badge)
                    Container(
                      decoration: BoxDecoration(
                        color: colors.primaryContainer,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      child: Text(
                        '当前',
                        style: TextStyle(
                          color: colors.onPrimaryContainer,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  _cacheSelection
                      ? Checkbox(
                          key: chapter == null
                              ? const ValueKey(
                                  'read-aloud-story-cache-current-disabled',
                                )
                              : ValueKey(
                                  'read-aloud-story-cache-check-${chapter.cacheId}',
                                ),
                          value: selected,
                          onChanged: chapter == null || _cacheBusy
                              ? null
                              : (_) => _toggleCacheSelection(chapter.cacheId),
                        )
                      : chapter == null
                      ? const Icon(Icons.chevron_right)
                      : PopupMenuButton<String>(
                          key: ValueKey(
                            'read-aloud-story-cache-menu-${chapter.cacheId}',
                          ),
                          tooltip: '分镜缓存操作',
                          enabled: !_cacheBusy,
                          icon: const Icon(Icons.more_vert),
                          onSelected: (_) => _deleteCachedChapters([chapter]),
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'delete',
                              child: Text(
                                '删除',
                                style: TextStyle(color: colors.error),
                              ),
                            ),
                          ],
                        ),
                ],
              ),
              onTap: _cacheBusy
                  ? null
                  : _cacheSelection
                  ? chapter == null
                        ? null
                        : () => _toggleCacheSelection(chapter.cacheId)
                  : chapter == null
                  ? _showCurrent
                  : () => _openCached(chapter),
              onLongPress: chapter == null || _cacheBusy
                  ? null
                  : () => _enterCacheSelection(chapter.cacheId),
            ),
          ),
        ),
      ),
    );
    if (chapter == null) return row;
    return Dismissible(
      key: ValueKey('read-aloud-story-cache-swipe-${chapter.cacheId}'),
      direction: _cacheBusy || _cacheSelection
          ? DismissDirection.none
          : DismissDirection.endToStart,
      background: Container(
        alignment: AlignmentDirectional.centerEnd,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: colors.error,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Icon(Icons.delete_outline, color: colors.onError),
      ),
      confirmDismiss: (_) async {
        await _deleteCachedChapters([chapter]);
        // Persistence and a fresh cache listing own removal. A failed or
        // cancelled request restores the row instead of hiding it locally.
        return false;
      },
      child: row,
    );
  }

  Widget _timeline(NarrationRoles roles) {
    final events = StoryboardCache.timeline(
      _chapters,
      canonical: roles.canonical,
    );
    return ListView(
      children: [
        ListTile(
          title: const Text('人物阶段时间线'),
          subtitle: Text(
            '${events.length} 次阶段标注 · ${roles.stagedVoices ? '阶段音色已开启' : '阶段音色已关闭'}。手选音色优先。',
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text('按原书章节和原文位置排列。仅显示已缓存的 AI 阶段标注，未识别时沿用已有阶段。'),
        ),
        if (events.isEmpty)
          const ListTile(
            title: Text('暂无阶段变化'),
            subtitle: Text('有明确成长依据的分镜会在此显示'),
          ),
        for (final (i, event) in events.indexed)
          ListTile(
            key: ValueKey('read-aloud-story-stage-$i'),
            leading: const Icon(Icons.timeline),
            title: Text('${event.speaker} · ${event.stage}'),
            subtitle: Text(
              [
                event.chapter.displayTitle,
                if (event.hasLocation) '第 ${event.unit + 1} 段',
                if (event.hasLocation && event.offset != null)
                  'UTF-16 ${event.offset}',
                if (event.reason.isNotEmpty) event.reason,
                if (event.evidence.isNotEmpty) '依据“${event.evidence}”',
              ].join(' · '),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openCached(event.chapter),
          ),
      ],
    );
  }
}
