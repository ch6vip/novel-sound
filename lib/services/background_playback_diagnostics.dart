import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class BackgroundPlaybackStatus {
  const BackgroundPlaybackStatus({
    required this.notificationsEnabled,
    required this.channelEnabled,
    required this.batteryExempt,
    this.channelSupported = true,
    this.runtime = const {},
  });

  final bool notificationsEnabled;
  final bool? channelEnabled;
  final bool batteryExempt;
  final bool channelSupported;

  // Older Android hosts have no runtime keys. Never infer false from absence.
  final Map<String, bool> runtime;
  static const _keys = {
    'nativeNarrationActive': '独立后台队列',
    'listenServiceRunning': '前台服务',
    'listenPlayWhenReady': '请求播放',
    'listenPlaying': '进度推进',
    'listenCpuLockHeld': 'CPU 唤醒锁',
    'listenWifiLockHeld': 'Wi-Fi 锁',
    'narrationSessionFocusHeld': '文件朗读焦点',
  };

  static const _nativeKeys = {
    'nativeNarrationLoading': '独立队列加载中',
    'nativeNarrationFailed': '独立队列异常',
  };

  String get summary => [
    '应用通知 ${notificationsEnabled ? "开" : "关"} · 电池优化豁免 ${batteryExempt ? "是" : "否"}',
    for (final entry in [
      ..._keys.entries,
      if (runtime['nativeNarrationActive'] == true) ..._nativeKeys.entries,
    ])
      '${entry.value} ${switch (runtime[entry.key]) {
        true => "是",
        false => "否",
        null => "未知",
      }}',
  ].join('\n');

  factory BackgroundPlaybackStatus.fromMap(Map<Object?, Object?> map) {
    if (map['notificationsEnabled'] is! bool ||
        map['batteryExempt'] is! bool ||
        (map['channelEnabled'] != null && map['channelEnabled'] is! bool)) {
      throw const FormatException('Invalid background playback status');
    }
    return BackgroundPlaybackStatus(
      notificationsEnabled: map['notificationsEnabled'] as bool,
      channelEnabled: map['channelEnabled'] as bool?,
      batteryExempt: map['batteryExempt'] as bool,
      channelSupported: map['channelSupported'] != false,
      runtime: {
        for (final key in [..._keys.keys, ..._nativeKeys.keys])
          if (map[key] is bool) key: map[key] as bool,
      },
    );
  }
}

abstract final class BackgroundPlaybackDiagnostics {
  static const _channel = MethodChannel('fqapp/native_player');
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<BackgroundPlaybackStatus> read() async {
    if (!supported) throw UnsupportedError('Android only');
    final data = await _channel.invokeMapMethod<Object?, Object?>(
      'backgroundPlaybackStatus',
    );
    if (data == null) throw const FormatException('Missing status');
    return BackgroundPlaybackStatus.fromMap(data);
  }

  static Future<bool> openSettings({required bool battery}) async {
    if (!supported) return false;
    return await _channel.invokeMethod<bool>('openBackgroundPlaybackSettings', {
          'target': battery ? 'battery' : 'notifications',
        }) ??
        false;
  }
}
