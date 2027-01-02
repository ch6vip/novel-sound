import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'read_aloud_settings_queue.dart';

/// Device-wide player presentation, independent of the current book and voice.
/// The keys are also used to identify controls in widget tests.
enum ReadAloudOption {
  liquid(true),
  autoHide(false),
  pages(true),
  cover(true),
  bookName(true),
  subtitle(true),
  simple(false),
  separateSides(true),
  reveal(false);

  const ReadAloudOption(this.initial);
  final bool initial;
}

enum DialogueScale {
  avatar(32, 52, 40, 5),
  font(14, 23, 17, 9),
  transparency(0, 100, 80, 100);

  const DialogueScale(this.min, this.max, this.initial, this.steps);
  final int min, max, initial, steps;
}

class ReadAloudDisplay extends ChangeNotifier {
  ReadAloudDisplay() {
    _instances.add(this);
  }

  final _options = <ReadAloudOption, bool>{};
  final _scales = <DialogueScale, int>{};
  final _savedScales = <DialogueScale, int>{};
  final _scaleRevisions = <DialogueScale, int>{};
  final _savedScaleRevisions = <DialogueScale, int>{};
  static const _prefix = 'read_aloud_display_v1_';
  static const storageKey = 'read_aloud_display_v2';
  static final _instances = <ReadAloudDisplay>{};
  static final _writes = ReadAloudSettingsQueue();
  late final Future<SharedPreferences> _preferences =
      SharedPreferences.getInstance();
  Future<void>? _loading;
  bool _loaded = false;
  bool _disposed = false;
  bool operator [](ReadAloudOption key) => _options[key] ?? key.initial;
  int scale(DialogueScale key) => _scales[key] ?? key.initial;
  bool get liquid => this[ReadAloudOption.liquid];

  Future<void> load() async {
    if (_loaded) return;
    final pending = _writes.pending;
    if (pending != null) await pending;
    await (_loading ??= _load());
  }

  Future<void> _load() async {
    try {
      final prefs = await _preferences;
      _loaded = true;
      _apply(_read(prefs));
    } finally {
      _loading = null;
    }
  }

  static _ReadAloudDisplayRecord _read(SharedPreferences prefs) {
    Object? record;
    final encoded = prefs.get(storageKey);
    if (encoded is String) {
      try {
        record = jsonDecode(encoded);
      } on FormatException {
        // A damaged new record can still recover the previous device settings.
      }
    }
    final current = record is Map && record['version'] == 2 ? record : null;
    final options = current?['options'];
    final scales = current?['scales'];
    return _ReadAloudDisplayRecord(
      {
        for (final key in ReadAloudOption.values)
          key: switch (options is Map
              ? options[key.name]
              : prefs.get('$_prefix${key.name}')) {
            final bool saved => saved,
            _ => key.initial,
          },
      },
      {
        for (final key in DialogueScale.values)
          key: switch (scales is Map
              ? scales[key.name]
              : prefs.get('$_prefix${key.name}')) {
            final int saved => saved.clamp(key.min, key.max),
            _ => key.initial,
          },
      },
    );
  }

  void _apply(_ReadAloudDisplayRecord record) {
    for (final key in DialogueScale.values) {
      // Another player can save while this view has an unsaved slider preview.
      if ((_scaleRevisions[key] ?? 0) == (_savedScaleRevisions[key] ?? 0)) {
        _scales[key] = record.scales[key]!;
      }
    }
    _options
      ..clear()
      ..addAll(record.options);
    _savedScales
      ..clear()
      ..addAll(record.scales);
    _notify();
  }

  static void _publish(_ReadAloudDisplayRecord record) {
    for (final instance in List<ReadAloudDisplay>.of(_instances)) {
      if (instance._loaded && !instance._disposed) instance._apply(record);
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _enqueue(Future<void> Function() write) {
    return _writes.run(() async {
      if (!_loaded) await (_loading ??= _load());
      await write();
    });
  }

  Future<void> _persist(
    Map<ReadAloudOption, bool> optionChanges,
    Map<DialogueScale, int> scaleChanges, {
    Map<DialogueScale, int> committedRevisions = const {},
  }) async {
    final prefs = await _preferences;
    // All views serialize here and merge only the fields this operation edits.
    final saved = _read(prefs);
    final next = _ReadAloudDisplayRecord(
      {...saved.options, ...optionChanges},
      {...saved.scales, ...scaleChanges},
    );
    try {
      if (!await prefs.setString(
        storageKey,
        jsonEncode({
          'version': 2,
          'options': {
            for (final key in ReadAloudOption.values)
              key.name: next.options[key],
          },
          'scales': {
            for (final key in DialogueScale.values) key.name: next.scales[key],
          },
        }),
      )) {
        throw StateError('显示设置保存失败');
      }
    } catch (_) {
      // SharedPreferences updates its process cache before storage responds.
      // Reload before another view can read a rejected preview from that cache.
      await prefs.reload();
      _publish(_read(prefs));
      rethrow;
    }
    _savedScaleRevisions.addAll(committedRevisions);
    _publish(next);
  }

  Future<void> set(ReadAloudOption key, bool value) {
    if (_disposed) return Future.value();
    return _enqueue(() async {
      await _persist({key: value}, const {});
    });
  }

  void preview(DialogueScale key, int value) {
    if (_disposed) return;
    _scaleRevisions[key] = (_scaleRevisions[key] ?? 0) + 1;
    _scales[key] = value.clamp(key.min, key.max);
    _notify();
  }

  void _restoreScales(Map<DialogueScale, int> revisions) {
    for (final entry in revisions.entries) {
      if ((_scaleRevisions[entry.key] ?? 0) == entry.value) {
        _scales[entry.key] = _savedScales[entry.key] ?? entry.key.initial;
        _savedScaleRevisions[entry.key] = entry.value;
      }
    }
    _notify();
  }

  Future<void> saveScale(DialogueScale key) {
    if (_disposed) return Future.value();
    final value = scale(key);
    final revision = _scaleRevisions[key] ?? 0;
    return _enqueue(() async {
      try {
        await _persist(
          const {},
          {key: value},
          committedRevisions: {key: revision},
        );
      } catch (_) {
        _restoreScales({key: revision});
        rethrow;
      }
    });
  }

  Future<void> resetDialogue() {
    if (_disposed) return Future.value();
    for (final key in DialogueScale.values) {
      preview(key, key.initial);
    }
    final revisions = Map<DialogueScale, int>.of(_scaleRevisions);
    return _enqueue(() async {
      final nextOptions = {
        for (final key in [
          ReadAloudOption.separateSides,
          ReadAloudOption.reveal,
        ])
          key: key.initial,
      };
      final nextScales = {
        for (final key in DialogueScale.values) key: key.initial,
      };
      try {
        // One record keeps a failed reset from persisting only some defaults.
        await _persist(nextOptions, nextScales, committedRevisions: revisions);
      } catch (_) {
        _restoreScales(revisions);
        rethrow;
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _instances.remove(this);
    super.dispose();
  }
}

class _ReadAloudDisplayRecord {
  const _ReadAloudDisplayRecord(this.options, this.scales);
  final Map<ReadAloudOption, bool> options;
  final Map<DialogueScale, int> scales;
}
