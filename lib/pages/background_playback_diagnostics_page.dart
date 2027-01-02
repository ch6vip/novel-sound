import 'dart:async';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import '../services/system_tts.dart';
import '../services/system_tts_file_synthesizer.dart';

import 'package:material_ui/material_ui.dart';
import '../services/audio_preferences.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/settings/settings_widgets.dart';
import '../services/background_playback_diagnostics.dart';

class BackgroundPlaybackDiagnosticsPage extends StatefulWidget {
  const BackgroundPlaybackDiagnosticsPage({super.key});

  @override
  State<BackgroundPlaybackDiagnosticsPage> createState() =>
      _BackgroundPlaybackDiagnosticsPageState();
}

class _BackgroundPlaybackDiagnosticsPageState
    extends State<BackgroundPlaybackDiagnosticsPage>
    with WidgetsBindingObserver {
  BackgroundPlaybackStatus? _status;
  String? _error;
  int _generation = 0;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(AudioPreferences.instance.load());
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final generation = ++_generation;
    setState(() {
      _status = null;
      _error = null;
    });
    try {
      final status = await BackgroundPlaybackDiagnostics.read();
      if (mounted && generation == _generation) {
        setState(() => _status = status);
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _error = '无法读取系统设置，请重试');
      }
    }
  }

  Future<void> _open(bool battery) async {
    if (_opening) return;
    setState(() => _opening = true);
    var opened = false;
    try {
      opened = await BackgroundPlaybackDiagnostics.openSettings(
        battery: battery,
      );
    } catch (_) {
      // System settings can be unavailable on customized Android devices.
    }
    if (!mounted) return;
    setState(() => _opening = false);
    if (!opened) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('无法打开系统设置，请在系统设置中找到本应用并手动调整')),
      );
    }
  }

  Future<void> _copy(String report) async {
    var message = '已复制朗读诊断';
    try {
      await Clipboard.setData(ClipboardData(text: report));
    } catch (_) {
      message = '复制失败，可手动选择诊断文字';
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: AudioPreferences.instance.backgroundPlayback,
    builder: (context, enabled, _) => _buildStatus(context, enabled),
  );

  Widget _buildStatus(BuildContext context, bool enabled) {
    final status = _status;
    final report = [
      '后台听书 ${enabled ? "开" : "关"}',
      status?.summary ?? '系统状态未知',
      SystemTtsPlayback.diagnosticReport,
    ].join('\n');
    return Scaffold(
      appBar: AppBar(title: const Text('后台播放诊断')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SettingsToggleRow(
            icon: Icons.headphones,
            title: '后台听书与保活',
            description: enabled ? '已开启：切到后台或锁屏时继续播放' : '已关闭：切到后台或锁屏时自动暂停',
            value: enabled,
            onChanged: AudioPreferences.instance.setBackgroundPlayback,
          ),
          if (_error != null) Text(_error!),
          if (status == null && _error == null)
            const Center(child: CircularProgressIndicator()),
          if (status != null) ...[
            SettingsRow(
              title: '通知与播放控制卡片',
              subtitle: !status.notificationsEnabled
                  ? '应用通知已关闭'
                  : !status.channelSupported
                  ? '应用通知已开启；当前系统不区分通知渠道'
                  : status.channelEnabled == false
                  ? '听书通知渠道已关闭'
                  : status.channelEnabled == null
                  ? '应用通知已开启；听书渠道将在首次播放时创建'
                  : '应用通知和听书通知渠道均已开启',
            ),
            TextButton(
              onPressed: _opening ? null : () => _open(false),
              child: const Text('打开通知设置'),
            ),
            const Text('通知状态用于检查播放控制卡片，不代表后台服务是否正在运行。'),
            SettingsRow(
              title: '电池优化',
              subtitle: status.batteryExempt ? '已不受系统电池优化限制' : '仍受系统电池优化管理',
            ),
            const Text(
              '如果熄屏后朗读中断，可打开电池优化设置，切换为全部应用，找到本应用并选择不优化。部分设备还需要在应用电池设置中允许后台运行。',
            ),
            TextButton(
              onPressed: _opening ? null : () => _open(true),
              child: const Text('打开电池优化设置'),
            ),
          ],
          TextButton(onPressed: _refresh, child: const Text('刷新状态')),
          const SizedBox(height: 16),
          Text('朗读诊断', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          SelectableText(report),
          const SizedBox(height: 8),
          const Text(
            '刷新可查看最新快照。文件焦点只适用于系统文件播放。若使用 MultiTTS，请同时检查两个应用的后台运行权限。更换引擎或语音包后，可清除检测记录，下次合成会重新检测。',
          ),
          Wrap(
            children: [
              TextButton(
                onPressed: () => _copy(report),
                child: const Text('复制朗读诊断'),
              ),
              TextButton(
                onPressed: () {
                  SystemTtsFileSynthesizer.resetCapabilities();
                  unawaited(_refresh());
                },
                child: const Text('清除检测记录'),
              ),
            ],
          ),
          const Text('系统或厂商仍可能限制后台运行。从最近任务划掉应用会停止后台播放。'),
        ],
      ),
    );
  }
}
