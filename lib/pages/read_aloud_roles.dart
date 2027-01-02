import 'dart:async';
import 'dart:convert';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/audio_preferences.dart';
import '../services/ai_reading/ai_client.dart' show AiNetworkException;
import '../services/legado_http_tts_voice.dart';
import '../services/narration_roles.dart';
import '../services/read_aloud_local_chapter.dart';
import '../services/platform_capabilities.dart';
import '../services/read_aloud_storyboard.dart' show voiceStages;
import '../services/read_aloud_casting.dart';
import '../services/reader_ai_features.dart';
import '../services/read_aloud_character_art.dart';
import '../services/system_tts.dart';
import '../services/system_tts_voice_binding.dart';
import '../widgets/home/home_design.dart';
import 'audio_read_aloud_voices.dart';
import 'read_aloud_surface.dart';
import 'read_aloud_character_art.dart';
import 'read_aloud_character_detail.dart';

/// Edits the service's existing role draft. Closing discards all edits.
Future<void> showReadAloudRoles(
  BuildContext context,
  SystemTtsPlayback tts, {
  bool liquid = true,
  int? correctLine,
}) async {
  final roles = tts.roles;
  if (roles == null || tts.closed) return;
  tts.castSession.cancel();
  try {
    final theme = Theme.of(context);
    final eink = HomePalette.of(context).eink;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Theme(
          data: theme,
          child: ReadAloudSurfaceStyle(
            eink: eink,
            liquid: liquid,
            child: _RolesDrawer(
              tts: tts,
              original: roles,
              draft: roles.draft(),
              liquid: liquid,
              correctLine: correctLine,
            ),
          ),
        ),
      ),
    );
  } finally {
    await tts.stopRoleSample();
  }
}

enum _RoleAction { add, search, assign, select, configure }

class _RolesDrawer extends StatefulWidget {
  const _RolesDrawer({
    required this.tts,
    required this.original,
    required this.draft,
    required this.liquid,
    this.correctLine,
  });

  final SystemTtsPlayback tts;
  final NarrationRoles original, draft;
  final bool liquid;
  final int? correctLine;

  @override
  State<_RolesDrawer> createState() => _RolesDrawerState();
}

class _RolesDrawerState extends State<_RolesDrawer>
    with WidgetsBindingObserver {
  NarrationRoles get script => widget.draft;
  SystemTtsPlayback get tts => widget.tts;
  final _search = TextEditingController();
  final _scroll = ScrollController();
  final _selected = <String>{};
  late final _artStore = ReadAloudCharacterArtStore.forBook(script.bookId);
  ReadAloudCharacterArtDraft? _art;
  ReaderAiRequestCancellation? _request;
  bool _busy = false, _invalidated = false, _selectionMode = false;
  bool _editing = false, _showSearch = false, _showConfiguration = false;
  final _engineLabels = <String, String>{};
  final _voiceLabels = <String, Map<String, String>>{};
  String? _message;
  bool? _autoCast;

  bool get _active =>
      mounted &&
      !_invalidated &&
      !tts.closed &&
      identical(tts.roles, widget.original) &&
      tts.speechId == script.chapterId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    tts.addListener(_sessionChanged);
    unawaited(_loadArt());
    unawaited(_loadAutoCast());
    unawaited(_loadVoiceCatalog());
    final line = widget.correctLine;
    if (line != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_active && line >= 0 && line < script.lines.length) {
          unawaited(_correct(line));
        }
      });
    }
  }

  Future<void> _loadAutoCast() async {
    try {
      final enabled = await tts.castSession.enabled();
      if (_active) setState(() => _autoCast = enabled);
    } catch (_) {
      if (_active) setState(() => _message = '自动选音授权读取失败，请重新打开。');
    }
  }

  Future<void> _changeAutoCast(bool value) async {
    if (!_active || _busy) return;
    setState(() => _busy = true);
    final session = tts.castSession;
    try {
      PortraitDestination? confirmed;
      if (value) {
        await ReaderAiFeaturesStore.instance.load();
        if (!mounted || !_active) return;
        final target = session.destination;
        if (target == null || !session.allowed) {
          _message = '请先在 AI 设置中开启本书 AI 阅读、允许云端请求，并配置角色模型。';
          return;
        }
        final accepted = await showDialog<bool>(
          context: context,
          builder: (dialog) => ReadAloudDialog(
            scrollable: true,
            title: const Text('为本书开启自动选音？'),
            content: Text(
              '多角色朗读开始或进入新章节时，将缺少音色的角色姓名、性别、声龄、简介、短台词、附近短句和候选音色目录发送至\n'
              '${target.providerId} · ${target.modelId}\n${target.baseUrl}\n\n'
              '每次请求可能收费。仅补齐空缺并自动保存，手动绑定优先。准备全书时须另行勾选本次选音。授权立即保存，可随时关闭。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              TextButton(
                key: const ValueKey('read-aloud-auto-cast-consent'),
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('同意并开启'),
              ),
            ],
          ),
        );
        if (accepted != true || !_active) return;
        confirmed = target;
      }
      await session.authorize(confirmed);
      if (_active) {
        _autoCast = value;
        _message = value ? '已授权，下次开始多角色朗读时生效。' : '已关闭本书自动选音。';
      }
    } catch (_) {
      if (_active) _message = '自动选音设置未能保存，请检查当前模型和授权。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadArt() async {
    try {
      await _artStore.load();
      if (mounted) setState(() => _art = _artStore.draft());
    } catch (_) {
      if (mounted) setState(() => _message = '角色图片配置未能读取，请关闭后重试。');
    }
  }

  Future<void> _loadVoiceCatalog() async {
    if (!supportsSystemTts) return;
    try {
      final catalog = await SystemTts.engines();
      final engines = <String>{
        if (tts.engine case final engine?)
          if (!engine.startsWith('http:')) engine,
        for (final engine in catalog.engines) engine.package,
      };
      final labels = <String, Map<String, String>>{};
      for (final engine in engines) {
        if (!_active) return;
        try {
          labels[engine] = {
            for (final voice in await SystemTts.voices(engine: engine))
              voice.name: voice.displayLabel,
          };
        } catch (_) {
          // Retain a saved identifier when an installed engine cannot list voices.
        }
      }
      if (!_active) return;
      setState(() {
        _engineLabels.addAll({
          for (final engine in catalog.engines) engine.package: engine.label,
        });
        _voiceLabels.addAll(labels);
      });
    } catch (_) {
      // Voice selection remains available if the native catalog cannot be read.
    }
  }

  void _beginEditing() {
    if (!_editing) setState(() => _editing = true);
  }

  String _voiceSummary(String? voice, String name) {
    try {
      if (HttpTtsVoiceBinding.isEncoded(voice)) {
        final binding = HttpTtsVoiceBinding.decode(voice!);
        final source = tts.httpSources
            .where((source) => source.id == binding.sourceId)
            .firstOrNull;
        if (source == null) return _label(voice, name);
        final speaker =
            source.speakers
                .where((speaker) => speaker.id == binding.toneId)
                .firstOrNull ??
            source.activeSpeaker;
        return [speaker?.name ?? '默认音色', source.name].join(' · ');
      }
      if (voice == null && name != NarrationRoles.narrator) {
        return NarrationRoles.inheritLabel(name);
      }
      if (voice == null) {
        final source = tts.effectiveHttpRule;
        if (source != null) {
          return [
            source.activeSpeaker?.name ?? '默认音色',
            source.name,
          ].join(' · ');
        }
      }
      final binding = SystemTtsVoiceBinding.isEncoded(voice)
          ? SystemTtsVoiceBinding.decode(voice!)
          : SystemTtsVoiceBinding(
              engine: tts.engine,
              voice: voice ?? tts.voice,
            );
      final engine = binding.engine ?? tts.engine;
      final label = binding.voice == null
          ? '系统默认音色'
          : _voiceLabels[engine]?[binding.voice] ?? binding.voice!;
      return [label, _engineLabels[engine] ?? engine ?? '系统朗读'].join(' · ');
    } catch (_) {
      return _label(voice, name);
    }
  }

  List<String> _voiceSummaries(String name) {
    final fixed = script.roleVoice(name);
    final stages = script.roleStageVoices(name);
    if (fixed == null && script.stagedVoices && stages.isNotEmpty) {
      return [
        for (final stage in voiceStages)
          if (stages[stage] case final voice?)
            '$stage · ${_voiceSummary(voice, name)}',
      ];
    }
    return [_voiceSummary(fixed, name)];
  }

  CharacterSilhouetteStyle get _silhouetteStyle =>
      _art?.style == null || _art!.style == CharacterSilhouetteStyle.auto
      ? bookCharacterSilhouetteStyle(
          bookId: script.bookId,
          title: tts.book.title,
        )
      : _art!.style;

  void _sessionChanged() {
    if (!_active) {
      _invalidated = true;
      _request?.cancel();
      unawaited(tts.stopRoleSample());
      if (mounted) setState(() => _message = '章节或朗读引擎已改变，请关闭后重新打开。');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      unawaited(tts.stopRoleSample());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    tts.removeListener(_sessionChanged);
    _search.dispose();
    _scroll.dispose();
    _request?.cancel();
    _art?.dispose();
    unawaited(tts.stopRoleSample());
    super.dispose();
  }

  String _label(String? voice, String name) {
    if (voice == null) return NarrationRoles.inheritLabel(name);
    try {
      return tts.roleVoiceLabel(voice);
    } catch (_) {
      return '音色配置无效，请重新选择';
    }
  }

  ReadAloudVoiceSelection? _selection(String? voice) {
    try {
      if (SystemTtsVoiceBinding.isEncoded(voice)) {
        final binding = SystemTtsVoiceBinding.decode(voice!);
        return ReadAloudVoiceSelection(
          engine: ListenEngine.system,
          systemEngine: binding.engine ?? tts.engine,
          voiceId: binding.voice ?? '',
        );
      }
      if (HttpTtsVoiceBinding.isEncoded(voice)) {
        final binding = HttpTtsVoiceBinding.decode(voice!);
        final source = tts.httpSources
            .where((s) => s.id == binding.sourceId)
            .firstOrNull;
        if (source == null) return null;
        return ReadAloudVoiceSelection(
          engine: ListenEngine.http,
          httpRule: source,
          voiceId: binding.toneId ?? '',
        );
      }
      if (voice != null) {
        return ReadAloudVoiceSelection(
          engine: ListenEngine.system,
          systemEngine: tts.engine,
          voiceId: voice,
        );
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  String _binding(ReadAloudVoiceSelection choice) =>
      choice.engine == ListenEngine.http
      ? HttpTtsVoiceBinding(
          choice.httpRule!.id,
          toneId: choice.voiceId.isEmpty ? null : choice.voiceId,
          emotionTag: choice.httpRule!.selectedEmotionTag,
        ).encode()
      : SystemTtsVoiceBinding(
          engine: choice.systemEngine,
          voice: choice.voiceId.isEmpty ? null : choice.voiceId,
        ).encode();

  Future<String?> _chooseVoice(
    BuildContext opener,
    String name,
    String? current,
  ) async {
    final choice = await showReadAloudVoicePicker(
      opener,
      tts,
      liquid: widget.liquid,
      selected: _selection(current),
      title: '$name · 发音人',
      forRole: true,
    );
    if (!_active || choice == null) return null;
    return _binding(choice);
  }

  Future<void> _pick(String name, {String? stage, BuildContext? opener}) async {
    if (!_active || _busy) return;
    _beginEditing();
    final current = stage == null
        ? script.roleVoice(name)
        : script.roleStageVoices(name)[stage];
    final choice = await _chooseVoice(
      opener ?? context,
      stage == null ? name : '$name · $stage',
      current,
    );
    if (!_active || choice == null) return;
    setState(() {
      if (stage == null) {
        script.bindVoice(name, choice);
      } else {
        script.bindStageVoice(name, stage, choice);
      }
    });
  }

  Future<void> _save() async {
    if (!_active || _busy || _request != null || _art == null) return;
    setState(() => _busy = true);
    try {
      await tts.stopRoleSample();
      if (!_active) return;
      await _art!.commit(
        apply: () async {
          if (!_active) throw StateError('章节或朗读引擎已改变');
          await tts.applyRoles(script);
          if (tts.closed || !identical(tts.roles, script)) {
            throw StateError('角色配置未应用到当前章节');
          }
        },
      );
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _message = '角色配置未能应用，请检查音源和当前章节后重试。';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _identity({String? existing}) async {
    if (!_active || _busy) return;
    _beginEditing();
    var name = existing ?? '';
    var aliases = script.aliases.keys
        .where((alias) => script.aliases[alias] == existing)
        .join('，');
    var profile = script.profiles[existing] ?? '';
    String? error;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, update) => ReadAloudDialog(
          title: Text(existing == null ? '新增角色' : '角色资料'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                key: const ValueKey('read-aloud-role-name'),
                initialValue: name,
                enabled: existing == null,
                maxLength: NarrationRoles.nameLimit,
                decoration: const InputDecoration(labelText: '角色名'),
                onChanged: (value) => name = value.trim(),
              ),
              TextFormField(
                key: const ValueKey('read-aloud-role-aliases'),
                initialValue: aliases,
                maxLength: 160,
                decoration: const InputDecoration(
                  labelText: '别名',
                  hintText: '用逗号分隔，别名全书合并到此角色',
                ),
                onChanged: (value) => aliases = value,
              ),
              TextFormField(
                key: const ValueKey('read-aloud-role-profile'),
                initialValue: profile,
                maxLength: 24,
                decoration: const InputDecoration(
                  labelText: '音色标签',
                  hintText: '如青年女声、老年男声、童声',
                ),
                onChanged: (value) => profile = value.trim(),
              ),
              if (error != null) Text(error!),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            TextButton(
              key: const ValueKey('read-aloud-role-save-identity'),
              onPressed: () {
                if (!_active) return;
                if (name.isEmpty ||
                    name.characters.length > NarrationRoles.nameLimit ||
                    name == NarrationRoles.narrator ||
                    name == NarrationRoles.fallback ||
                    existing == null && script.cast.contains(name)) {
                  update(() => error = '请使用未重复的有效角色名');
                  return;
                }
                try {
                  script.setIdentity(name, aliases, profile);
                  _art?.mergeAliases(
                    name,
                    script.aliases.keys.where(
                      (alias) => script.aliases[alias] == name,
                    ),
                  );
                  script.remembered.add(name);
                  Navigator.pop(dialogContext, true);
                } on FormatException catch (failure) {
                  update(() => error = failure.message);
                }
              },
              child: const Text('保存资料'),
            ),
          ],
        ),
      ),
    );
    if (_active && saved == true) setState(() {});
  }

  ({String text, int offset})? _portraitSource() {
    final anchor = tts.sourceAnchor;
    if (anchor == null) return null;
    return characterPortraitChapter(
      content: anchor.content,
      title: tts.chapter.title,
      sourceOffset: anchor.offset,
    );
  }

  Future<void> _details(String name) async {
    if (!_active || _busy || _art == null) return;
    _beginEditing();
    final detailTheme = Theme.of(context);
    final portraitSource = _portraitSource();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Theme(
          data: detailTheme,
          child: AnimatedBuilder(
            animation: tts,
            builder: (context, _) => StatefulBuilder(
              builder: (detailContext, update) {
                final p = HomePalette.of(detailContext);
                final ordinary =
                    name != NarrationRoles.narrator &&
                    name != NarrationRoles.fallback &&
                    name != NarrationRoles.anonymousMale &&
                    name != NarrationRoles.anonymousFemale;
                Future<void> pick({String? stage}) async {
                  await _pick(name, stage: stage, opener: detailContext);
                  if (detailContext.mounted) update(() {});
                }

                return ReadAloudCharacterDetailPage(
                  draft: _art!,
                  name: name,
                  displayName: name == NarrationRoles.fallback ? '默认对话' : name,
                  description: '${tts.book.title}\n${script.text}',
                  automaticStyle: _silhouetteStyle,
                  eink: p.eink,
                  isCurrent: () => _active && !_busy,
                  voiceLabel: _label(script.roleVoice(name), name),
                  onVoice: pick,
                  bookId: ordinary ? script.bookId : null,
                  chapterId: ordinary ? script.chapterId : null,
                  chapterTitle: tts.chapter.title,
                  chapterText: ordinary ? portraitSource?.text ?? '' : '',
                  chapterOffset: portraitSource?.offset ?? 0,
                  loadNeighbors: ordinary
                      ? () => localPortraitNeighbors(
                          tts.book,
                          script.chapterId,
                          script.position.chapter,
                        )
                      : null,
                  aliases: script.aliases.keys
                      .where((alias) => script.aliases[alias] == name)
                      .toList(),
                  session: tts,
                  controls: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Divider(color: p.line),
                      ListTile(
                        key: const ValueKey('read-aloud-role-fixed-voice'),
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          script.chapterGuest(name) ? '本章临时音色' : '全书固定音色',
                        ),
                        subtitle: Text(_label(script.roleVoice(name), name)),
                        trailing: const Icon(LucideIcons.chevron_right),
                        onTap: _active ? pick : null,
                      ),
                      TextButton(
                        key: const ValueKey('read-aloud-role-inherit'),
                        onPressed: !_active
                            ? null
                            : () {
                                if (!_active || _busy) return;
                                setState(() => script.bindVoice(name, null));
                                update(() {});
                              },
                        child: Text(NarrationRoles.inheritLabel(name)),
                      ),
                      if (ordinary && !script.chapterGuest(name)) ...[
                        Divider(color: p.line),
                        Text(
                          '阶段音色',
                          style: TextStyle(
                            color: p.ink,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '按分镜标注的年龄阶段使用音色。手动设置的全书固定音色会优先生效。',
                          style: TextStyle(
                            color: p.muted,
                            fontSize: 12,
                            height: 1.5,
                          ),
                        ),
                        for (final stage in voiceStages)
                          ListTile(
                            key: ValueKey('read-aloud-role-stage-$stage'),
                            contentPadding: EdgeInsets.zero,
                            title: Text(stage),
                            subtitle: Text(
                              script.roleStageVoices(name)[stage] == null
                                  ? '沿用全书音色'
                                  : _label(
                                      script.roleStageVoices(name)[stage],
                                      name,
                                    ),
                            ),
                            trailing:
                                script.roleStageVoices(name)[stage] == null
                                ? const Icon(LucideIcons.chevron_right)
                                : IconButton(
                                    tooltip: '清除$stage音色',
                                    onPressed: !_active
                                        ? null
                                        : () {
                                            if (!_active || _busy) return;
                                            setState(
                                              () => script.bindStageVoice(
                                                name,
                                                stage,
                                                null,
                                              ),
                                            );
                                            update(() {});
                                          },
                                    icon: const Icon(LucideIcons.x, size: 18),
                                  ),
                            onTap: _active ? () => pick(stage: stage) : null,
                          ),
                        TextButton.icon(
                          onPressed: !_active
                              ? null
                              : () async {
                                  await _identity(existing: name);
                                  if (detailContext.mounted) update(() {});
                                },
                          icon: const Icon(LucideIcons.pencil, size: 17),
                          label: const Text('编辑别名和标签'),
                        ),
                      ],
                      TextButton(
                        onPressed: () => Navigator.pop(detailContext),
                        child: const Text('完成'),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _autoAssign() async {
    if (!_active || _busy || _request != null) return;
    _beginEditing();
    setState(() => _busy = true);
    try {
      Future<Map<String, String>> loadOptions() =>
          tts.castingOptions(() => _active);

      final options = await loadOptions();
      if (!_active) return;
      final service = ReaderAiFeaturesStore.instance;
      await service.load();
      if (!mounted || !_active) return;
      final destination = service.portraitDestination(
        ReaderAiFeature.characters,
      );
      Map<String, String> currentGenders() => <String, String>{
        if (_art != null)
          for (final name in script.cast)
            if (_art![name].gender == CharacterArtGender.male)
              name: 'm'
            else if (_art![name].gender == CharacterArtGender.female)
              name: 'f',
      };
      final genders = currentGenders();
      final targets = [
        for (final t in script.castingTargets)
          ReadAloudCastTarget(
            key: t.key,
            gender: genders[t.key.name] ?? t.gender,
            voiceGenderHint: t.voiceGenderHint,
            ageBand: t.ageBand,
            profile: t.profile,
            samples: t.samples,
            context: t.context,
          ),
      ];
      var useAi = false;
      if (destination != null && targets.isNotEmpty) {
        final choice = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => ReadAloudDialog(
            scrollable: true,
            title: const Text('自动分配音色'),
            content: Text(
              'AI选音将本章缺少绑定的 ${targets.length} 个角色姓名、性别与声龄资料、每人最多三段短台词及附近短句、可选音色目录发送到 '
              '${destination.providerId} / ${destination.modelId}。服务商可能收费。只填写空缺，已手动选择的音色保持不变，结果先留在草稿。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('按标签匹配'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('发送并 AI 选音'),
              ),
            ],
          ),
        );
        if (!_active || choice == null) return;
        useAi = choice;
      }
      int assigned;
      if (useAi && destination != null) {
        final snapshot = ReadAloudCastingRequest.build(
          targets: targets,
          voices: options,
          speakers: tts.castingSpeakers,
          occupied: script.allVoices.toSet(),
        );
        final request = ReaderAiRequestCancellation();
        final signature = script.source.signature;
        final roleSnapshot = script.castingSnapshot;
        final engine = tts.engine, voice = tts.voice;
        setState(() => _request = request);
        bool valid() =>
            _active &&
            !request.isCancelled &&
            tts.engine == engine &&
            tts.voice == voice &&
            script.source.signature == signature &&
            script.castingSnapshot == roleSnapshot &&
            jsonEncode(currentGenders()) == jsonEncode(genders);
        final choices = await service.assignCastVoices(
          bookId: script.bookId,
          chapterId: script.chapterId,
          request: snapshot,
          confirmedDestination: destination,
          canSend: valid,
          cancellation: request,
        );
        if (!valid()) {
          if (_active) _message = '角色或朗读设置已变化，本次结果未应用，请重新选音。';
          return;
        }
        final latestOptions = await loadOptions();
        if (!valid()) return;
        if (jsonEncode(latestOptions) != jsonEncode(options)) {
          _message = '音色目录已变化，本次结果未应用，请重新选音。';
          return;
        }
        assigned = script.applyCastingChoices(
          choices,
          expectedSnapshot: roleSnapshot,
        );
      } else {
        assigned = script.autoAssign(options, genderOverrides: genders);
      }
      _message = assigned == 0
          ? '没有匹配的音色，请先完善年龄和性别标签。已分配音色保持不变。'
          : '已为 $assigned 个角色自动配音，请检查后应用。';
    } on AiNetworkException catch (error) {
      _message = error.message;
    } on FormatException catch (error) {
      _message = error.message;
    } catch (_) {
      _message = '音色目录读取失败，可继续手动配音。';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _request = null;
        });
      }
    }
  }

  Future<void> _batch() async {
    if (!_active || _busy || _selected.isEmpty) return;
    _beginEditing();
    final names = Set<String>.of(_selected);
    final choice = await _chooseVoice(context, '${names.length} 个角色', null);
    if (!_active || choice == null) return;
    setState(() {
      for (final name in names) {
        script.bindVoice(name, choice);
      }
      _message = '已为 ${names.length} 个角色设置固定音色，请检查后应用。';
    });
  }

  Future<void> _correct(int index) async {
    if (!_active || _busy) return;
    _beginEditing();
    var name = script.speaker(index);
    var batch = false;
    final related = script.relatedLines(index);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, update) => ReadAloudDialog(
          title: const Text('修改说话人'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                key: const ValueKey('read-aloud-role-correction-name'),
                initialValue: name,
                maxLength: NarrationRoles.nameLimit,
                decoration: const InputDecoration(
                  labelText: '角色名',
                  helperText: '填“旁白”使用旁白音色',
                ),
                onChanged: (value) => update(() => name = value.trim()),
              ),
              if (related.length > 1)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: batch,
                  onChanged: (value) => update(() => batch = value == true),
                  title: Text('一起修改本章同角色的 ${related.length} 句'),
                  subtitle: const Text('保留其他手动修改'),
                ),
            ],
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
              key: const ValueKey('read-aloud-role-correction-save'),
              onPressed:
                  name.isEmpty ||
                      name.characters.length > NarrationRoles.nameLimit
                  ? null
                  : () => Navigator.pop(dialogContext, name),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (!_active || result == null) return;
    setState(() {
      if (result.isEmpty) {
        script.manual.remove(index);
      } else {
        for (final line in batch ? related : [index]) {
          script.manual[line] = result;
        }
      }
    });
  }

  Future<void> _identify() async {
    if (!_active || _busy || _request != null) return;
    _beginEditing();
    final contexts = script.contexts;
    if (contexts.isEmpty) {
      setState(() => _message = '没有待识别的对话。');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ReadAloudDialog(
        scrollable: true,
        title: const Text('用 AI 识别说话人'),
        content: Text(
          '将本章 ${contexts.length} 句对话、附近短句及角色名和别名发送到“人物卡提取”已配置的服务商，可能产生费用。手动修改会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('发送并识别'),
          ),
        ],
      ),
    );
    if (!_active || confirmed != true) return;
    final request = ReaderAiRequestCancellation();
    setState(() => _request = request);
    try {
      final inferred = await ReaderAiFeaturesStore.instance.identifySpeakers(
        bookId: script.bookId,
        chapterId: script.chapterId,
        contexts: contexts,
        knownNames: script.speakerHints,
        cancellation: request,
      );
      if (!_active || request.isCancelled) return;
      script.inferred.addAll(inferred);
      _message = '已识别 ${inferred.length} 句，请检查后应用。';
    } catch (_) {
      if (_active && !request.isCancelled) _message = '识别失败，可继续手动修改。';
    } finally {
      if (mounted) setState(() => _request = null);
    }
  }

  Widget _roleCard(String name, HomePalette p) {
    final ordinary =
        name != NarrationRoles.narrator &&
        name != NarrationRoles.fallback &&
        name != NarrationRoles.anonymousMale &&
        name != NarrationRoles.anonymousFemale;
    final title = switch (name) {
      NarrationRoles.fallback => '默认对话',
      NarrationRoles.anonymousMale => '未具名男声',
      NarrationRoles.anonymousFemale => '未具名女声',
      _ => name,
    };
    final aliases = script.aliases.keys.where(
      (alias) => script.aliases[alias] == name,
    );
    final assigned = script.roleVoice(name) != null;
    final stages = script.roleStageVoices(name).length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        selected: ordinary && _selected.contains(name),
        button: true,
        child: ReadAloudSurface(
          radius: 12,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey('read-aloud-role-$name'),
              onLongPress: ordinary && _active && !_busy
                  ? () => setState(() {
                      _selectionMode = true;
                      _selected.add(name);
                    })
                  : null,
              onTap: !_active || _busy || _selectionMode && !ordinary
                  ? null
                  : () {
                      if (_selectionMode) {
                        setState(() {
                          _selected.contains(name)
                              ? _selected.remove(name)
                              : _selected.add(name);
                        });
                      } else {
                        unawaited(_details(name));
                      }
                    },
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 70),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                  child: Row(
                    children: [
                      if (name == NarrationRoles.narrator &&
                          _art?[name].avatarPath == null)
                        CircleAvatar(
                          radius: 20,
                          backgroundColor: p.eink
                              ? Colors.white
                              : const Color(0xffa184e8),
                          foregroundColor: p.eink ? Colors.black : Colors.white,
                          child: Text(
                            '旁',
                            style: TextStyle(
                              color: p.eink ? Colors.black : Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        )
                      else
                        ReadAloudCharacterAvatar(
                          name: title,
                          art: _art?[name] ?? const ReadAloudCharacterArt(),
                          style: _silhouetteStyle,
                          eink: p.eink,
                          size: 40,
                        ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: TextStyle(
                                color: p.eink
                                    ? p.ink
                                    : p.ink.withValues(alpha: .88),
                                fontSize: 16,
                              ),
                            ),
                            for (final summary in _voiceSummaries(name)) ...[
                              const SizedBox(height: 2),
                              Text(
                                summary,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.muted,
                                  fontSize: 14,
                                  height: 18 / 14,
                                ),
                              ),
                            ],
                            if (ordinary) ...[
                              const SizedBox(height: 4),
                              Text(
                                [
                                  if (assigned)
                                    script.roleVoiceAutomatic(name)
                                        ? '自动分配'
                                        : '手动固定'
                                  else if (stages > 0)
                                    '阶段配音'
                                  else
                                    '待分配',
                                  ?script.profileLabel(name),
                                  if (stages > 0) '$stages 个阶段音色',
                                  if (aliases.isNotEmpty)
                                    '别名 ${aliases.join('、')}',
                                ].join(' · '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: p.muted, fontSize: 11),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (_selectionMode && ordinary)
                        Checkbox(
                          value: _selected.contains(name),
                          onChanged: !_active
                              ? null
                              : (value) => setState(() {
                                  value == true
                                      ? _selected.add(name)
                                      : _selected.remove(name);
                                }),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.only(left: 6, right: 4),
                          child: Icon(
                            Icons.chevron_right_rounded,
                            color: p.muted,
                            size: 20,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _chooseAction(_RoleAction action) {
    switch (action) {
      case _RoleAction.add:
        unawaited(_identity());
      case _RoleAction.search:
        setState(() {
          _showSearch = !_showSearch;
          if (!_showSearch) _search.clear();
        });
      case _RoleAction.assign:
        unawaited(_autoAssign());
      case _RoleAction.select:
        setState(() {
          _selectionMode = !_selectionMode;
          _selected.clear();
        });
      case _RoleAction.configure:
        setState(() {
          _showConfiguration = !_showConfiguration;
          if (_showConfiguration) _editing = true;
        });
        if (_showConfiguration) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
          });
        }
    }
  }

  Widget _toolbar(HomePalette p, bool busy) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    child: ReadAloudSurface(
      radius: 12,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Row(
          children: [
            IconButton(
              key: const ValueKey('read-aloud-roles-close'),
              tooltip: _selectionMode ? '退出多选' : '返回朗读',
              onPressed: _busy
                  ? null
                  : () {
                      if (_selectionMode) {
                        setState(() {
                          _selectionMode = false;
                          _selected.clear();
                        });
                      } else {
                        Navigator.pop(context);
                      }
                    },
              icon: Icon(
                Icons.arrow_back_ios_new_rounded,
                size: 22,
                color: p.ink,
              ),
            ),
            Expanded(
              child: Text(
                _selectionMode ? '选择角色' : '角色朗读',
                style: TextStyle(color: p.ink, fontSize: 18),
              ),
            ),
            if (_selectionMode)
              TextButton(
                onPressed: () => setState(() {
                  _selectionMode = false;
                  _selected.clear();
                }),
                child: const Text('完成'),
              )
            else
              PopupMenuButton<_RoleAction>(
                key: const ValueKey('read-aloud-roles-menu'),
                tooltip: '角色菜单',
                icon: Icon(Icons.grid_view_rounded, size: 20, color: p.ink),
                onSelected: _chooseAction,
                itemBuilder: (_) => [
                  PopupMenuItem(
                    key: const ValueKey('read-aloud-roles-add'),
                    value: _RoleAction.add,
                    enabled: !busy,
                    child: const Text('新增角色'),
                  ),
                  PopupMenuItem(
                    value: _RoleAction.search,
                    child: Text(_showSearch ? '收起搜索' : '搜索角色'),
                  ),
                  PopupMenuItem(
                    key: const ValueKey('read-aloud-roles-auto'),
                    value: _RoleAction.assign,
                    enabled: !busy,
                    child: const Text('自动分配音色'),
                  ),
                  PopupMenuItem(
                    value: _RoleAction.select,
                    enabled: !busy,
                    child: const Text('批量配音'),
                  ),
                  PopupMenuItem(
                    key: const ValueKey('read-aloud-roles-configure'),
                    value: _RoleAction.configure,
                    child: Text(_showConfiguration ? '收起配音设置' : '配音设置与说话人校正'),
                  ),
                ],
              ),
          ],
        ),
      ),
    ),
  );

  Widget _configuration(HomePalette p, bool busy) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SwitchListTile(
        key: const ValueKey('read-aloud-roles-enabled'),
        contentPadding: EdgeInsets.zero,
        title: Text('本书启用多角色', style: TextStyle(color: p.ink)),
        subtitle: Text(
          '配置全书通用，点击应用后生效。试听会暂停正文。',
          style: TextStyle(color: p.muted, fontSize: 12),
        ),
        value: script.enabled,
        onChanged: busy
            ? null
            : (value) => setState(() => script.enabled = value),
      ),
      SwitchListTile(
        key: const ValueKey('read-aloud-roles-auto-cast'),
        contentPadding: EdgeInsets.zero,
        title: Text('本书 AI 自动选音', style: TextStyle(color: p.ink)),
        subtitle: Text(
          tts.castSession.message ?? '多角色朗读时补齐缺失音色。可能收费，授权单独保存。',
          style: TextStyle(color: p.muted, fontSize: 12),
        ),
        value: _autoCast == true,
        onChanged: busy || _autoCast == null ? null : _changeAutoCast,
      ),
      _roleCard(NarrationRoles.fallback, p),
      _roleCard(NarrationRoles.anonymousMale, p),
      _roleCard(NarrationRoles.anonymousFemale, p),
      if (_art != null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('剪影风格（本书）', style: TextStyle(color: p.ink)),
              Text(
                _art!.style == CharacterSilhouetteStyle.auto
                    ? '自动 · ${_silhouetteStyle.label}'
                    : _art!.style.label,
                style: TextStyle(color: p.muted, fontSize: 12),
              ),
              DropdownButton<CharacterSilhouetteStyle>(
                key: const ValueKey('read-aloud-silhouette-style'),
                isExpanded: true,
                value: _art!.style,
                items: [
                  for (final style in CharacterSilhouetteStyle.values)
                    DropdownMenuItem(value: style, child: Text(style.label)),
                ],
                onChanged: busy
                    ? null
                    : (value) {
                        if (value != null) {
                          setState(() => _art!.setStyle(value));
                        }
                      },
              ),
            ],
          ),
        ),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '本章对话 · ${script.lines.length}',
            style: TextStyle(color: p.ink, fontWeight: FontWeight.w600),
          ),
          TextButton(
            key: const ValueKey('read-aloud-roles-identify'),
            onPressed: busy || script.lines.isEmpty ? null : _identify,
            child: const Text('AI 识别说话人'),
          ),
        ],
      ),
      for (final (index, line) in script.lines.indexed)
        ListTile(
          key: ValueKey('read-aloud-role-line-$index'),
          contentPadding: EdgeInsets.zero,
          title: Text(
            script.text.substring(line.start, line.end),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.ink, fontSize: 14),
          ),
          subtitle: Text(
            [
              script.speaker(index),
              ?script.stageAt(index),
              if (script.manual.containsKey(index))
                '手动'
              else if (script.inferred.containsKey(index))
                'AI',
            ].join(' · '),
            style: TextStyle(color: p.muted),
          ),
          trailing: Icon(LucideIcons.pencil, size: 17, color: p.muted),
          onTap: busy ? null : () => _correct(index),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final busy = _busy || _request != null || !_active || _art == null;
    final query = _search.text.trim().toLowerCase();
    final names = script.cast
        .where(
          (name) =>
              name != NarrationRoles.fallback &&
              name != NarrationRoles.anonymousMale &&
              name != NarrationRoles.anonymousFemale,
        )
        .where(
          (name) => [
            name,
            script.profileLabel(name) ?? '',
            ...script.aliases.keys.where(
              (alias) => script.aliases[alias] == name,
            ),
          ].join(' ').toLowerCase().contains(query),
        )
        .toList();
    return PopScope<void>(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _selectionMode) {
          setState(() {
            _selectionMode = false;
            _selected.clear();
          });
        }
      },
      child: Scaffold(
        key: const ValueKey('read-aloud-roles-drawer'),
        backgroundColor: p.canvas,
        body: ReadAloudPageBackdrop(
          child: SafeArea(
            child: Column(
              children: [
                _toolbar(p, busy),
                if (_showSearch)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                    child: TextField(
                      key: const ValueKey('read-aloud-role-search'),
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(color: p.ink),
                      decoration: InputDecoration(
                        hintText: '搜索角色、别名、标签',
                        isDense: true,
                        prefixIcon: Icon(LucideIcons.search, color: p.muted),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                Expanded(
                  child: ListView(
                    key: const PageStorageKey('read-aloud-role-list'),
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
                    children: [
                      _roleCard(NarrationRoles.narrator, p),
                      if (_showConfiguration) _configuration(p, busy),
                      for (final name in names) _roleCard(name, p),
                      if (names.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            query.isEmpty ? '还没有配音角色。' : '没有匹配的角色。',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: p.muted,
                              fontSize: 15,
                              height: 21 / 15,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (_selectionMode)
                  Wrap(
                    alignment: WrapAlignment.center,
                    children: [
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => setState(() => _selected.addAll(names)),
                        child: const Text('全选'),
                      ),
                      TextButton(
                        onPressed: busy || _selected.isEmpty ? null : _batch,
                        child: Text('选择音色 (${_selected.length})'),
                      ),
                    ],
                  ),
                if (_request != null)
                  TextButton(
                    onPressed: _request!.cancel,
                    child: const Text('取消 AI 请求'),
                  ),
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 4,
                    ),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _message!,
                        style: TextStyle(color: p.ink, fontSize: 12),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                if (_editing || _showConfiguration || _selectionMode)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextButton(
                            onPressed: _busy
                                ? null
                                : () => Navigator.pop(context),
                            child: const Text('取消'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton(
                            key: const ValueKey('read-aloud-roles-apply'),
                            onPressed: busy ? null : _save,
                            child: Text(_busy ? '处理中' : '应用配置'),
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
    );
  }
}
