import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform_channel.dart';

/// 小爱同学贡献的系统主题字体方案。每个应用会话最多注册一次，
/// 系统换字体后重启应用重新识别。缺少原生支持时沿用 Flutter 默认映射。
abstract final class SystemThemeFont {
  static const _channel = AppMethodChannel('fqapp/system_font');
  static const familyName = 'FqSystemThemeFont';
  static const maxBytes = 24 * 1024 * 1024;

  static const chunkBytes = 256 * 1024;
  static const _timeout = Duration(seconds: 5);

  // Only the final font is contiguous on the Dart side. Never send the
  // entire native mapping through StandardMethodCodec in a single message.
  static Future<Uint8List?> _read() async {
    try {
      final length = await _channel.invokeMethod<int>('open').timeout(_timeout);
      if (length == null || length < 12 || length > maxBytes) return null;
      final bytes = Uint8List(length);
      for (var offset = 0; offset < length;) {
        final chunk = await _channel
            .invokeMethod<Uint8List>('next')
            .timeout(_timeout);
        final expected = (length - offset).clamp(1, chunkBytes);
        if (chunk == null || chunk.length != expected) return null;
        bytes.setRange(offset, offset + chunk.length, chunk);
        offset += chunk.length;
      }
      return bytes;
    } finally {
      // The serial queue processes this before any subsequent retry.
      await _channel.invokeMethod<void>('close').timeout(_timeout);
    }
  }

  static Future<String?> load() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final bytes = await _read();
      if (bytes == null) return null;
      final data = ByteData.sublistView(bytes);
      // TrueType, OpenType or a collection with its default face.
      if (!const {
        0x00010000,
        0x4f54544f,
        0x74746366,
      }.contains(data.getUint32(0))) {
        return null;
      }
      final loader = FontLoader(familyName)..addFont(Future.value(data));
      await loader.load();
      return familyName;
    } on Exception {
      return null;
    }
  }
}
