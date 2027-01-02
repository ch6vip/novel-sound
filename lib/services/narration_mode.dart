import 'package:shared_preferences/shared_preferences.dart';

/// A session takes a snapshot. Never persist a runtime fallback here.
enum NarrationMode {
  smart('智能模式'),
  file('文件合成'),
  direct('系统直读');

  const NarrationMode(this.label);
  final String label;
  static const key = 'tts.android.narrationMode';

  static Future<void>? _pending;

  static Future<NarrationMode> load() async {
    await _pending;
    final value = (await SharedPreferences.getInstance()).get(key);
    return values.where((mode) => mode.name == value).firstOrNull ?? smart;
  }

  Future<void> save() {
    final write = _pending?.then((_) => _commit()) ?? _commit();
    late final Future<void> barrier;
    barrier = write.catchError((Object _) {}).whenComplete(() {
      if (identical(_pending, barrier)) _pending = null;
    });
    _pending = barrier;
    return write;
  }

  Future<void> _commit() async {
    final prefs = await SharedPreferences.getInstance();
    final previous = prefs.get(key);
    try {
      if (!await prefs.setString(key, name)) {
        throw StateError('朗读模式保存失败');
      }
    } catch (_) {
      // Android and Dart both update their in-memory values before the disk
      // commit completes. A reload alone could read the failed choice back.
      try {
        if (previous is String) {
          await prefs.setString(key, previous);
        } else {
          await prefs.remove(key);
        }
      } catch (_) {
        // The original failure is the one to report to the settings page.
      }
      rethrow;
    }
  }
}
