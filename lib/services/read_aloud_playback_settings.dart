import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'read_aloud_settings_queue.dart';

enum ReadAloudPlaybackOption {
  ignoreAudioFocus,
  pauseOnCall,
  wakeLock,
  mediaButtonParagraph,
  volumeKeyPage,
  readByPage,
  skipChapterTitle,
}

class ReadAloudPlaybackSettings extends ChangeNotifier {
  static final instance = ReadAloudPlaybackSettings();
  static const storageKey = 'read_aloud_playback_options_v1';
  final _values = <ReadAloudPlaybackOption, bool>{};
  bool _loaded = false;
  Future<void>? _loading;
  final _writes = ReadAloudSettingsQueue();

  bool operator [](ReadAloudPlaybackOption option) => _values[option] ?? false;
  bool get ignoreAudioFocus => this[ReadAloudPlaybackOption.ignoreAudioFocus];
  bool get pauseOnCall => this[ReadAloudPlaybackOption.pauseOnCall];
  bool get wakeLock => this[ReadAloudPlaybackOption.wakeLock];
  bool get mediaButtonParagraph =>
      this[ReadAloudPlaybackOption.mediaButtonParagraph];
  bool get volumeKeyPage => this[ReadAloudPlaybackOption.volumeKeyPage];
  bool get readByPage => this[ReadAloudPlaybackOption.readByPage];
  bool get skipChapterTitle => this[ReadAloudPlaybackOption.skipChapterTitle];

  Future<void> load() async {
    if (_loaded) return;
    await (_loading ??= _load());
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = prefs.getString(storageKey);
      Object? values;
      if (encoded != null) {
        try {
          values = jsonDecode(encoded);
        } on FormatException {
          values = null;
        }
      }
      for (final option in ReadAloudPlaybackOption.values) {
        _values[option] = values is Map && values[option.name] == true;
      }
      _loaded = true;
      notifyListeners();
    } finally {
      _loading = null;
    }
  }

  Future<void> set(ReadAloudPlaybackOption option, bool enabled) {
    return _writes.run(() async {
      await load();
      final next = {..._values, option: enabled};
      final prefs = await SharedPreferences.getInstance();
      try {
        if (!await prefs.setString(
          storageKey,
          jsonEncode({
            for (final entry in next.entries) entry.key.name: entry.value,
          }),
        )) {
          throw StateError('朗读播放设置保存失败');
        }
      } catch (_) {
        await prefs.reload();
        rethrow;
      }
      _values
        ..clear()
        ..addAll(next);
      notifyListeners();
    });
  }
}
