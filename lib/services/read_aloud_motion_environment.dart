import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android's battery saver and animator setting also apply to Flutter scenes
/// and isolated effect packages. Player lifecycle remains owned by the view.
class ReadAloudMotionEnvironment extends ChangeNotifier {
  ReadAloudMotionEnvironment({this._events});

  static final Stream<bool> _nativeEvents = const EventChannel(
    'fqapp/read_aloud_background/motion',
  ).receiveBroadcastStream().where((event) => event is bool).cast<bool>();
  // Repeated controller.stream calls can return equivalent but nonidentical
  // wrappers. Share the last system event across all active subscriptions.
  static final _states = <Stream<bool>, _ReadAloudMotionState>{};

  final Stream<bool>? _events;
  StreamSubscription<bool>? _subscription;
  _ReadAloudMotionState? _state;
  bool _started = false, _disposed = false;
  bool _allowed = true;
  Object? _error;
  bool get allowed => _allowed;
  Object? get error => _error;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    if (_events == null && !Platform.isAndroid) return;
    final events = _events ?? _nativeEvents;
    final state = _state = _states[events] ??= _ReadAloudMotionState(
      allowed: _events != null,
    );
    state.users++;
    final changed = _allowed != state.allowed || _error != state.error;
    _allowed = state.allowed;
    _error = state.error;
    if (changed) notifyListeners();
    _subscription = events.listen(
      (allowed) {
        if (_disposed) return;
        state.allowed = allowed;
        state.error = null;
        final changed = _allowed != allowed || _error != null;
        _allowed = allowed;
        _error = null;
        if (changed) notifyListeners();
      },
      onError: (Object error, StackTrace stack) {
        if (_disposed) return;
        state.allowed = false;
        state.error = error;
        _allowed = false;
        _error = error;
        notifyListeners();
      },
    );
  }

  @override
  void dispose() {
    _disposed = true;
    final state = _state;
    if (state != null && --state.users == 0) {
      _states.remove(_events ?? _nativeEvents);
    }
    unawaited(_subscription?.cancel());
    super.dispose();
  }
}

class _ReadAloudMotionState {
  _ReadAloudMotionState({required this.allowed});
  bool allowed;
  Object? error;
  int users = 0;
}
