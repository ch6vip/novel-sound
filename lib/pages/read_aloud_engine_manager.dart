import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/legado_http_tts_store.dart';
import '../services/platform_capabilities.dart';
import '../services/system_tts.dart';
import '../widgets/home/home_design.dart';
import 'audio_read_aloud_background.dart';
import 'legado_http_tts_page.dart';
import 'system_tts_settings_page.dart';

/// Opens established source editors. Viewing the directory never changes
/// the active narration engine or fetches a remote rule catalog.
Future<void> showReadAloudEngineManager(
  BuildContext context, {
  bool liquid = true,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  builder: (sheetContext) => readAloudDrawerScope(
    sheetContext,
    eink: HomePalette.of(sheetContext).eink,
    builder: (_) => _EngineManager(liquid: liquid),
  ),
);

class _EngineManager extends StatefulWidget {
  const _EngineManager({required this.liquid});
  final bool liquid;

  @override
  State<_EngineManager> createState() => _EngineManagerState();
}

class _EngineManagerState extends State<_EngineManager> {
  List<SystemTtsEngine> _engines = [];
  String? _defaultEngine, _message;
  bool _loading = true;
  final _store = LegadoHttpTtsStore.instance;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    unawaited(_load());
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      await _store.load();
      if (supportsSystemTts) {
        final catalog = await SystemTts.engines();
        if (!mounted) return;
        _engines = catalog.engines;
        _defaultEngine = catalog.defaultEngine;
      }
      _message = null;
    } catch (_) {
      _message = '引擎目录读取失败，可打开已有配置或刷新重试。';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => page));
    if (mounted) await _load();
  }

  Future<void> _openNativeSettings() async {
    try {
      await SystemTts.openSettings();
    } catch (_) {
      if (mounted) setState(() => _message = '无法打开系统语音设置，请在设备设置中管理引擎。');
    }
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    return FractionallySizedBox(
      heightFactor: .86,
      child: ReadAloudGlassSurface(
        eink: p.eink,
        liquid: widget.liquid,
        child: Material(
          key: const ValueKey('read-aloud-engine-manager'),
          color: Colors.transparent,
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 8, 4, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '引擎管理',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.ink,
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '刷新引擎目录',
                        onPressed: _loading ? null : _load,
                        icon: Icon(LucideIcons.refresh_cw, color: p.ink),
                      ),
                      IconButton(
                        tooltip: '关闭引擎管理',
                        onPressed: () => Navigator.pop(context),
                        icon: Icon(LucideIcons.x, color: p.ink),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                    children: [
                      Text(
                        '系统 TTS',
                        style: TextStyle(
                          color: p.ink,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (!supportsSystemTts)
                        Text(
                          windowsSystemTtsUnavailableMessage,
                          style: TextStyle(color: p.muted),
                        )
                      else ...[
                        for (final engine in _engines)
                          ListTile(
                            leading: Icon(LucideIcons.smartphone, color: p.ink),
                            title: Text(
                              engine.label,
                              style: TextStyle(color: p.ink),
                            ),
                            subtitle: Text(
                              engine.package == _defaultEngine
                                  ? '系统默认引擎'
                                  : engine.package,
                              style: TextStyle(color: p.muted),
                            ),
                            onTap: () => _open(const SystemTtsSettingsPage()),
                            trailing: Icon(
                              LucideIcons.chevron_right,
                              color: p.muted,
                            ),
                          ),
                        TextButton.icon(
                          key: const ValueKey('read-aloud-manage-system'),
                          onPressed: () => _open(const SystemTtsSettingsPage()),
                          icon: const Icon(LucideIcons.settings_2, size: 17),
                          label: const Text('系统朗读配置'),
                        ),
                        TextButton(
                          onPressed: _openNativeSettings,
                          child: const Text('设备语音设置'),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Text(
                        'HTTP 朗读',
                        style: TextStyle(
                          color: p.ink,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      for (final rule in _store.rules)
                        ListTile(
                          leading: Icon(LucideIcons.cloud, color: p.ink),
                          title: Text(
                            rule.name,
                            style: TextStyle(color: p.ink),
                          ),
                          subtitle: Text(
                            '${rule.speakers.length} 个已保存音色${rule.id == _store.selectedId ? ' · 默认音源' : ''}',
                            style: TextStyle(color: p.muted),
                          ),
                          onTap: () => _open(const LegadoHttpTtsPage()),
                          trailing: Icon(
                            LucideIcons.chevron_right,
                            color: p.muted,
                          ),
                        ),
                      if (_store.rules.isEmpty)
                        Text('尚未保存 HTTP 音源。', style: TextStyle(color: p.muted)),
                      TextButton.icon(
                        key: const ValueKey('read-aloud-manage-http'),
                        onPressed: () => _open(const LegadoHttpTtsPage()),
                        icon: const Icon(LucideIcons.plus, size: 17),
                        label: const Text('导入与管理 HTTP 音源'),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '发音人抽屉可选用当前已保存的系统和 HTTP 音色。这里复用现有音源编辑、导入、校验与删除流程，打开管理不会切换本书引擎。',
                        style: TextStyle(
                          color: p.muted,
                          fontSize: 12,
                          height: 1.5,
                        ),
                      ),
                      if (_loading) const LinearProgressIndicator(),
                      if (_message != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(
                            _message!,
                            style: TextStyle(color: p.ink),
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
