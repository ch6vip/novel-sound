import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// The channel is only a control surface. Playback never calls back into Dart.
class NativeNarration {
  static const channel = MethodChannel('fqapp/native_player');

  static Future<Map<String, dynamic>?> snapshot() async {
    final result = await channel.invokeMapMethod<String, dynamic>(
      'nativeNarrationSnapshot',
    );
    return result;
  }

  static Future<Map<String, dynamic>> cacheUsage({
    String? bookId,
    int? capacityBytes,
  }) async =>
      await channel.invokeMapMethod<String, dynamic>(
        'nativeNarrationCacheUsage',
        {'bookId': ?bookId, 'capacityBytes': ?capacityBytes},
      ) ??
      const {};

  static Future<Map<String, dynamic>> clearBookCache(String bookId) async =>
      await channel.invokeMapMethod<String, dynamic>(
        'nativeNarrationCacheClearBook',
        {'bookId': bookId},
      ) ??
      const {};

  /// Filesystem work is guarded until the current Dart leases are published.
  static Future<bool> cacheMaintenance({
    required bool begin,
    required String session,
    required int operation,
    required String path,
    required Set<String> pins,
    required int capacityBytes,
  }) async =>
      await channel.invokeMethod<bool>(
        begin ? 'nativeNarrationCacheBegin' : 'nativeNarrationCacheEnd',
        {
          'session': session,
          'operation': operation,
          'path': path,
          'pins': pins.toList(),
          'capacityBytes': capacityBytes,
        },
      ) ==
      true;

  static Future<bool> command(
    String owner,
    String action, {
    int? chapter,
    int clip = 0,
    int positionMs = 0,
  }) async =>
      await channel.invokeMethod<bool>('nativeNarrationCommand', {
        'owner': owner,
        'action': action,
        'chapter': chapter,
        'clip': clip,
        'positionMs': positionMs,
      }) ==
      true;

  static Future<bool> configure(
    String owner,
    Map<String, dynamic> options,
  ) async =>
      await channel.invokeMethod<bool>('nativeNarrationConfigure', {
        'owner': owner,
        'options': options,
      }) ==
      true;

  static Future<void> start(
    String plan, {
    required int chapter,
    required int clip,
    required int positionMs,
    bool autoplay = true,
    int? sleepRemainingMs,
    int sleepChapter = -1,
    Map<String, dynamic>? options,
  }) async {
    await channel.invokeMethod<bool>('nativeNarrationStart', {
      'plan': plan,
      'chapter': chapter,
      'clip': clip,
      'positionMs': positionMs,
      'autoplay': autoplay,
      'sleepRemainingMs': sleepRemainingMs,
      'sleepChapter': sleepChapter,
      'options': ?options,
    });
  }
}

/// Stream chapter text/recipes to private storage. Only manifest.json commits
/// a complete plan; cancellation and failed source loads leave no usable plan.
class NativeNarrationPlanWriter {
  static Future<Directory> write({
    required Directory root,
    required String owner,
    required Map<String, dynamic> metadata,
    required int count,
    required Future<Map<String, dynamic>> Function(int) chapter,
    required bool Function() cancelled,
    void Function(int, int)? progress,
  }) async {
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(owner) ||
        count < 1 ||
        count > 100000) {
      throw ArgumentError('无效的朗读计划');
    }
    final directory = Directory('${root.path}/$owner');
    if (await directory.exists()) throw StateError('朗读计划已存在');
    await directory.create(recursive: true);
    void check() {
      if (cancelled()) throw StateError('已取消准备独立后台朗读');
    }

    try {
      for (var index = 0; index < count; index++) {
        check();
        final data = await chapter(index);
        check();
        final encoded = utf8.encode(jsonEncode(data));
        if (encoded.length > 8 * 1024 * 1024) {
          throw StateError('单章朗读计划过大');
        }
        await File('${directory.path}/$index.json').writeAsBytes(encoded);
        progress?.call(index + 1, count);
      }
      check();
      final encoded = utf8.encode(
        jsonEncode({...metadata, 'version': 1, 'owner': owner, 'count': count}),
      );
      if (encoded.length > 2 * 1024 * 1024) throw StateError('目录过大');
      final temporary = File('${directory.path}/manifest.tmp');
      await temporary.writeAsBytes(encoded, flush: true);
      check();
      await temporary.rename('${directory.path}/manifest.json');
      return directory;
    } catch (_) {
      if (await directory.exists()) await directory.delete(recursive: true);
      rethrow;
    }
  }
}
