import 'native_narration.dart';
import 'desktop_platform.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Private, atomic checkpoint. It contains no HTTP credentials or executable rules.
/// The producer token prevents a retiring session from overwriting its successor.
class NarrationCheckpointStore {
  NarrationCheckpointStore({required this.directory});
  static final instance = NarrationCheckpointStore(
    directory: () async =>
        Directory('${(await getApplicationSupportDirectory()).path}/narration'),
  );
  final Future<Directory> Function() directory;
  Future<void> _writes = Future<void>.value();
  int _owner = 0;
  int claim() => ++_owner;

  Future<void> save(int owner, Map<String, dynamic> snapshot) {
    final encoded = jsonEncode({'version': 1, ...snapshot});
    final next = _writes.then((_) async {
      if (owner != _owner || utf8.encode(encoded).length > 8 * 1024 * 1024) {
        return;
      }
      final dir = await directory();
      await dir.create(recursive: true);
      if (owner != _owner) return;
      final temporary = File('${dir.path}/session.tmp');
      await temporary.writeAsString(encoded, flush: true);
      if (owner != _owner) {
        await temporary.delete();
        return;
      }
      await temporary.rename('${dir.path}/session.json');
    });
    _writes = next.catchError((Object _) {});
    return _writes;
  }

  static bool matchesLiveSession(
    Map<String, dynamic> saved,
    Map<String, dynamic>? state,
  ) =>
      saved['nativeActive'] == true &&
      saved['nativeOwner'] is String &&
      (saved['nativeOwner'] as String).isNotEmpty &&
      saved['nativeOwner'] == state?['owner'] &&
      saved['bookId'] == state?['bookId'] &&
      saved['nativePlan'] is String &&
      saved['nativePlan'] == state?['plan'];

  Future<Map<String, dynamic>?> liveSession() async {
    if (!isAndroidPlatform) return null;
    final state = await NativeNarration.snapshot();
    if (state == null) return null;
    final saved = await load();
    return saved != null && matchesLiveSession(saved, state) ? saved : null;
  }

  // Only used after an explicit resume action.
  static bool shouldOffer(
    Map<String, dynamic> saved,
    List<Map<String, dynamic>> history,
  ) {
    if (history.isEmpty ||
        !history.any(
          // A scoped audiobook or comic may share a raw ID with a deleted
          // novel. Only a book history row can keep its narration eligible.
          (entry) =>
              (entry['kind'] == null || entry['kind'] == 'book') &&
              (entry['bookId'] ?? entry['id']) == saved['bookId'],
        )) {
      return false;
    }
    final audio = history
        .where((entry) => entry['kind'] == 'audio')
        .firstOrNull;
    return audio == null ||
        ((audio['time'] as num?) ?? 0) <= ((saved['time'] as num?) ?? 0);
  }

  Future<Map<String, dynamic>?> load() async {
    await _writes;
    Map<String, dynamic>? native;
    if (isAndroidPlatform) {
      try {
        final raw = await NativeNarration.channel.invokeMethod<String>(
          'nativeNarrationSaved',
        );
        if (raw != null) native = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        /* Older runners have no native queue. */
      }
    }
    try {
      final file = File('${(await directory()).path}/session.json');
      if (!await file.exists() || await file.length() > 8 * 1024 * 1024) {
        return native;
      }
      final json = jsonDecode(await file.readAsString());
      if (json is! Map<String, dynamic> ||
          json['version'] != 1 ||
          json['bookId'] is! String ||
          json['chapterId'] is! String ||
          json['chapters'] is! List ||
          json['content'] is! String ||
          json['offset'] is! int ||
          (json['offset'] as int) < 0 ||
          json['time'] is! int) {
        return native;
      }
      if (native != null &&
          (native['nativeActive'] == true ||
              (native['time'] as int) >= (json['time'] as int))) {
        return native;
      }
      return json;
    } catch (_) {
      return native;
    }
  }

  Future<void> clear() {
    ++_owner;
    final nativeClear = isAndroidPlatform
        ? NativeNarration.channel
              .invokeMethod<void>('nativeNarrationClearSaved')
              .catchError((Object _) {})
        : Future<void>.value();
    final next = _writes.then((_) async {
      await nativeClear;
      final file = File('${(await directory()).path}/session.json');
      if (await file.exists()) await file.delete();
    });
    _writes = next.catchError((Object _) {});
    return _writes;
  }
}
