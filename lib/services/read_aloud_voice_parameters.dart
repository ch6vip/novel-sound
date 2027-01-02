import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// System engines synthesize pitch. HTTP audio uses the Android output chain.
@immutable
class ReadAloudVoiceParameters {
  const ReadAloudVoiceParameters({
    required this.rate,
    required this.pitch,
    this.gain = 1,
  });

  final double rate;
  final double pitch;
  final double gain;

  double get safeRate => rate.isFinite ? rate.clamp(.5, 5).toDouble() : 1;
  double get safePitch => pitch.isFinite ? pitch.clamp(.5, 2).toDouble() : 1;

  double get safeGain => gain.isFinite ? gain.clamp(.1, 2).toDouble() : 1;

  Map<String, double> toJson() => {
    'rate': safeRate,
    'pitch': safePitch,
    if (safeGain != 1) 'gain': safeGain,
  };

  static ReadAloudVoiceParameters? fromJson(Object? value) {
    if (value is! Map || value['rate'] is! num || value['pitch'] is! num) {
      return null;
    }
    final rate = (value['rate'] as num).toDouble();
    final pitch = (value['pitch'] as num).toDouble();
    if (!rate.isFinite || !pitch.isFinite) return null;
    final gain = value['gain'] ?? 1;
    if (gain is! num || !gain.isFinite) return null;
    return ReadAloudVoiceParameters(
      rate: rate,
      pitch: pitch,
      gain: gain.toDouble(),
    );
  }
}

/// Stores identifiers and numeric controls only, never URLs or credentials.
class ReadAloudVoiceParameterStore {
  static const _prefix = 'read_aloud_voice_parameters_v1_';

  Future<ReadAloudVoiceParameters?> read(String identity) async {
    final preferences = await SharedPreferences.getInstance();
    return lookup(preferences, identity);
  }

  static ReadAloudVoiceParameters? lookup(
    SharedPreferences preferences,
    String identity,
  ) {
    final raw = preferences.get('$_prefix$identity');
    if (raw is! String) return null;
    try {
      return ReadAloudVoiceParameters.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }

  Future<void> write(
    String identity,
    ReadAloudVoiceParameters? parameters,
  ) async {
    final preferences = await SharedPreferences.getInstance();
    final key = '$_prefix$identity';
    final saved = parameters == null
        ? await preferences.remove(key)
        : await preferences.setString(key, jsonEncode(parameters.toJson()));
    if (!saved) throw StateError('发音人参数保存失败');
  }
}
