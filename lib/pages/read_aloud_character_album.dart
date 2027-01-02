import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/ai_reading/ai_client.dart';
import '../services/ai_reading/ai_settings.dart';
import '../services/read_aloud_character_art.dart';
import '../services/reader_ai_features.dart';
import '../widgets/ai_reading/ai_ui.dart';
import '../widgets/home/home_archive.dart' show einkCoverFilter;
import 'ai_reading/settings/ai_settings_page.dart';
import 'read_aloud_character_art.dart';
import 'read_aloud_image_size_picker.dart';
import 'read_aloud_portrait_styles.dart';
import 'read_aloud_surface.dart';

typedef CharacterPortraitGenerator =
    Future<Uint8List> Function(
      String prompt,
      bool confirmedOverBudget,
      ReaderAiRequestCancellation cancellation,
    );

typedef CharacterPortraitReferenceGenerator =
    Future<Uint8List> Function({
      required String prompt,
      required String styleId,
      required String? imageSizeKey,
      required Uint8List? reference,
      required bool confirmedOverBudget,
      required ReaderAiRequestCancellation cancellation,
    });

typedef CharacterPortraitLookExtractor =
    Future<CharacterPortraitLook> Function(
      ReaderAiRequestCancellation cancellation,
      Future<bool> Function(String message) confirmBudget,
    );

class ReadAloudCharacterAlbum extends StatefulWidget {
  const ReadAloudCharacterAlbum({
    super.key,
    required this.draft,
    required this.name,
    required this.style,
    required this.eink,
    required this.isCurrent,
    required this.onImport,
    required this.onCrop,
    this.bookId,
    this.chapterId,
    this.onBusyChanged,
    this.generator,
    this.referenceGenerator,
    this.extractor,
    this.pickReplacement,
    this.imagePreparer = prepareCharacterImage,
    this.referencePreparer = prepareCharacterReference,
    this.inputBusy = false,
    this.chapterTitle = '',
    this.chapterText = '',
    this.chapterOffset = 0,
    this.loadNeighbors,
    this.aliases = const [],
  });
  final ReadAloudCharacterArtDraft draft;
  final String name;
  final CharacterSilhouetteStyle style;
  final bool eink;
  final bool Function() isCurrent;
  final VoidCallback onImport;
  final ValueChanged<String> onCrop;
  final String? bookId, chapterId;
  final ValueChanged<bool>? onBusyChanged;
  final CharacterPortraitGenerator? generator;
  final CharacterPortraitReferenceGenerator? referenceGenerator;
  final CharacterPortraitLookExtractor? extractor;
  final Future<Uint8List?> Function()? pickReplacement;
  final Future<Uint8List> Function(Uint8List) imagePreparer, referencePreparer;
  final bool inputBusy;
  final String chapterText, chapterTitle;
  final int chapterOffset;
  final PortraitNeighborLoader? loadNeighbors;
  final List<String> aliases;
  @override
  State<ReadAloudCharacterAlbum> createState() =>
      _ReadAloudCharacterAlbumState();
}

class _ReadAloudCharacterAlbumState extends State<ReadAloudCharacterAlbum> {
  ReaderAiRequestCancellation? _request;
  bool _busy = false;
  String? _error;
  String _operation = '生成立绘';
  String _styleId = '', _suggestedTitle = '';
  String? _imageSizeKey;
  String? _referenceId;
  bool _referenceExplicit = false, _referenceSupported = false;
  bool _referenceExpanded = false;
  bool get _current => mounted && widget.isCurrent();
  bool get _injected =>
      widget.generator != null || widget.referenceGenerator != null;

  CharacterPortraitImage? get _reference {
    final art = widget.draft[widget.name];
    return art.portraits
        .where(
          (image) => _referenceExplicit
              ? image.id == _referenceId
              : _referenceSupported && image.path == art.portraitPath,
        )
        .firstOrNull;
  }

  @override
  void initState() {
    super.initState();
    if (_injected) {
      _referenceSupported = true;
    } else if (widget.bookId != null) {
      unawaited(_loadSettings());
    }
  }

  @override
  void didUpdateWidget(covariant ReadAloudCharacterAlbum oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.isCurrent()) _request?.cancel();
  }

  Future<void> _loadSettings() async {
    try {
      final features = ReaderAiFeaturesStore.instance;
      await features.load();
      if (!_current) return;
      final route = features.route(ReaderAiFeature.scene);
      final style = features.portraitStyleId(widget.bookId!);
      setState(() {
        _styleId = portraitStyles.containsKey(style) ? style : '';
        _imageSizeKey =
            features.portraitImageSizeKey(widget.bookId!) ??
            features.scenePreferences(widget.bookId!).imageSizeKey;
        _referenceSupported = _supportsReference(route);
      });
    } catch (_) {
      if (mounted) setState(() => _error = '立绘 AI 设置未能读取，手动编辑和本地导入仍可使用。');
    }
  }

  bool _supportsReference(ReaderAiFeatureRoute route) =>
      aiImageSupportsReference(
        resolveAiImageProtocol(
          AiSettingsStore.instance.provider(route.providerId)?.baseUrl ?? '',
          route.imageProtocol,
        ),
        route.modelId,
      );

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  void _working(bool value) {
    if (!mounted) return;
    setState(() => _busy = value);
    widget.onBusyChanged?.call(value);
  }

  Future<T> _awaitRequest<T>(
    Future<T> pending,
    ReaderAiRequestCancellation request,
  ) => Future.any([
    pending,
    request.abortTrigger.then<T>(
      (_) => throw const AiNetworkException('REQUEST_ABORTED', '请求已停止'),
    ),
  ]);

  Future<void> _edit(CharacterPortraitImage? image) async {
    if (_busy || widget.inputBusy || !_current) return;
    final title = TextEditingController(text: image?.title ?? '');
    final prompt = TextEditingController(
      text: image?.prompt ?? widget.draft[widget.name].imagePrompt,
    );
    final description = TextEditingController(text: image?.description ?? '');
    var nextTitle = title.text, nextPrompt = prompt.text;
    var nextDescription = description.text;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AiDialogHost(
        onDispose: () {
          title.dispose();
          prompt.dispose();
          description.dispose();
        },
        builder: (dialog, _) => ReadAloudDialog(
          title: Text(image == null ? '人物立绘提示词' : '立绘资料'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (image != null)
                TextField(
                  key: const ValueKey('read-aloud-portrait-title'),
                  controller: title,
                  maxLength: 80,
                  decoration: const InputDecoration(labelText: '图片标题'),
                ),
              if (image != null)
                TextField(
                  key: const ValueKey('read-aloud-portrait-description'),
                  controller: description,
                  minLines: 2,
                  maxLines: 5,
                  maxLength: 8000,
                  decoration: const InputDecoration(labelText: '造型描述'),
                ),
              TextField(
                key: const ValueKey('read-aloud-portrait-prompt'),
                controller: prompt,
                minLines: 3,
                maxLines: 8,
                maxLength: image == null ? 8000 : 24000,
                decoration: InputDecoration(
                  labelText: image == null ? '人物造型描述' : '完整生成提示词',
                  hintText: '描述年龄、外貌、服饰、姿态和画面风格',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('read-aloud-portrait-edit-save'),
              onPressed: () {
                nextTitle = title.text;
                nextPrompt = prompt.text;
                nextDescription = description.text;
                Navigator.pop(dialog, true);
              },
              child: const Text('保存到草稿'),
            ),
          ],
        ),
      ),
    );
    if (_current && accepted == true) {
      if (image == null) {
        widget.draft.set(
          widget.name,
          widget.draft[widget.name].copyWith(imagePrompt: nextPrompt.trim()),
        );
      } else {
        widget.draft.updatePortrait(
          widget.name,
          image.id,
          title: nextTitle,
          prompt: nextPrompt,
          description: nextDescription,
        );
      }
    }
  }

  Future<void> _remove(CharacterPortraitImage image) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => ReadAloudDialog(
        title: const Text('从相册移除立绘？'),
        content: Text(
          '将移除“${image.title.isEmpty ? '未命名立绘' : image.title}”。角色管理取消时会保留原图片，应用配置后才删除不再使用的文件。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (_current && !_busy && accepted == true) {
      widget.draft.removePortrait(widget.name, image.id);
    }
  }

  Future<void> _replace(CharacterPortraitImage image) async {
    if (_busy || widget.inputBusy || !_current) return;
    final request = _request = ReaderAiRequestCancellation();
    _operation = '替换立绘';
    _working(true);
    setState(() => _error = null);
    try {
      final Uint8List? bytes;
      final picker = widget.pickReplacement;
      if (picker != null) {
        bytes = await picker();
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
        if (file == null || !_current || request.isCancelled) return;
        if (await file.length() > ReadAloudCharacterArtStore.maxImageBytes) {
          throw const FormatException('请选择不超过 32 MB 的图片');
        }
        bytes = await file.readAsBytes();
      }
      if (bytes == null || !_current || request.isCancelled) return;
      await widget.draft.replacePortrait(
        widget.name,
        image.id,
        bytes,
        shouldKeep: () => _current && !request.isCancelled,
      );
    } catch (error) {
      if (_current && !request.isCancelled) {
        setState(() {
          _error = error is FormatException
              ? error.message.toString()
              : '立绘未能替换，原有图片已保留。';
        });
      }
    } finally {
      if (identical(_request, request)) _request = null;
      _working(false);
    }
  }

  Future<void> _preview(CharacterPortraitImage image) => showDialog<void>(
    context: context,
    builder: (dialog) => ReadAloudDialog(
      title: Text(image.title.isEmpty ? '人物立绘' : image.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: MediaQuery.sizeOf(dialog).height * .44,
            child: InteractiveViewer(
              minScale: 1,
              maxScale: 5,
              child: ReadAloudCharacterPortrait(
                art: ReadAloudCharacterArt(portraitPath: image.path),
                style: widget.style,
                eink: widget.eink,
              ),
            ),
          ),
          if (image.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: SelectableText(image.description),
            ),
          if (image.prompt.isNotEmpty)
            ExpansionTile(
              title: const Text('查看完整提示词'),
              children: [SelectableText(image.prompt)],
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('关闭'),
        ),
      ],
    ),
  );

  Future<void> _extract() async {
    if (_busy ||
        widget.inputBusy ||
        !_current ||
        widget.bookId == null ||
        widget.chapterId == null ||
        widget.chapterText.trim().isEmpty) {
      return;
    }
    var destination = '已配置的文字服务';
    PortraitDestination? confirmedDestination;
    try {
      if (widget.extractor == null) {
        final features = ReaderAiFeaturesStore.instance;
        await features.load();
        if (!_current) return;
        final route = features.route(ReaderAiFeature.characters);
        final settings = AiSettingsStore.instance;
        final provider = settings.provider(route.providerId);
        if (provider == null || route.modelId.trim().isEmpty) {
          await _configure(feature: ReaderAiFeature.characters);
          return;
        }
        destination = '${provider.host}，模型 ${route.modelId}';
        confirmedDestination = features.portraitDestination(
          ReaderAiFeature.characters,
        );
        if (confirmedDestination == null) {
          setState(() => _error = '文字提供商或模型配置已改变，请重新打开造型提取设置。');
          return;
        }
      }
      if (!mounted || !_current) return;
      final prompt = widget.draft[widget.name].imagePrompt;
      final hasReference = _reference != null;
      var nearby = const <PortraitNeighbor>[];
      var includeNeighbors = false;
      var unavailable = false;
      if (widget.loadNeighbors != null && widget.extractor == null) {
        try {
          nearby = portraitExcerpts(await widget.loadNeighbors!(), [
            widget.name,
            ...widget.aliases,
          ]);
        } catch (error) {
          unavailable = true;
          debugPrint('Portrait context unavailable: ${error.runtimeType}');
        }
      }
      if (!mounted || !_current || _busy || widget.inputBusy) return;
      final styles = {
        for (final entry in portraitTemplates.entries)
          entry.key: entry.value.label,
      };
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialog) => ReadAloudDialog(
          title: const Text('从本章提取角色造型？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '将角色名“${widget.name}”、别名、章节标题、本章完整正文${!hasReference && prompt.trim().isNotEmpty ? '和现有造型描述' : ''}发送至 $destination。当前朗读位置用于定位场景。'
                '${hasReference ? '本次仅提取服饰、发式和状态，稳定容貌由参考图保持，文字服务不会收到图片。' : '会保留已有稳定容貌，仅采纳有原文依据的变化。'}'
                '长章节可能分次请求，缺少原文引句时可能补问一次，服务商可能逐次收费。结果先展示描述及原文依据，确认后才更新草稿。',
              ),
              if (widget.extractor == null)
                const Text('附上内置画风名称供推荐，推荐结果可单独选择。'),
              if (unavailable) const Text('本机相邻章节暂时无法读取，本次只用本章。'),
              if (nearby.isNotEmpty)
                StatefulBuilder(
                  builder: (_, update) => CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    key: const ValueKey('read-aloud-portrait-neighbors'),
                    title: const Text('附上本机相邻章节摘录'),
                    subtitle: Text(
                      [
                        for (final n in nearby)
                          '${n.relative < 0 ? '前章' : '后章'}《${n.title}》${n.text.runes.length} 字',
                      ].join('\n'),
                    ),
                    value: includeNeighbors,
                    onChanged: (v) =>
                        update(() => includeNeighbors = v == true),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('read-aloud-portrait-extract-confirm'),
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('发送并提取'),
            ),
          ],
        ),
      );
      if (!_current || accepted != true) return;
      final request = _request = ReaderAiRequestCancellation();
      _operation = '提取本章造型';
      _working(true);
      setState(() => _error = null);
      try {
        Future<bool> confirmBudget(String message) async {
          if (!mounted || !_current || request.isCancelled) return false;
          return showAiBudgetDialog(context, message);
        }

        final look =
            await (widget.extractor?.call(request, confirmBudget) ??
                ReaderAiFeaturesStore.instance.extractCharacterLook(
                  neighbors: includeNeighbors ? nearby : const [],
                  styles: styles,
                  bookId: widget.bookId!,
                  chapterId: widget.chapterId!,
                  name: widget.name,
                  chapterTitle: widget.chapterTitle,
                  text: widget.chapterText,
                  offset: widget.chapterOffset.clamp(
                    0,
                    widget.chapterText.length,
                  ),
                  aliases: widget.aliases,
                  prompt: prompt,
                  hasReference: hasReference,
                  confirmedDestination: confirmedDestination,
                  cancellation: request,
                  confirmBudget: confirmBudget,
                ));
        if (!mounted || !_current || request.isCancelled) return;
        final suggestion = look.styleId;
        var useStyle = false;
        final use = await showDialog<bool>(
          context: context,
          builder: (dialog) => ReadAloudDialog(
            title: Text(look.title.isEmpty ? '本章造型及依据' : look.title),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(look.clicked ? '当前朗读场景' : '本章明确造型'),
                const SizedBox(height: 12),
                SelectableText(look.description),
                if (suggestion != null &&
                    styles.containsKey(suggestion) &&
                    suggestion != _styleId)
                  StatefulBuilder(
                    builder: (_, update) => CheckboxListTile(
                      key: const ValueKey(
                        'read-aloud-portrait-recommended-style',
                      ),
                      contentPadding: EdgeInsets.zero,
                      title: Text('同时采用推荐画风 · ${styles[suggestion]}'),
                      value: useStyle,
                      onChanged: (v) => update(() => useStyle = v == true),
                    ),
                  ),
                const SizedBox(height: 16),
                const Text('原文依据'),
                for (final quote in look.quotes)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: SelectableText('“$quote”'),
                  ),
                const SizedBox(height: 12),
                const Text('采用后只更新本次生成草稿，原相册和已保存配置保持不变。'),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('保留原描述'),
              ),
              FilledButton(
                key: const ValueKey('read-aloud-portrait-look-accept'),
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('采用造型描述'),
              ),
            ],
          ),
        );
        if (!_current || request.isCancelled || use != true) return;
        widget.draft.set(
          widget.name,
          widget.draft[widget.name].copyWith(imagePrompt: look.description),
        );
        _suggestedTitle = look.title;
        if (useStyle &&
            suggestion != null &&
            portraitStyles.containsKey(suggestion)) {
          _styleId = suggestion;
        }
      } on AiNetworkException catch (error) {
        if (_current && !request.isCancelled) {
          setState(() => _error = error.message);
        }
      } catch (_) {
        if (_current && !request.isCancelled) {
          setState(() => _error = '本章造型未能提取，手写描述和原有相册已保留。');
        }
      } finally {
        if (identical(_request, request)) _request = null;
        _working(false);
      }
    } catch (_) {
      if (_current) setState(() => _error = '文字 AI 设置未能读取，手写描述仍可使用。');
    }
  }

  Future<void> _configure({
    ReaderAiFeature feature = ReaderAiFeature.scene,
  }) async {
    if (_busy || widget.inputBusy || !_current) return;
    try {
      final features = ReaderAiFeaturesStore.instance;
      await features.load();
      if (!mounted || !_current) return;
      final settings = AiSettingsStore.instance;
      final route = features.route(feature);
      var providerId = settings.provider(route.providerId)?.id;
      var imageProtocol = route.imageProtocol;
      final model = TextEditingController(text: route.modelId);
      final size = TextEditingController(text: _imageSizeKey ?? '');
      var nextModel = model.text;
      var nextSize = size.text;
      final action = await showDialog<String>(
        context: context,
        builder: (dialog) => AiDialogHost(
          onDispose: () {
            model.dispose();
            size.dispose();
          },
          builder: (dialog, update) => ReadAloudDialog(
            title: Text(feature == ReaderAiFeature.scene ? '立绘生成设置' : '造型提取设置'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  feature == ReaderAiFeature.scene
                      ? '复用场景插图的图像提供商与模型。API Key、上传授权和预算在 AI 设置中管理。'
                      : '复用人物卡提取的文字提供商与模型。API Key、正文上传授权和预算在 AI 设置中管理。',
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: const ValueKey('read-aloud-portrait-provider'),
                  initialValue: providerId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: feature == ReaderAiFeature.scene
                        ? '图像提供商'
                        : '文字提供商',
                  ),
                  items: [
                    for (final provider in settings.providers)
                      DropdownMenuItem(
                        value: provider.id,
                        child: Text(
                          provider.label,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => update(() => providerId = value),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('read-aloud-portrait-model'),
                  controller: model,
                  onChanged: (_) => update(() {}),
                  decoration: InputDecoration(
                    labelText: feature == ReaderAiFeature.scene
                        ? '图像模型 ID'
                        : '文字模型 ID',
                  ),
                ),
                if (feature == ReaderAiFeature.scene) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<AiImageProtocol>(
                    key: const ValueKey('read-aloud-portrait-protocol'),
                    initialValue: imageProtocol,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: '图像接口协议',
                      helperText:
                          '自动识别官方端点。代理地址可手选原生协议。原生图像请求按 NG 设置至少 300 秒超时，可随时取消。',
                      helperMaxLines: 3,
                    ),
                    items: [
                      for (final protocol in AiImageProtocol.values)
                        DropdownMenuItem(
                          value: protocol,
                          child: Text(protocol.label),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) update(() => imageProtocol = value);
                    },
                  ),
                  const SizedBox(height: 12),
                  ReadAloudImageSizePicker(
                    controller: size,
                    baseUrl: settings.provider(providerId)?.baseUrl ?? '',
                    model: model.text,
                    protocol: imageProtocol,
                  ),
                ],
                TextButton(
                  onPressed: () => Navigator.pop(dialog, 'settings'),
                  child: const Text('打开 AI 设置'),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: providerId == null
                    ? null
                    : () {
                        nextModel = model.text.trim();
                        nextSize = size.text.trim();
                        Navigator.pop(dialog, 'save');
                      },
                child: const Text('保存'),
              ),
            ],
          ),
        ),
      );
      if (_current && action == 'save') {
        if (nextModel.isEmpty) {
          setState(() => _error = '请填写模型 ID。');
        } else {
          await features.saveRoute(
            feature,
            route.copyWith(
              providerId: providerId,
              modelId: nextModel,
              imageProtocol: imageProtocol,
            ),
          );
          if (feature == ReaderAiFeature.scene && widget.bookId != null) {
            await features.savePortraitImageSize(widget.bookId!, nextSize);
            if (_current) {
              setState(() {
                _imageSizeKey = nextSize;
                _referenceSupported = _supportsReference(
                  features.route(ReaderAiFeature.scene),
                );
              });
            }
          }
        }
      } else if (mounted && _current && action == 'settings') {
        await Navigator.of(
          context,
        ).push<void>(MaterialPageRoute(builder: (_) => const AiSettingsPage()));
        if (_current) await _loadSettings();
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'AI 配置未能读取或保存，请在 AI 设置中检查。');
    }
  }

  Future<void> _generate() async {
    if (_busy ||
        widget.inputBusy ||
        !_current ||
        widget.bookId == null ||
        widget.chapterId == null) {
      return;
    }
    final description = widget.draft[widget.name].imagePrompt.trim();
    if (description.isEmpty) {
      await _edit(null);
      return;
    }
    String destination = '已配置的图像服务';
    PortraitDestination? confirmedDestination;
    AiImageProtocol? confirmedImageProtocol;
    if (!_injected) {
      try {
        await ReaderAiFeaturesStore.instance.load();
        if (!_current) return;
        final route = ReaderAiFeaturesStore.instance.route(
          ReaderAiFeature.scene,
        );
        final provider = AiSettingsStore.instance.provider(route.providerId);
        if (provider == null || route.modelId.trim().isEmpty) {
          await _configure();
          return;
        }
        destination = '${provider.host}，模型 ${route.modelId}';
        confirmedDestination = ReaderAiFeaturesStore.instance
            .portraitDestination(ReaderAiFeature.scene);
        confirmedImageProtocol = route.imageProtocol;
        if (confirmedDestination == null) {
          setState(() => _error = '图像提供商或模型配置已改变，请重新打开 AI 生成设置。');
          return;
        }
        _referenceSupported = _supportsReference(route);
      } catch (_) {
        if (mounted) setState(() => _error = 'AI 配置未能读取，请先配置图像服务。');
        return;
      }
    }
    if (!mounted || !_current) return;
    final referenceImage = _reference;
    if (referenceImage != null && !_referenceSupported) {
      setState(() => _error = '当前模型不支持参考图，请切换模型或明确选择“不使用参考图”。');
      return;
    }
    final styleId = portraitStyles.containsKey(_styleId) ? _styleId : '';
    final imageSizeKey = _imageSizeKey;
    final gender = switch (widget.draft[widget.name].gender) {
      CharacterArtGender.male => '男',
      CharacterArtGender.female => '女',
      CharacterArtGender.unknown => '',
    };
    final prompt = characterPortraitPrompt(
      name: widget.name,
      gender: gender,
      description: description,
      styleId: styleId,
      hasReference: referenceImage != null,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => ReadAloudDialog(
        title: const Text('生成角色立绘？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '将角色名“${widget.name}”、以下完整提示词${referenceImage == null ? '' : '及所选参考图“${referenceImage.title.isEmpty ? '未命名立绘' : referenceImage.title}”'}发送至 $destination。不会附带章节原文。服务商可能收费，生成结果先预览，采用后才进入角色草稿。',
            ),
            const SizedBox(height: 12),
            Text(
              '画风 ${portraitStyles[styleId]?.label ?? '不附加画风'} · 尺寸 ${imageSizeKey?.isNotEmpty == true ? imageSizeKey : '跟随提供商'}',
            ),
            const Text(
              '立绘按完整像素保存，支持模型返回的 3K、4K 图片。预览长边最多 2048 像素，单张保存上限 32 MiB。',
              key: ValueKey('read-aloud-portrait-confirm-resolution-limit'),
            ),
            if (referenceImage != null)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  '参考图以所选协议的原生格式上传，OpenAI 兼容协议使用 images/edits。上传副本长边最多 2048 像素且不超过 8 MiB，原相册完整像素保留。若服务不支持，会报告错误，不会自动取消参考图。',
                ),
              ),
            const SizedBox(height: 12),
            SelectableText(prompt),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('read-aloud-portrait-generate-confirm'),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('确认生成'),
          ),
        ],
      ),
    );
    if (!_current || confirmed != true) return;
    _operation = '生成立绘';
    _working(true);
    setState(() => _error = null);
    Uint8List? reference, candidateBytes;
    ReaderAiRequestCancellation? attempt;
    String? candidateTitle, candidateError;
    var regenerate = true;

    Future<Uint8List?> requestCandidate() async {
      final request = _request = ReaderAiRequestCancellation();
      attempt = request;
      try {
        if (referenceImage != null && reference == null) {
          reference = await _awaitRequest(() async {
            try {
              final file = File(referenceImage.path);
              if (await file.length() >
                  ReadAloudCharacterArtStore.maxImageBytes) {
                throw const FormatException('参考原图超过 32 MiB，请重新导入较小图片');
              }
              request.throwIfCancelled();
              final bytes = await file.readAsBytes();
              request.throwIfCancelled();
              return await widget.referencePreparer(bytes);
            } on FileSystemException {
              throw const AiNetworkException(
                'REFERENCE_UNREADABLE',
                '所选参考图无法读取，请重新选择或明确选择不使用参考图。未发送生成请求。',
              );
            }
          }(), request);
          if (!_current || request.isCancelled) return null;
        }

        Future<Uint8List> generate(bool overBudget) {
          final response =
              widget.referenceGenerator?.call(
                prompt: prompt,
                styleId: styleId,
                imageSizeKey: imageSizeKey,
                reference: reference,
                confirmedOverBudget: overBudget,
                cancellation: request,
              ) ??
              widget.generator?.call(description, overBudget, request) ??
              ReaderAiFeaturesStore.instance.generateCharacterPortrait(
                bookId: widget.bookId!,
                chapterId: widget.chapterId!,
                name: widget.name,
                gender: gender,
                prompt: description,
                reference: reference,
                styleId: styleId,
                imageSizeKey: imageSizeKey ?? '',
                confirmedDestination: confirmedDestination,
                confirmedImageProtocol: confirmedImageProtocol,
                confirmedPrompt: prompt,
                confirmedOverBudget: overBudget,
                cancellation: request,
              );
          // Cancellation restores an existing candidate immediately, including
          // when an injected or remote provider delivers a late response.
          return _awaitRequest(response, request);
        }

        Uint8List bytes;
        try {
          bytes = await generate(false);
        } on AiNetworkException catch (error) {
          if (error.code != 'BUDGET_CONFIRM' ||
              !mounted ||
              !_current ||
              request.isCancelled) {
            rethrow;
          }
          final accepted = await showAiBudgetDialog(context, error.message);
          if (!_current || !accepted || request.isCancelled) return null;
          bytes = await generate(true);
        }
        if (!_current || request.isCancelled) return null;
        bytes = await _awaitRequest(widget.imagePreparer(bytes), request);
        if (!_current || request.isCancelled) return null;
        if (!_injected) {
          try {
            await ReaderAiFeaturesStore.instance.savePortraitStyle(
              widget.bookId!,
              styleId,
            );
          } catch (_) {
            if (_current) {
              setState(() => _error = '本书画风记忆未能保存，已生成的候选图仍可预览和采用。');
            }
          }
        }
        return !_current || request.isCancelled ? null : bytes;
      } finally {
        if (identical(_request, request)) _request = null;
      }
    }

    try {
      while (_current) {
        if (regenerate) {
          try {
            final bytes = await requestCandidate();
            if (!_current) return;
            if (bytes != null) {
              candidateBytes = bytes;
              candidateError = null;
            } else if (candidateBytes == null) {
              return;
            } else {
              candidateError = '已取消重新生成，上一张候选图已保留。';
            }
          } catch (error) {
            if (!_current) return;
            if (candidateBytes == null) {
              if (attempt?.isCancelled != true) {
                setState(() => _error = _generationError(error));
              }
              return;
            }
            candidateError = attempt?.isCancelled == true
                ? '已取消重新生成，上一张候选图已保留。'
                : '${_generationError(error)} 上一张候选图已保留。';
          }
        }
        final bytes = candidateBytes;
        if (bytes == null) return;
        final choice = await _candidate(
          bytes,
          description,
          prompt,
          initialTitle: candidateTitle,
          error: candidateError,
        );
        if (!_current || choice == null) return;
        candidateTitle = choice.title;
        regenerate = choice.regenerate;
        if (regenerate) continue;
        try {
          final adoption = _request = ReaderAiRequestCancellation();
          try {
            await _awaitRequest(
              widget.draft.addPortrait(
                widget.name,
                bytes,
                title: choice.title,
                description: description,
                prompt: prompt,
                shouldKeep: () => _current && !adoption.isCancelled,
              ),
              adoption,
            );
          } finally {
            if (identical(_request, adoption)) _request = null;
          }
          return;
        } catch (error) {
          if (!_current) return;
          candidateError =
              error is AiNetworkException && error.code == 'REQUEST_ABORTED'
              ? '已取消保存，候选立绘已保留。'
              : error is FormatException
              ? error.message.toString()
              : '候选立绘未能保存。图片仍保留在此预览中，可重试采用或舍弃，不会重复请求图像服务。';
        }
      }
    } finally {
      _working(false);
    }
  }

  String _generationError(Object error) => switch (error) {
    AiNetworkException() => error.message,
    FormatException() => error.message.toString(),
    FileSystemException() => '候选图片未能保存，原有相册已保留。',
    _ => '立绘未能生成或保存，原有相册已保留。',
  };

  Future<({bool regenerate, String title})?> _candidate(
    Uint8List bytes,
    String description,
    String prompt, {
    String? initialTitle,
    String? error,
  }) async {
    final title = TextEditingController(
      text:
          initialTitle ??
          (_suggestedTitle.isEmpty
              ? '${widget.name}立绘 ${widget.draft[widget.name].portraits.length + 1}'
              : _suggestedTitle),
    );
    Widget picture = Image(
      image: ResizeImage(
        MemoryImage(bytes),
        width: 2048,
        height: 2048,
        policy: ResizeImagePolicy.fit,
      ),
      fit: BoxFit.contain,
      semanticLabel: '${widget.name}生成候选立绘',
    );
    if (widget.eink) {
      picture = ColorFiltered(colorFilter: einkCoverFilter, child: picture);
    }
    return showDialog<({bool regenerate, String title})>(
      context: context,
      builder: (dialog) => AiDialogHost(
        onDispose: title.dispose,
        builder: (dialog, _) => ReadAloudDialog(
          title: const Text('预览生成的立绘'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: MediaQuery.sizeOf(dialog).height * .40,
                child: InteractiveViewer(
                  minScale: 1,
                  maxScale: 5,
                  child: picture,
                ),
              ),
              TextField(
                key: const ValueKey('read-aloud-portrait-candidate-title'),
                controller: title,
                maxLength: 80,
                decoration: const InputDecoration(labelText: '立绘标题'),
              ),
              SelectableText(description),
              ExpansionTile(
                title: const Text('查看完整提示词'),
                children: [SelectableText(prompt)],
              ),
              const Text('采用后加入草稿，应用配置后保存。重新生成可能再次收费，失败或取消时保留当前候选图。'),
              if (error != null)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(dialog).colorScheme.error),
                ),
            ],
          ),
          actions: [
            TextButton(
              key: const ValueKey('read-aloud-portrait-candidate-discard'),
              onPressed: () => Navigator.pop(dialog),
              child: const Text('舍弃候选'),
            ),
            TextButton(
              key: const ValueKey('read-aloud-portrait-candidate-regenerate'),
              onPressed: () => Navigator.pop(dialog, (
                regenerate: true,
                title: title.text.trim(),
              )),
              child: const Text('重新生成'),
            ),
            FilledButton(
              key: const ValueKey('read-aloud-portrait-candidate-accept'),
              onPressed: () => Navigator.pop(dialog, (
                regenerate: false,
                title: title.text.trim(),
              )),
              child: const Text('采用到相册草稿'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _referencePicker(bool enabled) {
    final art = widget.draft[widget.name];
    final reference = _reference;
    if (art.portraits.isEmpty) return const SizedBox();
    final colors = Theme.of(context).colorScheme;
    Widget thumbnail(CharacterPortraitImage image, double width) => SizedBox(
      width: width,
      child: ReadAloudCharacterPortrait(
        art: art.copyWith(portraitPath: image.path),
        style: widget.style,
        eink: widget.eink,
      ),
    );
    void choose(String? id) => setState(() {
      _referenceExplicit = true;
      _referenceId = id;
      _referenceExpanded = false;
    });
    Widget choice(CharacterPortraitImage? image) {
      final selected = image?.id == reference?.id;
      return Semantics(
        button: true,
        selected: selected,
        label: image == null
            ? '不使用参考图'
            : '使用${image.title.isEmpty ? '未命名立绘' : image.title}作为参考图',
        child: InkWell(
          key: ValueKey('read-aloud-portrait-reference-${image?.id ?? 'none'}'),
          onTap: enabled && (image == null || _referenceSupported)
              ? () => choose(image?.id)
              : null,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: 112,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? colors.primary : colors.outlineVariant,
                width: selected ? 2 : 1,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 112,
                  child: image == null
                      ? const Center(
                          child: Icon(LucideIcons.image_off, size: 32),
                        )
                      : thumbnail(image, 76),
                ),
                const SizedBox(height: 6),
                Text(
                  image == null
                      ? '不使用参考图'
                      : image.title.isEmpty
                      ? '未命名立绘'
                      : image.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (image?.path == art.portraitPath && image != null)
                  const Text('封面'),
                if (selected) const Icon(LucideIcons.check, size: 18),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          key: const ValueKey('read-aloud-portrait-reference-toggle'),
          contentPadding: EdgeInsets.zero,
          leading: reference == null
              ? const Icon(LucideIcons.image_off)
              : thumbnail(reference, 38),
          title: const Text('参考图'),
          subtitle: Text(
            reference == null
                ? '不使用参考图'
                : reference.title.isEmpty
                ? '未命名立绘'
                : reference.title,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (reference != null)
                IconButton(
                  key: const ValueKey('read-aloud-portrait-reference-preview'),
                  tooltip: '预览参考图',
                  onPressed: enabled ? () => _preview(reference) : null,
                  icon: const Icon(LucideIcons.expand, size: 19),
                ),
              Icon(
                _referenceExpanded
                    ? LucideIcons.chevron_up
                    : LucideIcons.chevron_down,
              ),
            ],
          ),
          onTap: enabled
              ? () => setState(() => _referenceExpanded = !_referenceExpanded)
              : null,
        ),
        if (!_referenceSupported)
          Text(
            reference == null
                ? '当前模型未声明参考图支持。可在 AI 生成设置中切换支持图片编辑的模型。'
                : '当前模型不支持所选参考图。请切换模型或明确选择不使用参考图。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        if (_referenceExpanded)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: choice(null),
                  ),
                  for (final image in art.portraits)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: choice(image),
                    ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _generationOptions(bool enabled) {
    final selectedStyle = portraitStyles.containsKey(_styleId) ? _styleId : '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        InputDecorator(
          decoration: const InputDecoration(labelText: '本书立绘画风'),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              key: const ValueKey('read-aloud-portrait-style'),
              isExpanded: true,
              isDense: true,
              value: selectedStyle,
              items: [
                const DropdownMenuItem(value: '', child: Text('不附加画风')),
                for (final entry in portraitStyles.entries)
                  DropdownMenuItem(
                    value: entry.key,
                    child: Text(
                      entry.value.label,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: enabled
                  ? (value) {
                      if (value != null) setState(() => _styleId = value);
                    }
                  : null,
            ),
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const ValueKey('read-aloud-portrait-manage-styles'),
            onPressed: enabled
                ? () async {
                    await showPortraitStyleManager(context);
                    if (_current) {
                      setState(() {
                        if (!portraitStyles.containsKey(_styleId)) {
                          _styleId = '';
                        }
                      });
                    }
                  }
                : null,
            child: const Text('管理画风'),
          ),
        ),
        Text(
          '生成成功后记住本书画风 · 尺寸 ${_imageSizeKey?.isNotEmpty == true ? _imageSizeKey : '跟随提供商'}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        Text(
          '立绘按完整像素保存，支持模型返回的 3K、4K 图片。预览长边最多 2048 像素，单张保存上限 32 MiB。',
          key: const ValueKey('read-aloud-portrait-resolution-limit'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        _referencePicker(enabled),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.draft,
    builder: (context, _) {
      final art = widget.draft[widget.name];
      final enabled = !_busy && !widget.inputBusy && widget.isCurrent();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 12),
          Text(
            '立绘相册 · ${art.portraits.length} 张',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          if (art.portraits.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('可导入本地图片，或手写人物造型后生成立绘。'),
            ),
          for (final image in art.portraits)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    button: true,
                    label: '预览${image.title.isEmpty ? '人物立绘' : image.title}',
                    child: InkWell(
                      key: ValueKey('read-aloud-portrait-preview-${image.id}'),
                      onTap: enabled ? () => _preview(image) : null,
                      child: SizedBox(
                        width: 72,
                        child: ReadAloudCharacterPortrait(
                          art: ReadAloudCharacterArt(portraitPath: image.path),
                          style: widget.style,
                          eink: widget.eink,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          image.title.isEmpty ? '未命名立绘' : image.title,
                          key: ValueKey(
                            'read-aloud-portrait-title-${image.id}',
                          ),
                        ),
                        if (image.path == art.portraitPath) const Text('当前封面'),
                        if (image.description.isNotEmpty ||
                            image.prompt.isNotEmpty)
                          Text(
                            image.description.isEmpty
                                ? image.prompt
                                : image.description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        Wrap(
                          spacing: 4,
                          children: [
                            TextButton(
                              key: ValueKey(
                                'read-aloud-portrait-cover-${image.id}',
                              ),
                              onPressed:
                                  enabled && image.path != art.portraitPath
                                  ? () => widget.draft.selectPortrait(
                                      widget.name,
                                      image.id,
                                    )
                                  : null,
                              child: const Text('设为封面'),
                            ),
                            TextButton(
                              key: ValueKey(
                                'read-aloud-portrait-edit-${image.id}',
                              ),
                              onPressed: enabled ? () => _edit(image) : null,
                              child: const Text('资料'),
                            ),
                            if (image.description.isNotEmpty ||
                                image.prompt.isNotEmpty)
                              TextButton(
                                key: ValueKey(
                                  'read-aloud-portrait-use-${image.id}',
                                ),
                                onPressed: enabled
                                    ? () {
                                        final description =
                                            image.description.isEmpty
                                            ? image.prompt
                                            : image.description;
                                        if (description.characters.length >
                                            8000) {
                                          setState(
                                            () => _error =
                                                '这张图片尚未填写造型描述，请先打开“资料”补充 8000 字以内的造型描述。',
                                          );
                                          return;
                                        }
                                        widget.draft.set(
                                          widget.name,
                                          art.copyWith(
                                            imagePrompt: description,
                                          ),
                                        );
                                        setState(() {
                                          _suggestedTitle = image.title;
                                          if (_referenceSupported) {
                                            _referenceExplicit = true;
                                            _referenceId = image.id;
                                          }
                                        });
                                      }
                                    : null,
                                child: const Text('沿用造型'),
                              ),
                            TextButton(
                              onPressed: enabled
                                  ? () => widget.onCrop(image.path)
                                  : null,
                              child: const Text('裁剪头像'),
                            ),
                            TextButton(
                              key: ValueKey(
                                'read-aloud-portrait-replace-${image.id}',
                              ),
                              onPressed: enabled ? () => _replace(image) : null,
                              child: const Text('替换图片'),
                            ),
                            TextButton(
                              key: ValueKey(
                                'read-aloud-portrait-remove-${image.id}',
                              ),
                              onPressed: enabled ? () => _remove(image) : null,
                              child: const Text('移除'),
                            ),
                            if (art.portraits.length > 1) ...[
                              IconButton(
                                key: ValueKey(
                                  'read-aloud-portrait-earlier-${image.id}',
                                ),
                                tooltip: '向前移动',
                                onPressed:
                                    enabled && image != art.portraits.first
                                    ? () => widget.draft.movePortrait(
                                        widget.name,
                                        image.id,
                                        -1,
                                      )
                                    : null,
                                icon: const Icon(
                                  LucideIcons.arrow_left,
                                  size: 17,
                                ),
                              ),
                              IconButton(
                                key: ValueKey(
                                  'read-aloud-portrait-later-${image.id}',
                                ),
                                tooltip: '向后移动',
                                onPressed:
                                    enabled && image != art.portraits.last
                                    ? () => widget.draft.movePortrait(
                                        widget.name,
                                        image.id,
                                        1,
                                      )
                                    : null,
                                icon: const Icon(
                                  LucideIcons.arrow_right,
                                  size: 17,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          if (widget.bookId != null && widget.chapterId != null)
            _generationOptions(enabled),
          Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                onPressed: enabled ? widget.onImport : null,
                icon: const Icon(LucideIcons.image_plus, size: 16),
                label: const Text('添加立绘'),
              ),
              TextButton(
                key: const ValueKey('read-aloud-portrait-prompt-edit'),
                onPressed: enabled ? () => _edit(null) : null,
                child: Text(art.imagePrompt.isEmpty ? '编辑生成提示词' : '修改生成提示词'),
              ),
              if (widget.bookId != null && widget.chapterId != null) ...[
                if (widget.chapterText.trim().isNotEmpty)
                  TextButton.icon(
                    key: const ValueKey('read-aloud-portrait-extract'),
                    onPressed: enabled ? _extract : null,
                    icon: const Icon(LucideIcons.book_open, size: 16),
                    label: const Text('提取本章造型'),
                  ),
                TextButton(
                  onPressed: enabled ? _configure : null,
                  child: const Text('AI 生成设置'),
                ),
                TextButton.icon(
                  key: const ValueKey('read-aloud-portrait-generate'),
                  onPressed: enabled ? _generate : null,
                  icon: const Icon(LucideIcons.sparkles, size: 16),
                  label: const Text('AI 生成立绘'),
                ),
              ],
            ],
          ),
          if (_busy)
            Row(
              children: [
                Expanded(child: Text('正在$_operation…')),
                TextButton(
                  key: const ValueKey('read-aloud-portrait-generate-stop'),
                  onPressed: () => _request?.cancel(),
                  child: Text(_operation == '替换立绘' ? '取消替换' : '停止请求'),
                ),
              ],
            ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      );
    },
  );
}
