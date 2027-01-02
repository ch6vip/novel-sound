import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/audio_preferences.dart';
import '../services/legado_http_tts_rule.dart';
import '../services/legado_http_tts_store.dart';
import '../services/legado_http_tts_voice.dart';
import '../services/platform_capabilities.dart';
import '../services/system_tts.dart';
import '../services/system_tts_voice_binding.dart';
import '../widgets/home/home_design.dart';
import 'audio_read_aloud_background.dart';
import 'read_aloud_voice_parameters.dart';
import 'read_aloud_voice_selection.dart';
import 'read_aloud_surface.dart';

export 'read_aloud_voice_selection.dart';

/// The caller owns applying, persisting and transferring the selected engine.
Future<ReadAloudVoiceSelection?> showReadAloudVoicePicker(
  BuildContext context,
  SystemTtsPlayback tts, {
  bool liquid = true,
  ReadAloudVoiceSelection? selected,
  String title = '发音人',
  bool forRole = false,
}) => _showPicker(
  context,
  tts,
  liquid: liquid,
  allowEngineSwitch: true,
  selected: selected,
  title: title,
  forRole: forRole,
);

/// Compatibility for callers which can apply only the active engine's voice.
Future<String?> showReadAloudVoices(
  BuildContext context,
  SystemTtsPlayback tts, {
  bool liquid = true,
}) async => (await _showPicker(
  context,
  tts,
  liquid: liquid,
  allowEngineSwitch: false,
))?.voiceId;

Future<ReadAloudVoiceSelection?> _showPicker(
  BuildContext context,
  SystemTtsPlayback tts, {
  required bool liquid,
  required bool allowEngineSwitch,
  ReadAloudVoiceSelection? selected,
  String title = '发音人',
  bool forRole = false,
}) async {
  if (tts.closed) return null;
  final key = GlobalKey<_ReadAloudVoicesState>();
  try {
    return await showModalBottomSheet<ReadAloudVoiceSelection>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => readAloudDrawerScope(
        sheetContext,
        eink: HomePalette.of(sheetContext).eink,
        liquid: liquid,
        builder: (_) => _ReadAloudVoices(
          key: key,
          tts: tts,
          liquid: liquid,
          allowEngineSwitch: allowEngineSwitch,
          selected: selected,
          title: title,
          forRole: forRole,
        ),
      ),
    );
  } finally {
    final state = key.currentState;
    if (state != null) {
      state._invalidated = true;
      await state._stopSample(update: false);
    } else {
      await tts.stopRoleSample();
    }
  }
}

enum _Gender { male, female, unknown }

class _VoiceChoice {
  const _VoiceChoice({
    required this.selection,
    required this.title,
    required this.detail,
    required this.preview,
    this.network = false,
    this.language = '未知',
    this.gender = _Gender.unknown,
  });
  final ReadAloudVoiceSelection selection;
  final String title, detail, preview, language;
  final bool network;
  final _Gender gender;
  bool matches(String query) =>
      '$title $detail ${selection.voiceId}'.toLowerCase().contains(query);
}

class _VoiceGroup {
  _VoiceGroup({required this.label, required this.defaultVoice})
    : voices = [defaultVoice];
  final String label;
  final _VoiceChoice defaultVoice;
  List<_VoiceChoice> voices;
  bool loading = false;
  bool loaded = false;
  String? error;
  String get key => defaultVoice.selection.sourceKey;
}

class _ReadAloudVoices extends StatefulWidget {
  const _ReadAloudVoices({
    super.key,
    required this.tts,
    required this.liquid,
    required this.allowEngineSwitch,
    required this.selected,
    required this.title,
    required this.forRole,
  });
  final SystemTtsPlayback tts;
  final bool liquid, allowEngineSwitch, forRole;
  final String title;
  final ReadAloudVoiceSelection? selected;
  @override
  State<_ReadAloudVoices> createState() => _ReadAloudVoicesState();
}

class _ReadAloudVoicesState extends State<_ReadAloudVoices>
    with WidgetsBindingObserver {
  SystemTtsPlayback get tts => widget.tts;
  final _search = TextEditingController();
  final _pager = PageController();
  final _parameterStore = ReadAloudVoiceParameterStore();
  final _parameters = <String, ReadAloudVoiceParameters?>{};
  final _lists = <String, ScrollController>{};
  final _languages = <String>{};
  final _genders = <_Gender>{};
  List<_VoiceGroup> _groups = [];
  late final String _chapter, _text;
  String? _initialSourceKey;
  int _page = 0, _catalogSerial = 0;
  bool _loading = true,
      _filters = false,
      _invalidated = false,
      _choosing = false;
  String? _sample, _nativeSampleId, _message;
  int _previewSerial = 0;
  Timer? _sampleTimeout;
  StreamSubscription<dynamic>? _sampleEvents;

  bool get _active =>
      mounted && !_invalidated && !tts.closed && tts.speechId == _chapter;
  String get _selectedVoice =>
      widget.selected?.voiceId ??
      (tts.isHttpTts ? tts.httpVoiceId : tts.voice ?? '');
  bool _selected(_VoiceChoice voice) =>
      voice.selection.sourceKey == _initialSourceKey &&
      voice.selection.voiceId == _selectedVoice;

  @override
  void initState() {
    super.initState();
    _chapter = tts.speechId;
    _text = tts.spokenText;
    WidgetsBinding.instance.addObserver(this);
    tts.addListener(_sessionChanged);
    LegadoHttpTtsStore.instance.addListener(_sourcesChanged);
    unawaited(_loadCatalog());
  }

  _VoiceGroup _systemGroup(String? engine, String label) => _VoiceGroup(
    label: label,
    defaultVoice: _VoiceChoice(
      selection: ReadAloudVoiceSelection(
        engine: ListenEngine.system,
        systemEngine: engine,
        voiceId: '',
      ),
      title: '系统默认音色',
      detail: '跟随此系统引擎的默认音色',
      preview: SystemTtsVoiceBinding(engine: engine).encode(),
    ),
  );

  _VoiceGroup _httpGroup(LegadoHttpTtsRule rule) {
    final group = _VoiceGroup(
      label: rule.name,
      defaultVoice: _VoiceChoice(
        selection: ReadAloudVoiceSelection(
          engine: ListenEngine.http,
          httpRule: rule,
          voiceId: '',
        ),
        title: '规则默认音色',
        detail: '跟随 ${rule.name} 的默认音色',
        preview: HttpTtsVoiceBinding(
          rule.id,
          emotionTag: rule.selectedEmotionTag,
        ).encode(),
        network: true,
      ),
    );
    group.voices = [
      group.defaultVoice,
      for (final speaker in rule.speakers)
        _VoiceChoice(
          selection: ReadAloudVoiceSelection(
            engine: ListenEngine.http,
            httpRule: rule,
            voiceId: speaker.id,
          ),
          title: speaker.name,
          detail: [rule.name, ?speaker.group, ...speaker.tags].join(' · '),
          preview: HttpTtsVoiceBinding(
            rule.id,
            toneId: speaker.id,
            emotionTag: rule.selectedEmotionTag,
          ).encode(),
          network: true,
          language: _languageFromTags([?speaker.group, ...speaker.tags]),
          gender: _genderFromTags(speaker.tags),
        ),
    ];
    group.loaded = true;
    return group;
  }

  Future<void> _loadCatalog() async {
    final serial = ++_catalogSerial;
    final previous = _groups.isEmpty ? null : _groups[_page].key;
    setState(() {
      _loading = true;
      _message = null;
    });
    try {
      await _stopSample();
      if (!_active || serial != _catalogSerial) return;
      await LegadoHttpTtsStore.instance.load();
      final nativeGroups = <_VoiceGroup>[];
      String? defaultEngine;
      if (supportsSystemTts) {
        try {
          final catalog = await SystemTts.engines();
          defaultEngine = catalog.defaultEngine;
          final seen = <String>{};
          for (final engine in catalog.engines) {
            if (seen.add(engine.package)) {
              nativeGroups.add(_systemGroup(engine.package, engine.label));
            }
          }
        } catch (_) {
          // Some Android engines omit their installed-engine directory while
          // still supporting the active engine's real voice query.
          if (_active) _message = '无法读取系统引擎列表，可继续使用当前引擎或刷新重试。';
        }
        final package =
            (!tts.isHttpTts ? tts.engine : defaultEngine) ?? defaultEngine;
        if (!nativeGroups.any(
          (group) => group.defaultVoice.selection.systemEngine == package,
        )) {
          nativeGroups.insert(0, _systemGroup(package, '当前系统朗读引擎'));
        }
        if (!tts.isHttpTts) _initialSourceKey = 'system:${package ?? ""}';
      }
      if (tts.isHttpTts) _initialSourceKey = 'http:${tts.httpRule!.id}';
      if (widget.selected != null) {
        _initialSourceKey = widget.selected!.sourceKey;
      }
      final rules = <String, LegadoHttpTtsRule>{
        for (final rule in LegadoHttpTtsStore.instance.rules) rule.id: rule,
      };
      if (tts.httpRule case final active?) {
        rules.putIfAbsent(active.id, () => active);
      }
      var groups = [
        ...nativeGroups,
        for (final rule in rules.values) _httpGroup(rule),
      ];
      if (!widget.allowEngineSwitch) {
        groups = groups
            .where((group) => group.key == _initialSourceKey)
            .toList();
      }
      final first = groups.indexWhere(
        (group) => group.key == _initialSourceKey,
      );
      if (first > 0) groups.insert(0, groups.removeAt(first));
      if (!_active || serial != _catalogSerial) return;
      final requested = groups.indexWhere((group) => group.key == previous);
      setState(() {
        _groups = groups;
        _page = requested < 0 ? 0 : requested;
        _loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_active && _pager.hasClients) _pager.jumpToPage(_page);
      });
      if (groups.isNotEmpty) await _loadGroup(groups[_page]);
    } catch (_) {
      if (!_active || serial != _catalogSerial) return;
      setState(() {
        _loading = false;
        _message = '发音人目录读取失败，请刷新重试。';
      });
    }
  }

  Future<void> _loadGroup(_VoiceGroup group) async {
    if (!_active ||
        group.loading ||
        (group.loaded &&
            group.defaultVoice.selection.engine == ListenEngine.system)) {
      return;
    }
    group.loading = true;
    setState(() {});
    try {
      final selection = group.defaultVoice.selection;
      if (selection.engine == ListenEngine.system) {
        final native = await SystemTts.voices(engine: selection.systemEngine);
        group.voices = [
          group.defaultVoice,
          for (final voice in native)
            _VoiceChoice(
              selection: ReadAloudVoiceSelection(
                engine: ListenEngine.system,
                systemEngine: selection.systemEngine,
                voiceId: voice.name,
              ),
              title: voice.label.trim().isEmpty ? voice.name : voice.label,
              detail: [
                voice.locale,
                voice.network ? '在线音色' : '本地音色',
              ].where((part) => part.isNotEmpty).join(' · '),
              preview: SystemTtsVoiceBinding(
                engine: selection.systemEngine,
                voice: voice.name,
              ).encode(),
              network: voice.network,
              language: _languageLabel(voice.locale),
            ),
        ];
      }
      for (final voice in group.voices) {
        final key = voice.selection.key;
        if (!_parameters.containsKey(key)) {
          _parameters[key] = await _parameterStore.read(key);
        }
      }
      if (!_active || !_groups.contains(group)) return;
      setState(() {
        group.loaded = true;
        group.error = null;
      });
    } catch (_) {
      if (_active && _groups.contains(group)) {
        setState(() => group.error = '发音人目录读取失败，请刷新重试。');
      }
    } finally {
      group.loading = false;
      if (_active && _groups.contains(group)) setState(() {});
    }
  }

  void _sessionChanged() {
    if (!mounted) return;
    if (tts.closed || tts.speechId != _chapter || tts.spokenText != _text) {
      if (_invalidated) return;
      _invalidated = true;
      unawaited(_stopSample());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.isCurrentOf(context) == true) {
          Navigator.of(context).pop();
        }
      });
    } else if (tts.wantPlay && _sample != null) {
      unawaited(_stopSample());
    } else {
      setState(() {});
    }
  }

  void _sourcesChanged() {
    if (!mounted || _invalidated || _sample == null) return;
    unawaited(_stopSample());
    setState(() => _message = '音源目录已变化，试听已停止。请刷新后重试。');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(_stopSample());
  }

  Future<void> _stopSample({bool update = true}) async {
    ++_previewSerial;
    _sampleTimeout?.cancel();
    _sampleTimeout = null;
    _sample = null;
    _nativeSampleId = null;
    if (update && mounted) setState(() {});
    await tts.stopRoleSample();
  }

  bool _valid(int serial) => _active && serial == _previewSerial;

  void _listenForSampleCompletion() {
    if (_sampleEvents != null) return;
    final prefix = 'sample-${identityHashCode(tts)}-';
    _sampleEvents = SystemTts.events.listen(
      (event) {
        if (event is! Map || _sample == null) return;
        final id = event['id'];
        if (id is String && id.startsWith(prefix) && event['type'] == 'start') {
          _nativeSampleId = id;
        }
        if (id is String &&
            id == _nativeSampleId &&
            (event['type'] == 'done' || event['type'] == 'error')) {
          if (event['type'] == 'error' && mounted) {
            setState(() => _message = '试听失败，请检查引擎配置后重试。');
          }
          unawaited(_stopSample());
        }
      },
      onError: (Object _) {
        if (mounted && _sample != null) unawaited(_stopSample());
      },
    );
  }

  bool _available(_VoiceChoice voice) {
    final rule = voice.selection.httpRule;
    return rule == null ||
        identical(rule, tts.httpRule) ||
        LegadoHttpTtsStore.instance.rules.any(
          (source) => identical(source, rule),
        );
  }

  Future<void> _preview(
    _VoiceChoice voice, {
    ReadAloudVoiceParameters? parameters,
    bool restart = false,
  }) async {
    if (!_active || tts.loading || _choosing) return;
    if (!_available(voice)) {
      setState(() => _message = '音源已更新或删除，请刷新目录后重试。');
      return;
    }
    if (_sample == voice.selection.key && !restart) {
      await _stopSample();
      return;
    }
    if (voice.selection.httpRule case final rule?) {
      if (!tts.httpSources.any((source) => identical(source, rule))) {
        setState(() => _message = '此音源在朗读开始后新增或更新，请先选用后再试听。');
        return;
      }
    }
    final stopping = _stopSample();
    final stoppedSerial = _previewSerial;
    await stopping;
    if (!_valid(stoppedSerial)) return;
    final serial = ++_previewSerial;
    setState(() {
      _sample = voice.selection.key;
      _message = null;
    });
    final controls = parameters ?? _parameters[voice.selection.key];
    try {
      _listenForSampleCompletion();
      _sampleTimeout = Timer(const Duration(seconds: 30), () {
        if (_valid(serial)) unawaited(_stopSample());
      });
      await tts.sampleRole(
        voice.preview,
        useEngineDefault:
            voice.selection.voiceId.isEmpty &&
            voice.selection.engine == ListenEngine.system,
        sampleRate: controls?.safeRate,
        samplePitch:
            voice.selection.engine == ListenEngine.system ||
                tts.supportsFileEffects
            ? controls?.safePitch
            : null,
        sampleGain: controls?.safeGain,
      );
      if (_valid(serial) &&
          (voice.selection.engine == ListenEngine.http ||
              tts.usesSystemAudioFiles)) {
        await _stopSample();
      }
    } catch (_) {
      if (!_valid(serial)) return;
      await _stopSample();
      if (mounted) setState(() => _message = '试听失败，请检查引擎配置后重试。');
    }
  }

  Future<void> _choose(_VoiceChoice voice) async {
    if (!_active || _choosing) return;
    if (!_available(voice)) {
      setState(() => _message = '音源已更新或删除，请刷新目录后重试。');
      return;
    }
    if (widget.forRole &&
        voice.selection.httpRule != null &&
        !tts.httpSources.any(
          (rule) => identical(rule, voice.selection.httpRule),
        )) {
      setState(() => _message = '此音源在朗读开始后新增或更新，请重新打开朗读后再绑定角色。');
      return;
    }
    setState(() => _choosing = true);
    await _stopSample();
    if (!mounted || !_active) return;
    if (voice.selection.sourceKey != _initialSourceKey) {
      final group = _groups.firstWhere(
        (group) => group.key == voice.selection.sourceKey,
      );
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => ReadAloudDialog(
          scrollable: true,
          title: const Text('切换朗读引擎'),
          content: Text(
            voice.selection.engine == ListenEngine.http
                ? '${widget.forRole ? '应用角色配置' : '选用「${voice.title}」'}后，分配给此音色的正文将发送到已保存的「${group.label}」HTTP 服务合成，可能产生费用。是否继续？'
                : '${widget.forRole ? '应用角色配置' : '选用「${voice.title}」'}后，将由「${group.label}」朗读分配给此音色的正文。在线音色可能由该引擎发送到网络服务。是否继续？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            TextButton(
              key: const ValueKey('read-aloud-voice-confirm-engine'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('选用发音人'),
            ),
          ],
        ),
      );
      if (!mounted || !_active) return;
      if (accepted != true) {
        setState(() => _choosing = false);
        return;
      }
    }
    if (!_active || !_available(voice)) {
      if (mounted) {
        setState(() {
          _choosing = false;
          _message = '音源已更新或删除，请刷新目录后重试。';
        });
      }
      return;
    }
    if (!mounted) return;
    if (ModalRoute.isCurrentOf(context) == true) {
      Navigator.of(
        context,
      ).pop(voice.selection.withParameters(_parameters[voice.selection.key]));
    }
  }

  Future<void> _editParameters(_VoiceChoice voice) async {
    if (!_active || _choosing || !_available(voice)) return;
    final key = voice.selection.key;
    final initial =
        _parameters[key] ??
        ReadAloudVoiceParameters(
          rate: widget.forRole ? 1 : tts.rate,
          pitch: widget.forRole || voice.selection.engine == ListenEngine.http
              ? 1
              : tts.pitch,
        );
    final result = await showReadAloudVoiceParameters(
      context,
      title: voice.title,
      initial: initial,
      supportsPitch:
          voice.selection.engine == ListenEngine.system ||
          tts.supportsFileEffects,
      supportsGain:
          tts.supportsFileEffects &&
          (voice.selection.engine == ListenEngine.http ||
              tts.usesSystemAudioFiles),
      liquid: widget.liquid,
      onPreview: (parameters) =>
          _preview(voice, parameters: parameters, restart: true),
      onStopPreview: _stopSample,
    );
    if (result == null || !_active || !_available(voice)) return;
    try {
      await _parameterStore.write(key, result.parameters);
      if (_active) setState(() => _parameters[key] = result.parameters);
    } catch (_) {
      if (_active) setState(() => _message = '参数保存失败，请重试。');
    }
  }

  Future<void> _locateSelected() async {
    final index = _groups.indexWhere((group) => group.key == _initialSourceKey);
    if (index < 0 || !_active) return;
    setState(() {
      _languages.clear();
      _genders.clear();
      _search.clear();
      _page = index;
    });
    if (_pager.hasClients) _pager.jumpToPage(index);
    final group = _groups[index];
    await _loadGroup(group);
    if (!_active) return;
    final row = group.voices.indexWhere(_selected);
    if (row < 0) {
      setState(() => _message = '已选发音人不在当前目录中，可恢复引擎默认或重新选择。');
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final list = _lists[group.key];
      if (_active && list != null && list.hasClients) {
        list.jumpTo(
          (row * _rowExtent).clamp(0, list.position.maxScrollExtent).toDouble(),
        );
      }
    });
  }

  double get _rowExtent =>
      100 * math.max(1, MediaQuery.textScalerOf(context).scale(1));
  List<_VoiceChoice> _filtered(_VoiceGroup group) {
    final query = _search.text.trim().toLowerCase();
    return group.voices
        .where(
          (voice) =>
              voice.matches(query) &&
              (_languages.isEmpty || _languages.contains(voice.language)) &&
              (_genders.isEmpty || _genders.contains(voice.gender)),
        )
        .toList();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    tts.removeListener(_sessionChanged);
    LegadoHttpTtsStore.instance.removeListener(_sourcesChanged);
    unawaited(_stopSample(update: false));
    unawaited(_sampleEvents?.cancel());
    _search.dispose();
    _pager.dispose();
    for (final list in _lists.values) {
      list.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final group = _groups.isEmpty ? null : _groups[_page];
    Widget action(
      String tooltip,
      IconData icon,
      VoidCallback? onPressed,
      String key,
    ) => IconButton(
      key: ValueKey(key),
      tooltip: tooltip,
      constraints: const BoxConstraints.tightFor(width: 42, height: 48),
      padding: EdgeInsets.zero,
      onPressed: onPressed,
      icon: Icon(icon, color: p.ink, size: 21),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .9,
        child: ReadAloudGlassSurface(
          eink: p.eink,
          liquid: widget.liquid,
          radius: 24,
          child: Material(
            key: const ValueKey('audio-read-aloud-voice-sheet'),
            color: Colors.transparent,
            child: SafeArea(
              top: false,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact =
                      constraints.maxHeight <
                      430 * MediaQuery.textScalerOf(context).scale(1);
                  return Column(
                    children: [
                      const SizedBox(height: 8),
                      Container(
                        width: 32,
                        height: 4,
                        decoration: BoxDecoration(
                          color: p.muted,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(
                          left: 18,
                          right: 4,
                          top: 4,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                widget.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.ink,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            action(
                              '语言与性别筛选',
                              LucideIcons.sliders_horizontal,
                              () => setState(() => _filters = !_filters),
                              'read-aloud-voice-filters',
                            ),
                            action(
                              '定位已选发音人',
                              LucideIcons.locate_fixed,
                              _loading ? null : _locateSelected,
                              'read-aloud-voice-locate',
                            ),
                            action(
                              '刷新发音人目录',
                              LucideIcons.refresh_cw,
                              _loading ? null : () => unawaited(_loadCatalog()),
                              'read-aloud-voice-refresh',
                            ),
                            action(
                              '关闭发音人选择',
                              LucideIcons.x,
                              () => Navigator.of(context).pop(),
                              'read-aloud-voice-close',
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: TextField(
                          key: const ValueKey('audio-read-aloud-voice-search'),
                          controller: _search,
                          onChanged: (_) => setState(() {}),
                          style: TextStyle(color: p.ink),
                          cursorColor: p.accentFill,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            hintText: '搜索发音人、语言',
                            hintStyle: TextStyle(color: p.muted),
                            isDense: true,
                            filled: true,
                            fillColor: p.surface,
                            prefixIcon: Icon(
                              LucideIcons.search,
                              color: p.muted,
                              size: 19,
                            ),
                            suffixIcon: _search.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: '清空搜索',
                                    onPressed: () => setState(_search.clear),
                                    icon: Icon(
                                      LucideIcons.x,
                                      color: p.muted,
                                      size: 18,
                                    ),
                                  ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                color: p.eink ? p.ink : Colors.transparent,
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(color: p.accentFill),
                            ),
                          ),
                        ),
                      ),
                      if (_filters)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: constraints.maxHeight * .28,
                          ),
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            child: _filterPanel(p),
                          ),
                        ),
                      if (_groups.length > 1)
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Row(
                            children: [
                              for (var i = 0; i < _groups.length; i++)
                                _engineTab(i, p),
                            ],
                          ),
                        )
                      else if (group != null && !compact)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 10,
                          ),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              group.label,
                              style: TextStyle(color: p.muted, fontSize: 13),
                            ),
                          ),
                        ),
                      Expanded(
                        child: _loading
                            ? Center(
                                child: CircularProgressIndicator(
                                  color: p.accentFill,
                                ),
                              )
                            : _groups.isEmpty
                            ? Center(
                                child: Text(
                                  '请先配置朗读引擎',
                                  style: TextStyle(color: p.muted),
                                ),
                              )
                            : PageView.builder(
                                controller: _pager,
                                itemCount: _groups.length,
                                onPageChanged: (index) {
                                  setState(() => _page = index);
                                  unawaited(_loadGroup(_groups[index]));
                                },
                                itemBuilder: (_, index) =>
                                    _voiceList(_groups[index], p),
                              ),
                      ),
                      if (_message != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                          child: Text(
                            _message!,
                            style: TextStyle(color: p.ink, fontSize: 12),
                          ),
                        ),
                      if (!compact) ...[
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 8,
                          children: [
                            if (_sample != null)
                              TextButton.icon(
                                key: const ValueKey(
                                  'audio-read-aloud-voice-stop-preview',
                                ),
                                onPressed: _stopSample,
                                icon: const Icon(LucideIcons.square, size: 16),
                                label: const Text('停止试听'),
                              ),
                            if (group != null)
                              TextButton(
                                key: const ValueKey(
                                  'audio-read-aloud-voice-reset',
                                ),
                                onPressed: _active && !_choosing && !_loading
                                    ? () => _choose(group.defaultVoice)
                                    : null,
                                child: const Text('恢复引擎默认'),
                              ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                          child: Text(
                            '目录未标注的语言、性别显示未知。长按或点播放试听示例，不发送正文。试听后请手动继续朗读。',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: p.muted,
                              fontSize: 11,
                              height: 1.5,
                            ),
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterPanel(HomePalette p) {
    final languages =
        _groups
            .expand((group) => group.voices)
            .map((voice) => voice.language)
            .toSet()
            .toList()
          ..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('语言', style: TextStyle(color: p.muted, fontSize: 12)),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            ChoiceChip(
              label: const Text('全部语言'),
              selected: _languages.isEmpty,
              onSelected: (_) => setState(_languages.clear),
            ),
            for (final language in languages)
              FilterChip(
                key: ValueKey('read-aloud-voice-language-$language'),
                label: Text(language),
                selected: _languages.contains(language),
                onSelected: (selected) => setState(() {
                  selected
                      ? _languages.add(language)
                      : _languages.remove(language);
                }),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text('性别', style: TextStyle(color: p.muted, fontSize: 12)),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            ChoiceChip(
              label: const Text('全部性别'),
              selected: _genders.isEmpty,
              onSelected: (_) => setState(_genders.clear),
            ),
            for (final (gender, label) in [
              (_Gender.male, '男声'),
              (_Gender.female, '女声'),
              (_Gender.unknown, '未知'),
            ])
              FilterChip(
                key: ValueKey('read-aloud-voice-gender-${gender.name}'),
                label: Text(label),
                selected: _genders.contains(gender),
                onSelected: (selected) => setState(() {
                  selected ? _genders.add(gender) : _genders.remove(gender);
                }),
              ),
          ],
        ),
      ],
    );
  }

  Widget _engineTab(int index, HomePalette p) {
    final group = _groups[index];
    final selected = index == _page;
    return Semantics(
      selected: selected,
      button: true,
      child: TextButton(
        key: ValueKey('read-aloud-voice-engine-${group.key}'),
        onPressed: () {
          FocusScope.of(context).unfocus();
          _pager.jumpToPage(index);
        },
        style: TextButton.styleFrom(
          foregroundColor: selected ? p.ink : p.muted,
          backgroundColor: selected ? p.surface : Colors.transparent,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              group.defaultVoice.selection.engine == ListenEngine.http
                  ? LucideIcons.cloud
                  : LucideIcons.smartphone,
              size: 15,
            ),
            const SizedBox(width: 6),
            Text(
              group.label,
              style: TextStyle(
                fontWeight: selected ? FontWeight.w700 : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _voiceList(_VoiceGroup group, HomePalette p) {
    if (group.loading) {
      return Center(child: CircularProgressIndicator(color: p.accentFill));
    }
    final voices = _filtered(group);
    if (voices.isEmpty) {
      return Center(
        child: Text('没有匹配的发音人', style: TextStyle(color: p.muted)),
      );
    }
    final list = _lists.putIfAbsent(group.key, ScrollController.new);
    return ListView.builder(
      key: ValueKey('read-aloud-voice-list-${group.key}'),
      controller: list,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      itemExtent: _rowExtent,
      itemCount: voices.length + (group.error == null ? 0 : 1),
      itemBuilder: (_, index) => index >= voices.length
          ? Center(
              child: Text(group.error!, style: TextStyle(color: p.muted)),
            )
          : _row(voices[index], p),
    );
  }

  Widget _row(_VoiceChoice voice, HomePalette p) {
    final selected = _selected(voice);
    final value = voice.selection.voiceId.isEmpty
        ? 'default'
        : voice.selection.voiceId;
    final keyId = voice.selection.sourceKey == _initialSourceKey
        ? value
        : '${voice.selection.sourceKey}-$value';
    final sampling = _sample == voice.selection.key;
    final hasParameters = _parameters[voice.selection.key] != null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: selected || p.eink ? p.ink : p.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('audio-read-aloud-voice-$keyId'),
            onTap: _active && !_choosing
                ? () => unawaited(_choose(voice))
                : null,
            onLongPress: _active && !tts.loading && !_choosing
                ? () => unawaited(_preview(voice))
                : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
              child: Row(
                children: [
                  Icon(
                    selected
                        ? LucideIcons.check
                        : voice.network
                        ? LucideIcons.cloud
                        : LucideIcons.audio_lines,
                    size: 22,
                    color: p.ink,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          voice.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.ink,
                            fontSize: 15,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          voice.detail,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.muted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: ValueKey('audio-read-aloud-voice-parameters-$keyId'),
                    tooltip: '${voice.title} 参数',
                    onPressed: _active && !_choosing
                        ? () => _editParameters(voice)
                        : null,
                    icon: Icon(
                      LucideIcons.sliders_horizontal,
                      color: hasParameters ? p.ink : p.muted,
                      size: 19,
                    ),
                    constraints: const BoxConstraints.tightFor(
                      width: 40,
                      height: 48,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                  IconButton(
                    key: ValueKey('audio-read-aloud-voice-preview-$keyId'),
                    tooltip: sampling
                        ? '停止试听 ${voice.title}'
                        : '试听 ${voice.title}',
                    onPressed: _active && !tts.loading && !_choosing
                        ? () => unawaited(_preview(voice))
                        : null,
                    icon: Icon(
                      sampling ? LucideIcons.square : LucideIcons.play,
                      color: p.ink,
                      size: 21,
                    ),
                    constraints: const BoxConstraints.tightFor(
                      width: 40,
                      height: 48,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _languageLabel(String locale) {
  final raw = locale.trim().toLowerCase();
  if (raw.isEmpty) return '未知';
  final language = raw.split(RegExp('[-_]')).first;
  return switch (language) {
    'zh' || 'cmn' => '中文',
    'yue' => '粤语',
    'wuu' => '吴语',
    'en' => '英语',
    'ja' || 'jp' || 'jpn' => '日语',
    'ko' || 'kr' || 'kor' => '韩语',
    'fr' || 'fra' => '法语',
    'de' || 'deu' => '德语',
    'es' || 'spa' => '西班牙语',
    'pt' || 'por' => '葡萄牙语',
    _ => raw.toUpperCase(),
  };
}

String _languageFromTags(List<String> tags) {
  const labels = {
    '中文',
    '英语',
    '粤语',
    '吴语',
    '日语',
    '韩语',
    '法语',
    '德语',
    '西班牙语',
    '葡萄牙语',
  };
  for (final tag in tags) {
    for (final token in tag.split(RegExp(r'[\s,;，；:：]+'))) {
      if (labels.contains(token)) return token;
      if (RegExp(
        r'^(zh|cmn|yue|wuu|en|ja|jp|jpn|ko|kr|kor|fr|fra|de|deu|es|spa|pt|por)(?:[-_][a-zA-Z]+)*$',
        caseSensitive: false,
      ).hasMatch(token)) {
        return _languageLabel(token);
      }
    }
  }
  return '未知';
}

_Gender _genderFromTags(List<String> tags) {
  final tokens = tags
      .join(' ')
      .toLowerCase()
      .split(RegExp(r'[\s,;，；:：]+'))
      .toSet();
  final male = tokens.any({'male', 'man', '男', '男性', '男声'}.contains);
  final female = tokens.any({'female', 'woman', '女', '女性', '女声'}.contains);
  return male == female
      ? _Gender.unknown
      : male
      ? _Gender.male
      : _Gender.female;
}
