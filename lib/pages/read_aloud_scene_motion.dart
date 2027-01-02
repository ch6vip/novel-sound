// Motion parameters adapted from Legado NG 18f1160b theme-sakura and
// theme-rain-night under GNU GPL version 3.
import 'dart:math' as math;
import 'dart:ui' show Offset;

/// Deterministic profiles keep particle identity stable during settings edits.
abstract final class ReadAloudSceneMotion {
  static const rainCounts = [504, 384, 252, 132];

  static double catBlink(double seconds) {
    final time = seconds % 10;
    double pulse(double center) {
      final distance = (time - center).abs();
      if (distance >= .18) {
        return 0;
      }
      return (1 + math.cos(distance / .18 * math.pi)) / 2;
    }

    return 1 - math.max(pulse(1.6), pulse(6.8)) * .94;
  }

  static double seed(int index, int salt) {
    final value = math.sin(index * 127.1 + salt * 311.7) * 43758.5453;
    return value - value.floor();
  }

  static ({
    double x,
    double y,
    double size,
    double rotation,
    double flutter,
    double alpha,
    double hue,
  })
  petal(int index, double seconds, double strength) {
    final depth = .18 + seed(index, 1) * .82;
    final age = seconds * (.54 + strength * .74);
    final phase = seed(index, 8) * math.pi * 2;
    return (
      x:
          -200 +
          (((23 + depth * 53 + seed(index, 2) * 17) * age +
                  seed(index, 4) * 1252) %
              1252) +
          math.sin(age * (.8 + depth) + phase) * (16 + depth * 34),
      y:
          -180 +
          (((16 + depth * 38 + seed(index, 3) * 15) * age +
                  seed(index, 5) * 2146) %
              2146) +
          math.cos(age * 1.2 + phase) * 10,
      size: 4 + depth * 18 + seed(index, 7) * 7,
      rotation:
          phase +
          age * (seed(index, 9) - .5) * 4.8 +
          math.sin(age * (2 + depth * 2.4) + phase) * .75,
      flutter: .5 + math.sin(age * (2 + depth * 2.4) + phase).abs() * .34,
      alpha: .38 + depth * .54,
      hue: seed(index, 10),
    );
  }

  static double rainHash(int value) {
    final raw = math.sin(value * 91.173 + 17.31) * 43758.5453;
    return raw - raw.floor();
  }

  static Offset rain(int index, int layer, double seconds) {
    final seed = index + layer * 1009;
    final length = [18.0, 30.0, 48.0, 76.0][layer];
    final cycles = [11, 16, 22, 30][layer];
    return Offset(
      rainHash(seed) * 812 - 40,
      ((rainHash(seed + 31) + (seconds % 20) / 20 * cycles) % 1) *
              (1626 + length + 100) -
          length,
    );
  }
}
