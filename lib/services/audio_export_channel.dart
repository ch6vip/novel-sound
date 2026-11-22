import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// SAF 保存目录。
class AudioExportLocation {
  const AudioExportLocation({required this.uri, required this.label});

  final String uri;
  final String label;
}

/// 导出完成的明文音频。
class AudioExportedFile {
  const AudioExportedFile({
    required this.uri,
    required this.label,
    required this.bytes,
  });

  final String uri;
  final String label;
  final int bytes;
}

class AudioExportException implements Exception {
  const AudioExportException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// Android SAF 明文导出通道。
///
/// 只在 Android 上可用：目录树由系统选择器授权，写入和删除都走
/// `DocumentsContract`，所以不需要“所有文件访问”权限。
class AudioExportChannel {
  AudioExportChannel._();

  static final AudioExportChannel instance = AudioExportChannel._();

  @visibleForTesting
  static MethodChannel? debugChannel;

  MethodChannel get _channel =>
      debugChannel ?? const MethodChannel('fqapp/audio_export');

  bool get isSupported => !kIsWeb && Platform.isAndroid;

  Future<AudioExportLocation?> pickDirectory() async {
    _requireSupported();
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'pickDirectory',
      );
      if (result == null) return null;
      final uri = result['uri'] as String? ?? '';
      if (uri.isEmpty) return null;
      return AudioExportLocation(
        uri: uri,
        label: result['label'] as String? ?? uri,
      );
    } on PlatformException catch (error) {
      throw AudioExportException(
        error.code,
        error.message ?? '无法选择保存目录',
      );
    }
  }

  Future<AudioExportedFile> exportAudio({
    required String inputPath,
    required String treeUri,
    required String bookTitle,
    required String toneName,
    required int chapterIndex,
    required String chapterTitle,
    required String keyHex,
  }) async {
    _requireSupported();
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'exportAudio',
        {
          'inputPath': inputPath,
          'treeUri': treeUri,
          'bookTitle': bookTitle,
          'toneName': toneName,
          'chapterIndex': chapterIndex,
          'chapterTitle': chapterTitle,
          'keyHex': keyHex,
        },
      );
      if (result == null) {
        throw const AudioExportException('EXPORT_FAILED', '导出没有返回结果');
      }
      return AudioExportedFile(
        uri: result['uri'] as String? ?? '',
        label: result['label'] as String? ?? '',
        bytes: (result['bytes'] as num?)?.toInt() ?? 0,
      );
    } on PlatformException catch (error) {
      throw AudioExportException(
        error.code,
        error.message ?? '导出明文音频失败',
      );
    }
  }

  /// 删除一个由本应用导出的 Document。文件已经不存在时返回 false。
  Future<bool> deleteExport(String uri) async {
    _requireSupported();
    try {
      return await _channel.invokeMethod<bool>('deleteExport', {'uri': uri}) ??
          false;
    } on PlatformException {
      return false;
    }
  }

  Future<({bool exists, int bytes})> statExport(String uri) async {
    _requireSupported();
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'statExport',
        {'uri': uri},
      );
      return (
        exists: result?['exists'] == true,
        bytes: (result?['bytes'] as num?)?.toInt() ?? 0,
      );
    } on PlatformException {
      return (exists: false, bytes: 0);
    }
  }

  void _requireSupported() {
    if (!isSupported) {
      throw UnsupportedError('SAF 音频导出仅在 Android 上可用');
    }
  }
}
