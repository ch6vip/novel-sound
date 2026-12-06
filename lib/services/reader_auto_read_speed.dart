/// Seconds per page from slowest to fastest.
const List<int> readerAutoReadSpeedLevels = <int>[
  120,
  90,
  60,
  40,
  30,
  20,
  10,
  5,
  1,
];

/// Slider position for [seconds], preserving values between the nine levels.
///
/// Position 0 is the slowest level (120 seconds) and position 8 is the fastest
/// (1 second). Interpolating within each pair keeps an older off-level value,
/// such as 45 seconds, at its exact position until the user chooses a new step.
double readerAutoReadSpeedPosition(int seconds) {
  final clampedSeconds = seconds.clamp(
    readerAutoReadSpeedLevels.last,
    readerAutoReadSpeedLevels.first,
  );
  for (var index = 0; index < readerAutoReadSpeedLevels.length - 1; index++) {
    final slowerSeconds = readerAutoReadSpeedLevels[index];
    final fasterSeconds = readerAutoReadSpeedLevels[index + 1];
    if (clampedSeconds >= fasterSeconds && clampedSeconds <= slowerSeconds) {
      final intervalFraction =
          (slowerSeconds - clampedSeconds) / (slowerSeconds - fasterSeconds);
      return index + intervalFraction;
    }
  }
  return (readerAutoReadSpeedLevels.length - 1).toDouble();
}

/// Nearest discrete speed level for a slider [position].
int readerAutoReadSecondsAtPosition(double position) {
  if (position.isNaN) return 10;
  final index = position.clamp(0, readerAutoReadSpeedLevels.length - 1).round();
  return readerAutoReadSpeedLevels[index];
}
