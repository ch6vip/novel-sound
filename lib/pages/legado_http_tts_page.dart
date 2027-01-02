import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../services/audio_preferences.dart';
import '../services/backend_transport.dart';
import '../services/legado_http_tts_preview.dart';
import '../services/legado_http_tts_rule.dart';
import '../services/legado_http_tts_store.dart';
import '../services/legado_http_tts_synthesizer.dart';
import '../services/legado_tts_script.dart';
import '../services/platform_capabilities.dart';
import '../services/system_tts.dart';

enum _ImportKind { file, paste, url }

class LegadoHttpTtsPage extends StatefulWidget {
  const LegadoHttpTtsPage({
    super.key,
    this.synthesizer,
    this.preview,
    this.openRulesFile,
    this.loadScriptOptions,
  });

  final LegadoHttpTtsSynthesizer? synthesizer;
  final LegadoHttpTtsPreview? preview;
  final Future<XFile?> Function()? openRulesFile;
  final Future<List<LegadoTtsScriptOption>> Function(
    LegadoHttpTtsRule rule, {
    BackendRequest? cancellation,
  })?
  loadScriptOptions;

  @override
  State<LegadoHttpTtsPage> createState() => _LegadoHttpTtsPageState();
}

class _LegadoHttpTtsPageState extends State<LegadoHttpTtsPage> {
  final _editor = TextEditingController();
  late final _synthesizer = widget.synthesizer ?? LegadoHttpTtsSynthesizer();
  late final _preview = widget.preview ?? LegadoHttpTtsPreview();
  final _store = LegadoHttpTtsStore.instance;
  BackendRequest? _request;
  BackendRequest? _optionsRequest;
  LegadoHttpTtsRule? _validated;
  String? _message;
  bool _loading = true;
  bool _busy = false;
  bool _allowsLocal = false;
  bool _allowsScript = false;
  String? _optionsScript;
  List<LegadoTtsScriptOption> _scriptOptions = const [];
  int _optionsGeneration = 0;
  bool _loadingOptions = false;
  Future<void>? _optionsLoad;

  @override
  void initState() {
    super.initState();
    _store.addListener(_storeChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _store.removeListener(_storeChanged);
    _request?.cancel();
    _cancelScriptOptions();
    _editor.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    await _store.load();
    await AudioPreferences.instance.load();
    if (!mounted) {
      return;
    }
    setState(() => _loading = false);
    final selected = _store.selectedRule;
    if (selected != null) {
      _edit(selected);
    }
  }

  void _storeChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _edit(LegadoHttpTtsRule rule) {
    if (!rule.scriptAllowed || rule.script.isEmpty) _cancelScriptOptions();
    final formatted = const JsonEncoder.withIndent('  ').convert(rule.toJson());
    _editor.text =
        utf8.encode(formatted).length <= LegadoHttpTtsRule.maxImportBytes
        ? formatted
        : jsonEncode(rule.toJson());
    setState(() {
      _validated = rule;
      _allowsLocal = rule.allowLocalTarget;
      _allowsScript = rule.scriptAllowed;
      _message = null;
    });
    if (rule.scriptAllowed &&
        rule.script.isNotEmpty &&
        _optionsScript != '${rule.id}\n${rule.script}') {
      unawaited(_optionsLoad = _loadScriptOptions(rule));
    }
  }

  Future<void> _loadScriptOptions(LegadoHttpTtsRule rule) async {
    _optionsRequest?.cancel();
    final request = _optionsRequest = BackendRequest();
    final generation = ++_optionsGeneration;
    final script = '${rule.id}\n${rule.script}';
    setState(() {
      _optionsScript = script;
      _scriptOptions = const [];
      _loadingOptions = true;
    });
    try {
      final options =
          await (widget.loadScriptOptions ?? LegadoTtsScript.options)(
            rule,
            cancellation: request,
          );
      if (!mounted ||
          request.isCancelled ||
          generation != _optionsGeneration ||
          _validated?.id != rule.id ||
          _validated?.script != rule.script ||
          !_allowsScript ||
          _validated?.scriptAllowed != true) {
        return;
      }
      setState(() => _scriptOptions = options);
      final current = _validated!;
      final values = Map<String, String>.of(current.scriptOptions);
      var generated = false;
      for (final option in options.where(
        (option) => option.type == 'random_number',
      )) {
        final value = values[option.key] ?? option.defaultValue;
        if (!option.isValidRandomNumber(value)) {
          values[option.key] = option.generateRandomNumber();
          generated = true;
        }
      }
      if (generated) {
        _edit(current.copyWith(scriptOptions: values));
      }
    } catch (error) {
      if (mounted &&
          !request.isCancelled &&
          generation == _optionsGeneration &&
          _validated?.id == rule.id &&
          _validated?.script == rule.script) {
        _report('脚本选项未能读取：${_errorMessage(error)}');
      }
    } finally {
      if (identical(_optionsRequest, request)) _optionsRequest = null;
      if (mounted && generation == _optionsGeneration) {
        setState(() => _loadingOptions = false);
      }
    }
  }

  void _cancelScriptOptions() {
    _optionsGeneration++;
    _optionsRequest?.cancel();
    _optionsRequest = null;
    _optionsLoad = null;
    _optionsScript = null;
    _scriptOptions = const [];
    _loadingOptions = false;
  }

  void _newRule() {
    _cancelScriptOptions();
    _editor.text = const JsonEncoder.withIndent('  ').convert({
      'name': '我的在线朗读',
      'url':
          'https://tts.example.com/text2audio,{"method":"POST","body":"text={{java.encodeURI(speakText)}}&speed={{speakSpeed}}&voice={{currentToneID}}&style={{currentEmotionTag}}"}',
      'speakersJson': [
        {'speakerName': '女声', 'toneID': 'voice1'},
      ],
      'emotionsJson': [
        {'emotionName': '平静', 'emotionTag': 'neutral'},
      ],
      'allowLocalTarget': false,
      'timeoutMs': 15000,
      'concurrentRate': '0',
    });
    setState(() {
      _validated = null;
      _allowsLocal = false;
      _allowsScript = false;
      _message =
          '编辑 name 和 url 后验证并保存。示例地址不能直接请求。concurrentRate 为 0 表示不限频，2/1000 表示每秒最多 2 次。';
    });
  }

  Future<void> _manageRules(String action) async {
    if (_busy) {
      return;
    }
    if (action == 'refresh') {
      return _refreshAll();
    }
    final snapshot = _store.rules;
    final selected = snapshot.map((rule) => rule.id).toSet();
    final deleting = action == 'delete';
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(deleting ? '批量删除规则' : '导出规则'),
          content: SizedBox(
            width: 420,
            height: 300,
            child: Column(
              children: [
                Text(
                  deleting
                      ? '删除默认规则会停止 HTTP 朗读并清空默认项。'
                      : '导出内容包含请求头和配置，请仅分享给可信的人。',
                ),
                CheckboxListTile(
                  title: const Text('全选'),
                  value: selected.length == snapshot.length,
                  onChanged: (value) => update(() {
                    selected.clear();
                    if (value == true) {
                      selected.addAll(snapshot.map((r) => r.id));
                    }
                  }),
                ),
                Expanded(
                  child: ListView(
                    children: [
                      for (final rule in snapshot)
                        CheckboxListTile(
                          title: Text(rule.name),
                          value: selected.contains(rule.id),
                          onChanged: (value) => update(() {
                            if (value == true) {
                              selected.add(rule.id);
                            } else {
                              selected.remove(rule.id);
                            }
                          }),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(ctx, true),
              child: Text(deleting ? '确认删除' : '复制 JSON'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || accepted != true) {
      return;
    }
    setState(() => _busy = true);
    try {
      if (deleting) {
        await _store.deleteMany(selected, expected: snapshot);
        if (!mounted) {
          return;
        }
        if (selected.contains(_validated?.id)) {
          _cancelScriptOptions();
          _validated = null;
          _editor.clear();
        }
        _report('已删除 ${selected.length} 条规则');
      } else {
        if (!identical(snapshot, _store.rules)) {
          throw StateError('规则已变化，请重新选择');
        }
        await Clipboard.setData(
          ClipboardData(text: _store.exportJson(selected)),
        );
        if (mounted) {
          _report('已复制 ${selected.length} 条规则');
        }
      }
    } catch (error) {
      if (mounted) {
        _report('操作失败：${_errorMessage(error)}');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _refreshAll() async {
    final snapshot = _store.rules;
    final sources = snapshot
        .map((rule) => rule.importUrl)
        .whereType<String>()
        .toSet();
    if (sources.isEmpty) {
      _report('没有可刷新的来源');
      return;
    }
    setState(() => _busy = true);
    final request = _request = BackendRequest();
    try {
      final incoming = <String, List<LegadoHttpTtsRule>>{};
      for (final source in sources) {
        incoming[source] = await _synthesizer.fetchRules(
          source,
          cancellation: request,
        );
        if (request.isCancelled || !mounted) {
          return;
        }
      }
      if (!identical(snapshot, _store.rules)) {
        throw StateError('规则已变化，请重新刷新');
      }
      final plan = _store.planRefreshAll(incoming);
      setState(() => _request = null);
      final accepted = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('刷新全部来源'),
          content: Text(
            '共 ${sources.length} 个来源：新增 ${plan.added}，更新 ${plan.updated}，删除 ${plan.removed}。'
            '${plan.clearsSelection ? '\n默认服务或音色已变化，将停止 HTTP 朗读并清空默认项。' : ''}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认刷新'),
            ),
          ],
        ),
      );
      if (!mounted || accepted != true || request.isCancelled) {
        return;
      }
      await _store.applyImport(plan);
      if (!mounted) {
        return;
      }
      final current = _store.rules
          .where((rule) => rule.id == _validated?.id)
          .firstOrNull;
      if (current != null) {
        _edit(current);
      } else {
        _cancelScriptOptions();
        _validated = null;
        _editor.clear();
      }
      _report('全部来源刷新完成');
    } catch (error) {
      if (mounted) {
        _report('刷新失败，规则未更新：${_errorMessage(error)}');
      }
    } finally {
      if (identical(_request, request)) {
        _request = null;
      }
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<LegadoHttpTtsRule?> _parseEditor() async {
    try {
      final rules = LegadoHttpTtsRule.importJson(_editor.text);
      if (rules.length != 1) {
        throw const FormatException('编辑器一次只验证一条规则，多条规则请使用导入菜单');
      }
      final rule = rules.single;
      if (rule.script.isNotEmpty && !_allowsScript) {
        throw const FormatException('请核对脚本内容与服务地址后，勾选允许执行此脚本');
      }
      return rule.copyWith(
        allowLocalTarget: _allowsLocal,
        scriptAllowed: rule.script.isNotEmpty && _allowsScript,
      );
    } on Object catch (error) {
      if (mounted) {
        setState(() => _message = _errorMessage(error));
      }
      return null;
    }
  }

  Future<void> _validate() async {
    final rule = await _parseEditor();
    if (!mounted || rule == null) {
      return;
    }
    if (rule.script.isNotEmpty) {
      final request = _request = BackendRequest();
      setState(() => _busy = true);
      try {
        final voices = await LegadoTtsScript.voices(
          rule,
          cancellation: request,
          refresh: true,
        );
        final tone = voices.any((voice) => voice.id == rule.selectedToneId)
            ? rule.selectedToneId
            : null;
        final draft = rule.copyWith(speakers: voices, selectedToneId: tone);
        await LegadoHttpTtsSynthesizer.prepareAsync(
          rule: draft,
          text: draft.previewText('在线朗读规则测试。'),
          rate: 1,
          cancellation: request,
        );
        if (!mounted || request.isCancelled) {
          return;
        }
        _edit(draft);
        setState(
          () => _message =
              '脚本验证完成，发现 ${voices.length} 个音色。验证过程可能已请求同源服务，未请求生成的音频地址。',
        );
      } catch (error) {
        if (mounted && !request.isCancelled) {
          _report(_errorMessage(error));
        }
      } finally {
        _request = null;
        if (mounted) {
          setState(() => _busy = false);
        }
      }
      return;
    }
    setState(() {
      _validated = rule;
      _message = rule.allowLocalTarget
          ? '规则结构有效；此规则已明确允许访问本机或内网地址。'
          : '规则结构有效；运行时会拒绝本机、内网和元数据地址。';
    });
  }

  Future<void> _save() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _optionsLoad;
      if (!mounted) {
        return;
      }
      final rule = await _parseEditor();
      if (!mounted || rule == null) {
        return;
      }
      await _store.saveRule(rule, select: true);
      await AudioPreferences.instance.setListenEngine(ListenEngine.http);
      if (mounted) {
        setState(() {
          _validated = rule;
          _message = '已保存并设为 HTTP 朗读默认规则。';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _message = '保存失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<String?> _importInput(bool url) {
    var input = '';
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(url ? '从 URL 导入' : '粘贴 JSON / JS'),
        content: TextField(
          key: const ValueKey('http-tts-import-input'),
          autocorrect: false,
          enableSuggestions: false,
          minLines: url ? 1 : 4,
          maxLines: url ? 3 : 8,
          keyboardType: url ? TextInputType.url : TextInputType.multiline,
          decoration: InputDecoration(
            hintText: url ? 'https://…/httpTTS.json' : '粘贴规则对象、数组或 NG JS 脚本',
            helperText: url
                ? '支持 JSON 或 NG JS，仅访问公网。来源地址保存在本机供手动刷新。'
                : 'JSON 最多 100 条、1 MB。JS 最多 512 KB，需含 @name、@uuid、@url。导入后需单独授权执行。',
            helperMaxLines: 4,
          ),
          onChanged: (text) => input = text,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, input.trim()),
            child: const Text('预览'),
          ),
        ],
      ),
    );
  }

  Future<List<LegadoHttpTtsRule>?> _readImport(
    _ImportKind kind,
    String? refreshUrl,
  ) async {
    final String? input;
    if (kind == _ImportKind.file) {
      final file =
          await (widget.openRulesFile?.call() ??
              openFile(
                acceptedTypeGroups: const [
                  XTypeGroup(
                    label: 'JSON / NG JS',
                    extensions: ['json', 'js', 'txt'],
                    uniformTypeIdentifiers: [
                      'public.json',
                      'com.netscape.javascript-source',
                      'public.plain-text',
                    ],
                  ),
                ],
              ));
      if (file == null) {
        return null;
      }
      if (await file.length() > LegadoHttpTtsRule.maxImportBytes) {
        throw const FormatException('规则文件不能超过 1 MB');
      }
      input = await file.readAsString();
    } else {
      input = refreshUrl ?? await _importInput(kind == _ImportKind.url);
    }
    if (!mounted || input == null || input.isEmpty) {
      return null;
    }
    if (kind == _ImportKind.url) {
      final request = BackendRequest();
      setState(() => _request = request);
      try {
        final rules = await _synthesizer.fetchRules(
          input,
          cancellation: request,
        );
        return request.isCancelled ? null : rules;
      } finally {
        if (mounted) {
          setState(() => _request = null);
        }
      }
    }
    return [
      for (final rule in LegadoHttpTtsRule.importJson(input))
        rule.copyWith(importUrl: null, allowLocalTarget: false),
    ];
  }

  Future<void> _import(_ImportKind kind, {String? refreshUrl}) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    final action = refreshUrl == null ? '导入' : '刷新';
    try {
      final incoming = await _readImport(kind, refreshUrl);
      if (incoming == null || !mounted) {
        return;
      }
      final plan = _store.planImport(incoming, refreshUrl: refreshUrl);
      final summary =
          '新增 ${plan.added} 条，更新 ${plan.updated} 条，移除 ${plan.removed} 条。'
          '\n说话人新增 ${plan.addedVoices} 个，移除 ${plan.removedVoices} 个。';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text('$action前确认'),
          content: Text(
            [
              summary,
              if (refreshUrl != null) '将同步此来源下的所有规则。',
              if (plan.resetEmotions > 0)
                '${plan.resetEmotions} 条规则的已选情绪已移除，确认后将恢复默认情绪。',
              if (plan.clearsSelection)
                '默认规则、服务地址或说话人已变更。将停止当前 HTTP 朗读并清空默认项。'
                    '${_fallbackMessage(true)}',
              '新规则默认禁止访问本机或内网。',
            ].join('\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text('确认$action'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) {
        return;
      }
      await _store.applyImport(plan);
      if (!mounted) {
        return;
      }
      final previous = _validated?.id;
      _edit(
        refreshUrl == null
            ? plan.firstImported
            : plan.rules.where((rule) => rule.id == previous).firstOrNull ??
                  plan.firstImported,
      );
      _report('$action完成。$summary');
    } catch (error) {
      if (mounted) {
        _report('$action失败：${_errorMessage(error)}');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _report(String message) {
    setState(() => _message = message);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _probe() async {
    if (_busy) {
      return;
    }
    final rule = await _parseEditor();
    if (!mounted || rule == null) {
      return;
    }
    final request = _request = BackendRequest();
    setState(() {
      _busy = true;
      _message = '正在发送试听示例，不会发送书籍正文…';
    });
    try {
      final prefs = await SystemTtsPreferences.load();
      final audio = await _synthesizer.synthesize(
        rule: rule,
        text: rule.previewText('在线朗读规则测试。'),
        rate: prefs.safeRate,
        cancellation: request,
      );
      if (!mounted || request.isCancelled) {
        return;
      }
      await _preview.play(
        audio,
        cancellation: request,
        onPlaying: () {
          if (mounted && !request.isCancelled) {
            setState(() => _message = '正在试听「${rule.name}」…');
          }
        },
      );
      if (!mounted || request.isCancelled) {
        return;
      }
      setState(() {
        _validated = rule;
        _message = '试听完成，未更改默认设置。';
      });
    } catch (error) {
      if (!mounted || request.isCancelled) {
        return;
      }
      setState(() => _message = _errorMessage(error));
    } finally {
      _request = null;
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _cancel() {
    _request?.cancel();
    setState(() => _message = '已取消。');
  }

  Future<void> _select(LegadoHttpTtsRule rule) async {
    if (rule.script.isNotEmpty && !rule.scriptAllowed) {
      _edit(rule);
      _report('请核对脚本内容与服务地址后，允许执行此脚本并保存');
      return;
    }
    setState(() => _busy = true);
    try {
      await _store.select(rule.id);
      await AudioPreferences.instance.setListenEngine(ListenEngine.http);
      if (mounted) {
        _edit(rule);
      }
    } catch (error) {
      if (mounted) {
        _report('选择失败：${_errorMessage(error)}');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  String _fallbackMessage(bool selected) {
    final active =
        selected &&
        AudioPreferences.instance.listenEngine.value == ListenEngine.http;
    return active && supportsSystemTts
        ? '下次听书将使用系统朗读。'
        : selected
        ? '再次使用 HTTP 朗读前，请手动选择规则。'
        : '默认朗读设置保持不变。';
  }

  Future<void> _delete() async {
    final rule = _store.rules.where((r) => r.id == _validated?.id).firstOrNull;
    if (rule == null || _busy) {
      return;
    }
    final selected = _store.selectedId == rule.id;
    final consequence = _fallbackMessage(selected);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(selected ? '删除默认朗读规则？' : '删除朗读规则？'),
        content: Text('将删除「${rule.name}」。使用此规则的朗读会停止。$consequence'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _store.delete(rule.id);
      if (!mounted) {
        return;
      }
      _editor.clear();
      _cancelScriptOptions();
      setState(() {
        _validated = null;
        _allowsLocal = false;
        _allowsScript = false;
        _message = '规则已删除。$consequence';
      });
    } catch (error) {
      if (mounted) {
        setState(() => _message = '删除失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Legado HTTP 朗读', overflow: TextOverflow.ellipsis),
        actions: [
          if (_request != null)
            IconButton(
              tooltip: '取消请求或试听',
              onPressed: _cancel,
              icon: const Icon(Icons.stop),
            ),
          PopupMenuButton<_ImportKind>(
            key: const ValueKey('http-tts-import'),
            tooltip: '导入 JSON 或 JS',
            enabled: !_busy,
            onSelected: _import,
            icon: const Icon(Icons.file_open_outlined),
            itemBuilder: (_) => const [
              PopupMenuItem(value: _ImportKind.file, child: Text('从文件导入')),
              PopupMenuItem(
                value: _ImportKind.paste,
                child: Text('粘贴 JSON / JS'),
              ),
              PopupMenuItem(value: _ImportKind.url, child: Text('从 URL 导入')),
            ],
          ),
          PopupMenuButton<String>(
            key: const ValueKey('http-tts-manage'),
            tooltip: '管理规则',
            enabled: !_busy && _store.hasRules,
            onSelected: _manageRules,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'export', child: Text('导出规则')),
              PopupMenuItem(value: 'delete', child: Text('批量删除')),
              PopupMenuItem(value: 'refresh', child: Text('刷新全部来源')),
            ],
          ),
          IconButton(
            key: const ValueKey('http-tts-new'),
            tooltip: '新建规则',
            onPressed: _busy ? null : _newRule,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '支持 Legado 请求模板和 NG 脚本。脚本需单独授权，url 或 base_url 指定服务地址。试听优先使用音色或规则提供的示例，启用后朗读会把正文发给所选服务。'
              '\n多角色分镜可按需传入 {{sceneContext}} 场景、{{performanceInstruction}} 表演提示、{{styleTags}} 风格、{{emotion}} 情绪和 {{emotionIntensity}} 强度（0–1）。手选情绪优先。',
            ),
            if (_request != null) const LinearProgressIndicator(),
            const SizedBox(height: 12),
            if (_store.rules.isNotEmpty) ...[
              DropdownButtonFormField<String>(
                key: ValueKey('http-tts-selected-${_store.selectedId}'),
                initialValue: _store.selectedId,
                isExpanded: true,
                hint: const Text('请选择规则'),
                decoration: const InputDecoration(labelText: '默认 HTTP 朗读规则'),
                items: [
                  for (final rule in _store.rules)
                    DropdownMenuItem(
                      value: rule.id,
                      child: Text(rule.name, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (id) {
                        if (id == null) {
                          return;
                        }
                        final rule = _store.rules.firstWhere(
                          (item) => item.id == id,
                        );
                        unawaited(_select(rule));
                      },
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final rule in _store.rules)
                    ActionChip(
                      key: ValueKey('http-tts-rule-${rule.id}'),
                      label: Text(rule.name, overflow: TextOverflow.ellipsis),
                      onPressed: _busy ? null : () => _edit(rule),
                    ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            if (_validated case final draft?) ...[
              if (draft.importUrl case final source?)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const ValueKey('http-tts-refresh'),
                    onPressed: _busy
                        ? null
                        : () => _import(_ImportKind.url, refreshUrl: source),
                    icon: const Icon(Icons.refresh),
                    label: Text(
                      '刷新来源 ${Uri.parse(source).host}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              if (draft.speakers.isNotEmpty) _voicePicker(draft, speaker: true),
              if (draft.emotions.isNotEmpty)
                _voicePicker(draft, speaker: false),
              if (draft.script.isNotEmpty) ...[
                if (draft.activeSpeaker?.styles.isNotEmpty == true)
                  _stylePicker(draft),
                if (_loadingOptions)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text('正在读取脚本选项…'),
                  ),
                if (_optionsScript == '${draft.id}\n${draft.script}')
                  for (final option in _scriptOptions)
                    _scriptOptionField(draft, option),
                if (_scriptOptions.isNotEmpty &&
                    _optionsScript == '${draft.id}\n${draft.script}')
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text('修改脚本选项后可重新验证音色，点击保存后应用这些设置。'),
                  ),
              ],
            ],
            TextField(
              key: const ValueKey('http-tts-json-editor'),
              controller: _editor,
              minLines: 6,
              maxLines: 12,
              readOnly: _busy,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'Legado JSON 规则或 NG JS 脚本',
                alignLabelWithHint: true,
                border: OutlineInputBorder(),
                hintText:
                    '{"name":"...","url":"https://..."}\n或粘贴含 @name、@uuid、@url 的 NG JS 脚本',
              ),
              onChanged: (_) => setState(() {
                _cancelScriptOptions();
                _validated = null;
                _allowsLocal = false;
                _allowsScript = false;
                _message = null;
              }),
            ),
            const SizedBox(height: 8),
            if (_editor.text.contains('"script"') ||
                _editor.text.trimLeft().startsWith('//') ||
                _allowsScript)
              CheckboxListTile(
                key: const ValueKey('http-tts-script-opt-in'),
                contentPadding: EdgeInsets.zero,
                value: _allowsScript,
                title: const Text('允许执行此朗读脚本'),
                subtitle: const Text(
                  '仅使用可信脚本。脚本可读取朗读文本和表演提示，并请求已授权的同源服务。验证时可能联网读取音色。修改后需要重新授权。',
                ),
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _cancelScriptOptions();
                        _allowsScript = value == true;
                        _validated = null;
                      }),
              ),
            CheckboxListTile(
              key: const ValueKey('http-tts-local-opt-in'),
              contentPadding: EdgeInsets.zero,
              value: _allowsLocal,
              title: const Text('允许此规则访问本机或内网服务'),
              subtitle: const Text('手动修改规则或脚本后需重新勾选。元数据地址、重定向和跨服务器音频地址始终禁用。'),
              onChanged: _busy ? null : _toggleLocal,
            ),
            if (_message case final message?) ...[
              const SizedBox(height: 8),
              SelectableText(message, key: const ValueKey('http-tts-message')),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  key: const ValueKey('http-tts-validate'),
                  onPressed: _busy ? null : _validate,
                  child: const Text('验证规则'),
                ),
                OutlinedButton(
                  key: const ValueKey('http-tts-test'),
                  onPressed: _busy ? null : _probe,
                  child: const Text('试听草稿'),
                ),
                if (_request != null)
                  TextButton(onPressed: _cancel, child: const Text('停止')),
                FilledButton(
                  key: const ValueKey('http-tts-save'),
                  onPressed: _busy ? null : _save,
                  child: const Text('保存并设为默认'),
                ),
                if (_store.rules.any((rule) => rule.id == _validated?.id))
                  TextButton(
                    key: const ValueKey('http-tts-delete'),
                    onPressed: _busy ? null : _delete,
                    child: const Text('删除当前规则'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _voicePicker(LegadoHttpTtsRule draft, {required bool speaker}) {
    final options = speaker ? draft.speakers : draft.emotions;
    final current = speaker ? draft.activeSpeaker?.id : draft.activeEmotion?.id;
    final field = speaker ? 'speaker' : 'emotion';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<String>(
        key: ValueKey('http-tts-$field-${draft.id}-$current'),
        initialValue: current ?? '',
        isExpanded: true,
        decoration: InputDecoration(labelText: speaker ? '草稿说话人' : '草稿情绪'),
        items: [
          if (!speaker) const DropdownMenuItem(value: '', child: Text('不指定')),
          for (final option in options)
            DropdownMenuItem(
              value: option.id,
              child: Text(
                option.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: _busy
            ? null
            : (id) {
                if (id == null) {
                  return;
                }
                final current = _currentDraft(draft);
                if (current == null) {
                  return;
                }
                _edit(
                  speaker
                      ? current.copyWith(selectedToneId: id)
                      : current.copyWith(
                          selectedEmotionTag: id.isEmpty ? null : id,
                        ),
                );
              },
      ),
    );
  }

  Widget _stylePicker(LegadoHttpTtsRule draft) {
    final speaker = draft.activeSpeaker!;
    final selected = draft.activeVoiceStyle?.id ?? '';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<String>(
        key: ValueKey('http-tts-style-${draft.id}-${speaker.id}-$selected'),
        initialValue: selected,
        isExpanded: true,
        decoration: const InputDecoration(labelText: '音色风格'),
        items: [
          const DropdownMenuItem(value: '', child: Text('不指定')),
          for (final style in speaker.styles)
            DropdownMenuItem(
              value: style.id,
              child: Text(
                style.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: _busy
            ? null
            : (value) {
                if (value == null) {
                  return;
                }
                final current = _currentDraft(draft);
                if (current == null ||
                    current.activeSpeaker?.id != speaker.id) {
                  return;
                }
                final styles = Map<String, String>.of(
                  current.selectedVoiceStyles,
                );
                value.isEmpty
                    ? styles.remove(speaker.id)
                    : styles[speaker.id] = value;
                _edit(current.copyWith(selectedVoiceStyles: styles));
              },
      ),
    );
  }

  Widget _scriptOptionField(
    LegadoHttpTtsRule draft,
    LegadoTtsScriptOption option,
  ) {
    final value = draft.scriptOptions[option.key] ?? option.defaultValue;
    void update(String value) {
      final current = _currentDraft(draft);
      if (current == null) {
        return;
      }
      _edit(
        current.copyWith(
          scriptOptions: {...current.scriptOptions, option.key: value},
        ),
      );
    }

    final key = ValueKey('http-tts-option-${draft.id}-${option.key}');
    if (option.type == 'boolean') {
      return SwitchListTile(
        key: key,
        contentPadding: EdgeInsets.zero,
        title: Text(option.label),
        value: const {'true', '1', 'yes', 'on'}.contains(value.toLowerCase()),
        onChanged: _busy ? null : (value) => update('$value'),
      );
    }
    final field = option.type == 'select' && option.values.isNotEmpty
        ? DropdownButtonFormField<String>(
            key: ValueKey((key, value)),
            initialValue: value,
            isExpanded: true,
            decoration: InputDecoration(labelText: option.label),
            items: [
              if (!option.values.any((choice) => choice.value == value))
                DropdownMenuItem(
                  value: value,
                  child: Text(value.isEmpty ? '未设置' : value),
                ),
              for (final choice in option.values)
                DropdownMenuItem(
                  value: choice.value,
                  child: Text(
                    choice.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value != null) {
                      update(value);
                    }
                  },
          )
        : TextFormField(
            key: option.type == 'random_number' ? ValueKey((key, value)) : key,
            initialValue: value,
            enabled: !_busy,
            obscureText: option.type == 'password',
            autocorrect: false,
            enableSuggestions: false,
            keyboardType:
                option.type == 'number' || option.type == 'random_number'
                ? const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  )
                : TextInputType.text,
            decoration: InputDecoration(
              labelText: option.label,
              suffixIcon: option.type == 'random_number'
                  ? IconButton(
                      tooltip: '生成随机数',
                      onPressed: _busy
                          ? null
                          : () => update(option.generateRandomNumber()),
                      icon: const Icon(Icons.refresh),
                    )
                  : null,
            ),
            onChanged: update,
          );
    return Padding(padding: const EdgeInsets.only(bottom: 12), child: field);
  }

  LegadoHttpTtsRule? _currentDraft(LegadoHttpTtsRule expected) {
    final current = _validated;
    if (_busy ||
        current == null ||
        current.id != expected.id ||
        current.script != expected.script ||
        current.script.isNotEmpty &&
            (!_allowsScript || !current.scriptAllowed)) {
      return null;
    }
    return current;
  }

  void _toggleLocal(bool? value) {
    if (value == null) {
      return;
    }
    try {
      final source = _editor.text.trimLeft();
      final decoded = source.startsWith('//')
          ? LegadoHttpTtsRule.importJson(source).single.toJson()
          : jsonDecode(source);
      if (decoded is! Map) {
        return;
      }
      decoded['allowLocalTarget'] = value;
      _editor.text = const JsonEncoder.withIndent('  ').convert(decoded);
      setState(() {
        _allowsLocal = value;
        _validated = _validated?.copyWith(allowLocalTarget: value);
      });
    } catch (error) {
      setState(() => _message = '请先修复 JSON 规则或 NG JS 元数据，再设置本地网络权限。');
    }
  }

  String _errorMessage(Object error) => switch (error) {
    LegadoHttpTtsException(:final message) => message,
    BackendRequestAborted(:final message) => message,
    FormatException(:final message) => message,
    StateError(:final message) => message,
    _ => '操作失败（${error.runtimeType}）',
  };
}
