import 'dart:convert';

import 'package:flutter/foundation.dart';
import '../services/read_aloud_voice_parameters.dart';

import '../services/audio_preferences.dart';
import '../services/legado_http_tts_rule.dart';

export '../services/read_aloud_voice_parameters.dart';

/// A caller applies this choice only after rechecking the source snapshot.
/// Merely browsing or previewing never changes the active service.
@immutable
class ReadAloudVoiceSelection {
  const ReadAloudVoiceSelection({
    required this.engine,
    required this.voiceId,
    this.systemEngine,
    this.httpRule,
    this.parameters,
  }) : assert(engine != ListenEngine.smart),
       assert(
         engine == ListenEngine.http ? httpRule != null : httpRule == null,
       );

  final ListenEngine engine;
  final String voiceId;
  final String? systemEngine;
  final LegadoHttpTtsRule? httpRule;
  final ReadAloudVoiceParameters? parameters;

  String get sourceKey => engine == ListenEngine.http
      ? 'http:${httpRule!.id}'
      : 'system:${systemEngine ?? ""}';

  /// Encoded identifiers keep identical voice names in separate engines apart.
  String get key => jsonEncode([sourceKey, voiceId]);

  ReadAloudVoiceSelection withParameters(ReadAloudVoiceParameters? next) =>
      ReadAloudVoiceSelection(
        engine: engine,
        systemEngine: systemEngine,
        httpRule: httpRule,
        voiceId: voiceId,
        parameters: next,
      );
}
