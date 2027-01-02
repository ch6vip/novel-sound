import 'dart:async';

/// Serialize writes across views. Keep only the current tail, because even
/// a completed Future can retain a closed view's scheduling Zone. Failures
/// go to the caller, while the next write can still proceed.
class ReadAloudSettingsQueue {
  Future<void>? _pending;
  Future<void>? get pending => _pending;

  Future<void> run(Future<void> Function() write) async {
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    try {
      if (previous != null) await previous;
      await write();
    } finally {
      if (identical(_pending, done.future)) _pending = null;
      done.complete();
    }
  }
}
