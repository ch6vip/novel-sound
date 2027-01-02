import 'dart:collection';

enum NarrationPhase {
  idle,
  preparing,
  playing,
  paused,
  completed,
  failed,
  closed,
}

/// One session owns all three serial queues. Native engine cleanup must finish
/// before a later speak, but cannot block foreground readiness notifications.
class NarrationScheduler {
  int _generation = 0;
  int get generation => _generation;
  NarrationPhase _phase = NarrationPhase.idle;
  NarrationPhase get phase => _phase;
  final _events = Queue<({int generation, NarrationPhase phase})>();
  List<({int generation, NarrationPhase phase})> get events =>
      List.unmodifiable(_events);
  Future<void> _pumps = Future.value();
  Future<void> get drained => _pumps;
  Future<void> _engine = Future.value();
  Future<void> get engineReady => _engine;
  Future<void> _notifications = Future.value();
  Future<void> get notificationReady => _notifications;

  bool accepts(int token) =>
      token == generation && phase != NarrationPhase.closed;

  int invalidate() => ++_generation;

  void transition(NarrationPhase next) {
    if (phase == NarrationPhase.closed ||
        (phase == next &&
            (_events.isEmpty || _events.last.generation == generation))) {
      return;
    }
    _phase = next;
    if (_events.length == 24) _events.removeFirst();
    _events.add((generation: generation, phase: next));
  }

  void publish({
    required bool failed,
    required bool completed,
    required bool loading,
    required bool wantPlay,
  }) {
    transition(
      failed
          ? NarrationPhase.failed
          : completed
          ? NarrationPhase.completed
          : loading
          ? NarrationPhase.preparing
          : wantPlay
          ? NarrationPhase.playing
          : NarrationPhase.paused,
    );
  }

  void schedule(
    int token,
    Future<void> Function() run,
    Future<void> Function(Object) onError,
  ) {
    if (!accepts(token)) return;
    _pumps = _pumps.then((_) async {
      if (!accepts(token)) return;
      try {
        await run();
      } catch (error) {
        if (!accepts(token)) return;
        try {
          await onError(error);
        } catch (_) {
          // A failed recovery must not poison subsequent sessions.
          if (accepts(token)) transition(NarrationPhase.failed);
        }
      }
    });
  }

  Future<T> engine<T>(Future<T> Function() call) {
    final next = _engine.then((_) => call());
    _engine = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  void notify(
    int token,
    Future<void> Function() call,
    void Function(Object) onError,
  ) {
    if (!accepts(token)) return;
    _notifications = _notifications.then((_) async {
      if (!accepts(token)) return;
      try {
        await call();
      } catch (error) {
        if (!accepts(token)) return;
        try {
          onError(error);
        } catch (_) {
          if (accepts(token)) transition(NarrationPhase.failed);
        }
      }
    });
  }

  void retireNotifications() {
    _notifications = Future.value();
  }

  /// The timed-out decoder may never reply. Its generation is invalidated
  /// synchronously by the owner's pause. Keep native stop/start serialization.
  void retirePreparation() {
    retireNotifications();
    _pumps = Future.value();
  }

  void close() {
    if (phase == NarrationPhase.closed) return;
    invalidate();
    retirePreparation();
    transition(NarrationPhase.closed);
  }
}
