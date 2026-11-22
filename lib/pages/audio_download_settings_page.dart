import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/audio_download_preferences.dart';
import '../services/audio_export_channel.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/wenku/wenku_ui.dart';

/// 听书音频下载设置。
///
/// 视觉和交互沿用现有设置页：Archive 使用 `SettingsArchivePage` +
/// `SettingsCard` + `SettingsToggleRow`，Classic 由同一套自适应组件落到
/// `SettingsGroupCard`/`SettingsRow`，不另起一套 UI。
class AudioDownloadSettingsPage extends StatefulWidget {
  const AudioDownloadSettingsPage({super.key});

  @override
  State<AudioDownloadSettingsPage> createState() =>
      _AudioDownloadSettingsPageState();
}

class _AudioDownloadSettingsPageState extends State<AudioDownloadSettingsPage> {
  AudioDownloadSettings _settings = const AudioDownloadSettings();
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    AudioDownloadPreferences.instance.value.addListener(_onChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    AudioDownloadPreferences.instance.value.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() => _settings = AudioDownloadPreferences.instance.value.value);
  }

  Future<void> _load() async {
    try {
      final settings = await AudioDownloadPreferences.instance.load();
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _setPlainExport(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await AudioDownloadPreferences.instance.setPlainExport(enabled);
    } catch (error) {
      _showError('设置保存失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickDirectory() async {
    if (_busy || !AudioExportChannel.instance.isSupported) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final location = await AudioExportChannel.instance.pickDirectory();
      if (location == null) return;
      await AudioDownloadPreferences.instance.setDirectory(
        location.uri,
        location.label,
      );
      if (!AudioDownloadPreferences.instance.value.value.plainExport) {
        await AudioDownloadPreferences.instance.setPlainExport(true);
      }
    } on AudioExportException catch (error) {
      _showError(error.message);
    } catch (error) {
      _showError('无法选择保存目录：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearDirectory() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await AudioDownloadPreferences.instance.clearDirectory();
    } catch (error) {
      _showError('无法清除保存目录：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    setState(() => _error = message);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final supported = AudioExportChannel.instance.isSupported;
    return SettingsArchivePage(
      title: '音频下载',
      code: 'AUDIO / OFFLINE EXPORT',
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: featurePadding(context),
                  children: [
                    const SettingsHint(
                      '开启后，新下载的听书音频会先保存为加密缓存，下载完成后自动'
                      '导出为未加密的 M4A，通用播放器可以直接打开。导出成功后'
                      '应用内加密缓存会保留，可在“设置 → 数据 → 听书音频缓存”'
                      '查看和清理；只影响新下载。',
                    ),
                    const SizedBox(height: 16),
                    if (!supported)
                      const SettingsNotice(
                        icon: CupertinoIcons.exclamationmark_circle,
                        classicIcon: LucideIcons.circle_alert,
                        title: '当前平台不支持',
                        message: '自定义保存目录和明文导出目前只在 Android 上提供。',
                      )
                    else ...[
                      SettingsCard(
                        children: [
                          SettingsToggleRow(
                            icon: CupertinoIcons.lock_open,
                            title: '下载为通用音频（未加密）',
                            description: '关闭后仍保存为仅本应用可播放的加密缓存。',
                            value: _settings.plainExport,
                            onChanged: _busy ? null : _setPlainExport,
                          ),
                          SettingsActionRow(
                            icon: CupertinoIcons.folder,
                            classicIcon: LucideIcons.folder,
                            title: '保存目录',
                            subtitle: _settings.hasDirectory
                                ? _settings.treeLabel ?? _settings.treeUri
                                : '未选择 · 暂存为应用私有加密缓存',
                            enabled: !_busy && _settings.plainExport,
                            onPressed: _pickDirectory,
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (_settings.plainExport && !_settings.hasDirectory)
                        const SettingsHint(
                          '还没有选择保存目录：此时新下载会退回加密缓存。选择本机目录后，'
                          '新下载才会自动导出明文。',
                          emphasis: true,
                        )
                      else
                        const SettingsHint(
                          '文件按“书名-音色 / 章节号 章节名.m4a”保存。'
                          '书名与音色过长时会按系统文件名限制自动裁剪。'
                          '应用的多端同步、WebDAV 和备份不会上传这些音频；请仍避免'
                          '选择被其他云盘客户端同步的目录。',
                        ),
                      if (_settings.hasDirectory) ...[
                        const SizedBox(height: 20),
                        Center(
                          child: SettingsAction(
                            label: '清除保存目录',
                            icon: LucideIcons.x,
                            style: SettingsActionStyle.outlined,
                            expand: true,
                            onPressed: _busy ? null : _clearDirectory,
                          ),
                        ),
                      ],
                    ],
                    if (_error case final error?) ...[
                      const SizedBox(height: 12),
                      SettingsNotice(
                        icon: CupertinoIcons.exclamationmark_triangle,
                        classicIcon: LucideIcons.circle_alert,
                        title: '操作失败',
                        message: error,
                      ),
                    ],
                  ],
                ),
              ),
            ),
    );
  }
}
