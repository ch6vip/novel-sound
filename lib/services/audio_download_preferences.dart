import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 听书下载偏好。
///
/// [plainExport] 默认开启：新下载会先落应用私有的加密终稿，随后自动解密
/// 导出到 SAF 目录，导出成功后保留加密缓存。关闭后保持原来的加密缓存行为。
/// 没有选择目录时先退回加密缓存，避免阻塞下载；选择目录后只影响新下载。
class AudioDownloadSettings {
  const AudioDownloadSettings({
    this.plainExport = true,
    this.treeUri,
    this.treeLabel,
  });

  final bool plainExport;
  final String? treeUri;
  final String? treeLabel;

  bool get hasDirectory => treeUri != null && treeUri!.isNotEmpty;

  AudioDownloadSettings copyWith({
    bool? plainExport,
    String? treeUri,
    String? treeLabel,
    bool clearDirectory = false,
  }) {
    return AudioDownloadSettings(
      plainExport: plainExport ?? this.plainExport,
      treeUri: clearDirectory ? null : treeUri ?? this.treeUri,
      treeLabel: clearDirectory ? null : treeLabel ?? this.treeLabel,
    );
  }
}

class AudioDownloadPreferences {
  AudioDownloadPreferences._();

  static final AudioDownloadPreferences instance = AudioDownloadPreferences._();

  static const String _plainKey = 'audio_download_plain_export_v1';
  static const String _treeUriKey = 'audio_download_export_tree_uri_v1';
  static const String _treeLabelKey = 'audio_download_export_tree_label_v1';

  final ValueNotifier<AudioDownloadSettings> value = ValueNotifier(
    const AudioDownloadSettings(),
  );

  bool _loaded = false;

  Future<AudioDownloadSettings> load() async {
    if (_loaded) return value.value;
    final prefs = await SharedPreferences.getInstance();
    final uri = prefs.getString(_treeUriKey);
    final settings = AudioDownloadSettings(
      plainExport: prefs.getBool(_plainKey) ?? true,
      treeUri: uri == null || uri.isEmpty ? null : uri,
      treeLabel: prefs.getString(_treeLabelKey),
    );
    value.value = settings;
    _loaded = true;
    return settings;
  }

  Future<void> save(AudioDownloadSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_plainKey, settings.plainExport);
    if (settings.hasDirectory) {
      await prefs.setString(_treeUriKey, settings.treeUri!);
      await prefs.setString(_treeLabelKey, settings.treeLabel ?? '');
    } else {
      await prefs.remove(_treeUriKey);
      await prefs.remove(_treeLabelKey);
    }
    value.value = settings;
    _loaded = true;
  }

  Future<void> setPlainExport(bool enabled) async {
    await load();
    await save(value.value.copyWith(plainExport: enabled));
  }

  Future<void> setDirectory(String uri, String label) async {
    await load();
    await save(value.value.copyWith(treeUri: uri, treeLabel: label));
  }

  Future<void> clearDirectory() async {
    await load();
    await save(value.value.copyWith(clearDirectory: true));
  }

  @visibleForTesting
  void debugReset() {
    _loaded = false;
    value.value = const AudioDownloadSettings();
  }
}
