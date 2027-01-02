import 'package:shared_preferences/shared_preferences.dart';

/// Shared by Android TTS and audiobook playback at the next playback start.
class AudioFocusPreferences {
  static const pauseWhenDuckedKey = 'tts_pause_when_ducked';

  static Future<bool> loadPauseWhenDucked() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.get(pauseWhenDuckedKey) == true;
  }

  static Future<void> savePauseWhenDucked(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    final previous = prefs.get(pauseWhenDuckedKey);
    try {
      if (!await prefs.setBool(pauseWhenDuckedKey, value)) {
        throw StateError('音频焦点设置保存失败');
      }
    } catch (_) {
      try {
        if (previous is bool) {
          await prefs.setBool(pauseWhenDuckedKey, previous);
        } else {
          await prefs.remove(pauseWhenDuckedKey);
        }
      } catch (_) {
        // Preserve the original write failure for the settings page.
      }
      rethrow;
    }
  }
}
