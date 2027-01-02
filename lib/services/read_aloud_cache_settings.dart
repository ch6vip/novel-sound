import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'backend_transport.dart';

/// A changed limit wakes queued work immediately. Reducing it lets existing
/// synthesis finish before another request is admitted.
class ReadAloudAudioScheduler {
  ReadAloudAudioScheduler({int limit = 2}) : _limit = limit {
    RangeError.checkValueInInterval(limit, 1, 16, 'limit');
  }

  int _limit;
  int get limit => _limit;
  int _active = 0;
  int get active => _active;
  int get pending => _pending.length;
  final _pending = <_QueuedAudioTask>[];

  void setLimit(int value) {
    RangeError.checkValueInInterval(value, 1, 16, 'limit');
    _limit = value;
    _pump();
  }

  void promote(BackendRequest cancellation) {
    final index = _pending.indexWhere(
      (task) => identical(task.cancellation, cancellation),
    );
    if (index <= 0) return;
    _pending.insert(0, _pending.removeAt(index));
  }

  Future<T> run<T>({
    required BackendRequest cancellation,
    required Future<T> Function() work,
    bool foreground = false,
  }) {
    final result = Completer<T>();
    late final _QueuedAudioTask task;
    void cancel() {
      if (!_pending.remove(task)) return;
      cancellation.unregister(cancel);
      result.completeError(BackendRequestAborted('音频任务已取消'));
    }

    task = _QueuedAudioTask(cancellation, () async {
      cancellation.unregister(cancel);
      if (cancellation.isCancelled) {
        result.completeError(BackendRequestAborted('音频任务已取消'));
        return;
      }
      try {
        result.complete(await work());
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    if (foreground) {
      _pending.insert(0, task);
    } else {
      _pending.add(task);
    }
    cancellation.register(cancel);
    _pump();
    return result.future;
  }

  void _pump() {
    while (_active < _limit && _pending.isNotEmpty) {
      final task = _pending.removeAt(0);
      _active++;
      unawaited(
        task.start().whenComplete(() {
          _active--;
          _pump();
        }),
      );
    }
  }
}

class _QueuedAudioTask {
  const _QueuedAudioTask(this.cancellation, this.start);
  final BackendRequest cancellation;
  final Future<void> Function() start;
}

/// The GiB budget matches Legado NG's generated-audio cache settings. Only
/// completed audio is counted. The limit does not reserve or allocate space.
class ReadAloudCacheSettings extends ChangeNotifier {
  static final instance = ReadAloudCacheSettings();
  static const concurrencyKey = 'read_aloud_audio_concurrency_v1';
  static const capacityKey = 'read_aloud_audio_cache_gib_v1';
  static const defaultCapacityGiB = 5;
  static const defaultConcurrency = 2;
  static const gib = 1024 * 1024 * 1024;

  final scheduler = ReadAloudAudioScheduler();
  int _capacityGiB = defaultCapacityGiB;
  int _concurrency = defaultConcurrency;
  int get capacityGiB => _capacityGiB;
  int get capacityBytes => _capacityGiB * gib;
  int get concurrency => _concurrency;
  bool _loaded = false;
  Future<void>? _loading;
  Future<void> _writes = Future.value();

  Future<void> load() async {
    if (_loaded) return;
    await (_loading ??= _load());
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final capacity = prefs.getInt(capacityKey);
      final concurrency = prefs.getInt(concurrencyKey);
      _capacityGiB = capacity != null && capacity >= 1 && capacity <= 1024
          ? capacity
          : defaultCapacityGiB;
      _concurrency =
          concurrency != null && concurrency >= 1 && concurrency <= 16
          ? concurrency
          : defaultConcurrency;
      scheduler.setLimit(_concurrency);
      _loaded = true;
      notifyListeners();
    } finally {
      _loading = null;
    }
  }

  Future<void> setConcurrency(int value) {
    RangeError.checkValueInInterval(value, 1, 16, 'concurrency');
    return _save(() async {
      await _persistInt(concurrencyKey, value, '预取并发数保存失败');
      _concurrency = value;
      scheduler.setLimit(value);
    });
  }

  Future<void> setCapacityGiB(int value) {
    RangeError.checkValueInInterval(value, 1, 1024, 'capacityGiB');
    return _save(() async {
      await _persistInt(capacityKey, value, '朗读缓存容量保存失败');
      _capacityGiB = value;
    });
  }

  Future<void> _persistInt(String key, int value, String message) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      if (!await prefs.setInt(key, value)) throw StateError(message);
    } catch (_) {
      // SharedPreferences changes its local snapshot before the platform
      // accepts a write. Restore that snapshot so a reopened panel agrees
      // with the saved settings after a failed write.
      await prefs.reload();
      rethrow;
    }
  }

  Future<void> _save(Future<void> Function() action) {
    final result = _writes.then((_) async {
      await load();
      await action();
      notifyListeners();
    });
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}
