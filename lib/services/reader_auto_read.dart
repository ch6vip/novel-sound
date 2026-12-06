import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Converts elapsed reading time into whole pixels while retaining the
/// sub-pixel remainder between calls.
class ReaderAutoReadMotion {
  double _fractionalPixels = 0;

  /// The fractional pixel carried into the next [advance] call.
  double get fractionalPixels => _fractionalPixels;

  /// Returns every whole pixel earned during [elapsed].
  ///
  /// Callers should pass only elapsed time in which advancing was permitted.
  /// That makes loading pauses and a negative [canAdvance] check independent
  /// from the math.
  int advance({
    required double viewportHeight,
    required int secondsPerPage,
    required Duration elapsed,
  }) {
    if (!viewportHeight.isFinite ||
        viewportHeight <= 0 ||
        secondsPerPage <= 0 ||
        elapsed <= Duration.zero) {
      return 0;
    }

    final earnedPixels =
        elapsed.inMicroseconds /
        Duration.microsecondsPerSecond /
        secondsPerPage *
        viewportHeight;
    if (!earnedPixels.isFinite || earnedPixels <= 0) return 0;

    final accumulated = _fractionalPixels + earnedPixels;
    final pixels = accumulated.floor();
    _fractionalPixels = accumulated - pixels;
    return pixels;
  }

  /// Clears the sub-pixel remainder at a reading-cycle boundary.
  void reset() {
    _fractionalPixels = 0;
  }
}

/// Host-neutral auto-read clock.
///
/// Continuous layouts receive integer pixel deltas from [onAdvance]. The host
/// owns the page accumulator and commits the visual page; this engine only
/// tracks the time-to-pixel conversion.
///
/// E-ink layouts receive discrete page callbacks from [onDiscretePage]. Their
/// callbacks are scheduled with sequential one-shot timers so a slow host
/// operation cannot overlap the next page.
///
/// Both advance callbacks return whether automatic reading should continue.
/// `true` keeps the engine running; `false` means the reader reached its
/// boundary or encountered a terminal failure and stops the engine. Use
/// [canAdvance] for temporary loading or interaction blocks. Callback
/// exceptions also stop the current generation after being reported.
class ReaderAutoReadEngine extends ChangeNotifier {
  ReaderAutoReadEngine({
    required TickerProvider vsync,
    required Future<bool> Function(double pixels) onAdvance,
    required Future<bool> Function() onDiscretePage,
    required double Function() viewportHeight,
    required bool Function() canAdvance,
    int secondsPerPage = 10,
    bool eink = false,
  }) {
    _onAdvance = onAdvance;
    _onDiscretePage = onDiscretePage;
    _viewportHeight = viewportHeight;
    _canAdvance = canAdvance;
    _secondsPerPage = _validateSeconds(secondsPerPage);
    _eink = eink;
    _ticker = vsync.createTicker(_onTick);
  }

  static const Duration _availabilityPollInterval = Duration(milliseconds: 100);

  late final Future<bool> Function(double pixels) _onAdvance;
  late final Future<bool> Function() _onDiscretePage;
  late final double Function() _viewportHeight;
  late final bool Function() _canAdvance;
  final ReaderAutoReadMotion _motion = ReaderAutoReadMotion();

  late final Ticker _ticker;

  Timer? _einkTimer;
  Stopwatch? _einkStopwatch;
  Duration? _einkRemaining;
  bool _einkAvailabilityPoll = false;

  Duration _lastTickElapsed = Duration.zero;

  late int _secondsPerPage;
  late bool _eink;
  bool _active = false;
  bool _paused = false;
  bool _dispatching = false;
  bool _disposed = false;
  int _generation = 0;
  int _pendingPixels = 0;

  int get secondsPerPage => _secondsPerPage;

  set secondsPerPage(int value) {
    _throwIfDisposed();
    final validated = _validateSeconds(value);
    if (_secondsPerPage == validated) return;

    _secondsPerPage = validated;
    if (_eink) {
      if (isRunning) {
        _restartEinkCountdown();
      } else {
        _einkRemaining = Duration(seconds: validated);
      }
    }
    notifyListeners();
  }

  bool get eink => _eink;

  set eink(bool value) {
    _throwIfDisposed();
    if (_eink == value) return;

    _generation++;
    _eink = value;
    _resetCycle();
    _cancelScheduling();
    if (isRunning) _startScheduling();
    notifyListeners();
  }

  bool get isActive => _active;
  bool get isPaused => _paused;
  bool get isRunning => _active && !_paused;

  /// Starts a new cycle, or resumes when currently paused.
  ///
  /// [paused] lets a host arm automatic reading while its controls or a
  /// settings route still own the foreground.
  void start({bool paused = false}) {
    _throwIfDisposed();
    if (_active) {
      if (_paused && !paused) resume();
      return;
    }

    _generation++;
    _active = true;
    _paused = paused;
    _resetCycle();
    if (!_paused) _startScheduling();
    notifyListeners();
  }

  /// Freezes progress and excludes the paused period from elapsed time.
  void pause() {
    _throwIfDisposed();
    if (!isRunning) return;

    _generation++;
    _paused = true;
    _cancelScheduling(preserveEinkRemaining: true);
    notifyListeners();
  }

  /// Continues from the exact progress and fractional remainder.
  void resume() {
    _throwIfDisposed();
    if (!isActive || !_paused) return;

    _generation++;
    _paused = false;
    _startScheduling();
    notifyListeners();
  }

  /// Stops auto-read and clears progress and fractional progress.
  void stop() {
    _throwIfDisposed();
    if (!_active && !_paused) return;

    _generation++;
    _active = false;
    _paused = false;
    _cancelScheduling();
    _resetCycle();
    notifyListeners();
  }

  /// Clears the engine's time and pixel batch while preserving whether
  /// auto-read is active and paused. Visual page progress belongs to the host.
  void reset() {
    _throwIfDisposed();
    _generation++;

    if (_eink) {
      _resetCycle();
      if (isRunning) _restartEinkCountdown();
    } else {
      _resetCycle();
      if (isRunning) {
        _ticker.stop(canceled: true);
        _lastTickElapsed = Duration.zero;
        _ticker.start();
      }
    }
  }

  void _onTick(Duration elapsed) {
    if (_disposed || !isRunning || _eink) return;

    if (!_readCanAdvance()) {
      // Time spent waiting for the reader or a page load is discarded.
      _lastTickElapsed = elapsed;
      return;
    }
    if (_dispatching) return;

    if (_pendingPixels == 0) {
      final delta = elapsed - _lastTickElapsed;
      _lastTickElapsed = elapsed;
      if (delta <= Duration.zero) return;

      final height = _readViewportHeight();
      _pendingPixels = _motion.advance(
        viewportHeight: height,
        secondsPerPage: _secondsPerPage,
        elapsed: delta,
      );
    }
    if (_pendingPixels <= 0) return;

    _dispatching = true;
    final generation = _generation;
    final pixels = _pendingPixels;
    unawaited(_advanceContinuous(pixels, generation));
  }

  Future<void> _advanceContinuous(int pixels, int generation) async {
    var shouldContinue = false;
    Object? error;
    StackTrace? stackTrace;
    try {
      shouldContinue = await _onAdvance(pixels.toDouble());
    } catch (caught, caughtStackTrace) {
      error = caught;
      stackTrace = caughtStackTrace;
    }

    // Release the callback slot before doing anything else. In particular,
    // reset(), stop(), pause(), or a mode switch may have happened inside the
    // host callback; leaving this flag set would prevent the new generation
    // from progressing.
    _dispatching = false;
    if (_disposed) return;

    final isCurrent = generation == _generation && isRunning && !_eink;
    if (shouldContinue && _pendingPixels == pixels) {
      // A pause changes the generation but preserves its pixel batch. Once the
      // host consumed that batch, resuming must not dispatch the same pixels.
      _pendingPixels = 0;
    }
    if (error != null) {
      _reportHostError('onAdvance', error, stackTrace!);
      if (isCurrent) stop();
    } else if (isCurrent && !shouldContinue) {
      // false means the book boundary (or a terminal host failure), whereas a
      // temporarily blocked reader reports true and uses canAdvance instead.
      stop();
    }
  }

  void _startScheduling() {
    if (!isRunning || _disposed) return;
    if (_eink) {
      _einkRemaining ??= Duration(seconds: _secondsPerPage);
      _scheduleEink();
      return;
    }

    _lastTickElapsed = Duration.zero;
    _ticker.stop(canceled: true);
    _ticker.start();
  }

  void _restartEinkCountdown() {
    _cancelEinkTimer();
    _einkRemaining = Duration(seconds: _secondsPerPage);
    _einkAvailabilityPoll = false;
    if (isRunning) _scheduleEink();
  }

  void _scheduleEink() {
    if (!isRunning || !_eink || _disposed || _einkTimer != null) return;

    if (!_readCanAdvance()) {
      _einkAvailabilityPoll = true;
      _einkTimer = Timer(_availabilityPollInterval, _onEinkTimer);
      return;
    }

    _einkAvailabilityPoll = false;
    final remaining = _einkRemaining ?? Duration(seconds: _secondsPerPage);
    _einkStopwatch = Stopwatch()..start();
    _einkTimer = Timer(remaining, _onEinkTimer);
  }

  void _onEinkTimer() {
    _einkTimer = null;
    _einkStopwatch?.stop();
    _einkStopwatch = null;
    if (_disposed || !isRunning || !_eink) return;

    if (_einkAvailabilityPoll) {
      _scheduleEink();
      return;
    }

    if (!_readCanAdvance()) {
      // Do not consume a page interval while a load or other host operation is
      // blocking advancement. Availability is checked with one-shot polls.
      _einkRemaining = Duration(seconds: _secondsPerPage);
      _einkAvailabilityPoll = true;
      _einkTimer = Timer(_availabilityPollInterval, _onEinkTimer);
      return;
    }

    if (_dispatching) {
      _einkAvailabilityPoll = true;
      _einkTimer = Timer(_availabilityPollInterval, _onEinkTimer);
      return;
    }

    _einkRemaining = Duration(seconds: _secondsPerPage);
    _einkAvailabilityPoll = false;
    _dispatching = true;
    final generation = _generation;
    unawaited(_advanceDiscrete(generation));
  }

  Future<void> _advanceDiscrete(int generation) async {
    var shouldContinue = false;
    Object? error;
    StackTrace? stackTrace;
    try {
      shouldContinue = await _onDiscretePage();
    } catch (caught, caughtStackTrace) {
      error = caught;
      stackTrace = caughtStackTrace;
    }

    _dispatching = false;
    if (_disposed) return;

    final isCurrent = generation == _generation && isRunning && _eink;
    if (isCurrent && shouldContinue) _scheduleEink();
    if (error != null) {
      _reportHostError('onDiscretePage', error, stackTrace!);
      if (isCurrent) stop();
    } else if (isCurrent && !shouldContinue) {
      stop();
    }
  }

  void _cancelScheduling({bool preserveEinkRemaining = false}) {
    _ticker.stop(canceled: true);
    _lastTickElapsed = Duration.zero;

    if (_eink && preserveEinkRemaining) {
      _saveEinkRemaining();
    }
    _cancelEinkTimer();
  }

  void _saveEinkRemaining() {
    if (_einkStopwatch == null || _einkTimer == null || _einkAvailabilityPoll) {
      return;
    }

    final elapsed = _einkStopwatch!.elapsed;
    final storedRemaining = _einkRemaining;
    if (storedRemaining == null) return;
    final remaining = storedRemaining - elapsed < Duration.zero
        ? Duration.zero
        : storedRemaining - elapsed;
    _einkRemaining = remaining < const Duration(milliseconds: 1)
        ? const Duration(milliseconds: 1)
        : remaining;
  }

  void _cancelEinkTimer() {
    _einkTimer?.cancel();
    _einkTimer = null;
    _einkStopwatch?.stop();
    _einkStopwatch = null;
  }

  void _resetCycle() {
    _motion.reset();
    _pendingPixels = 0;
    _lastTickElapsed = Duration.zero;
    _einkRemaining = Duration(seconds: _secondsPerPage);
    _einkAvailabilityPoll = false;
  }

  bool _readCanAdvance() {
    if (_disposed) return false;
    try {
      return _canAdvance();
    } catch (error, stackTrace) {
      _reportHostError('canAdvance', error, stackTrace);
      return false;
    }
  }

  double _readViewportHeight() {
    try {
      return _viewportHeight();
    } catch (error, stackTrace) {
      _reportHostError('viewportHeight', error, stackTrace);
      return 0;
    }
  }

  static int _validateSeconds(int value) {
    if (value <= 0) {
      throw RangeError.value(value, 'secondsPerPage', 'must be positive');
    }
    return value;
  }

  void _throwIfDisposed() {
    if (_disposed) {
      throw FlutterError('ReaderAutoReadEngine has been disposed');
    }
  }

  static void _reportHostError(
    String callback,
    Object error,
    StackTrace stackTrace,
  ) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'reader_auto_read',
        context: ErrorDescription(
          'while calling ReaderAutoReadEngine.$callback',
        ),
      ),
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _cancelScheduling();
    _ticker.dispose();
    super.dispose();
  }
}
