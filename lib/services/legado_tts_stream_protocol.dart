// Adapted from Legado NG 18f1160b TtsWebSocketProtocol/TtsStreamingAudio.
// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';
import 'dart:typed_data';

import 'legado_tts_speech_marks.dart';

/// Bounded audio aggregation shared by SSE and WebSocket transports.
class LegadoTtsStreamProtocol {
  LegadoTtsStreamProtocol({
    required String text,
    required this.config,
    this.capturePcm = false,
    this.captureEncoded = false,
  }) : marks = LegadoTtsSpeechMarksCollector(text);
  final Map<String, dynamic> config;
  final bool capturePcm, captureEncoded;
  final LegadoTtsSpeechMarksCollector marks;
  final _audio = BytesBuilder(copy: false);
  final _pending = BytesBuilder(copy: false);
  BytesBuilder? _eventAudio;
  var audioBytes = 0;
  bool finished = false;
  static const maxMessageBytes = 1024 * 1024;
  static const maxAudioBytes = 20 * 1024 * 1024;

  int get _limit {
    final value = config['maxAudioBytes'];
    return value is num && value > 0
        ? value.toInt().clamp(1, maxAudioBytes)
        : maxAudioBytes;
  }

  List<String> get openMessages => messages(config['openMessages']);
  static List<String> messages(Object? value) {
    if (value is! List || value.length > 128) {
      if (value == null) return const [];
      throw const FormatException('无效的流式朗读消息配置');
    }
    return [
      for (final item in value)
        if (item != null) item is String ? item : jsonEncode(item),
    ];
  }

  void binary(List<int> data) {
    if (config['binaryAudio'] != false) append(data);
  }

  void append(List<int> data) {
    if (data.isEmpty) return;
    if (data.any((value) => value < 0 || value > 255)) {
      throw const FormatException('无效的流式朗读音频字节');
    }
    if (audioBytes + (_eventAudio?.length ?? 0) + data.length > _limit) {
      throw const FormatException('流式朗读音频超过大小限制');
    }
    if (_eventAudio case final pending?) {
      pending.add(data);
      return;
    }
    _audio.add(data);
    audioBytes += data.length;
    if (capturePcm && pcmFormat != null ||
        captureEncoded && config['pcm'] == null) {
      _pending.add(data);
    }
  }

  // Malformed PCM metadata must never fall through to the compressed decoder.
  Uint8List takeEncodedChunk() => captureEncoded && config['pcm'] == null
      ? Uint8List.fromList(_pending.takeBytes())
      : Uint8List(0);

  ({int sampleRate, int channels})? get pcmFormat {
    final pcm = config['pcm'];
    if (pcm is! Map) return null;
    final rate = pcm['sampleRate'] ?? pcm['sample_rate'];
    final channels = pcm['channels'] ?? 1;
    final bits = pcm['bitsPerSample'] ?? pcm['bits_per_sample'] ?? 16;
    return rate is int &&
            rate >= 8000 &&
            rate <= 192000 &&
            channels is int &&
            channels >= 1 &&
            channels <= 2 &&
            bits is int &&
            bits == 16
        ? (sampleRate: rate, channels: channels)
        : null;
  }

  /// Only whole PCM frames from successfully validated events can be drained.
  Uint8List takePcmChunk() {
    final format = pcmFormat;
    if (!capturePcm || format == null) return Uint8List(0);
    final bytes = _pending.takeBytes();
    final aligned = bytes.length - bytes.length % (format.channels * 2);
    if (aligned < bytes.length) {
      _pending.add(Uint8List.sublistView(bytes, aligned));
    }
    // A playback consumer must not be able to mutate the final cached audio.
    return Uint8List.fromList(Uint8List.sublistView(bytes, 0, aligned));
  }

  static Object? atPath(Object? value, String path) {
    var current = value;
    final normalized = path.trim().replaceFirst(RegExp(r'^\$\.?'), '');
    if (normalized.isEmpty) return current;
    for (final part in normalized.split('.')) {
      if (part.isEmpty) continue;
      final name = part.split('[').first;
      if (name.isNotEmpty) {
        if (current is! Map) return null;
        current = current[name];
      }
      final brackets = part.substring(name.length);
      if (brackets.isNotEmpty && !RegExp(r'^(\[\d+\])+$').hasMatch(brackets)) {
        return null;
      }
      for (final match in RegExp(r'\[(\d+)\]').allMatches(brackets)) {
        final index = int.tryParse(match.group(1)!);
        if (current is! List || index == null || index >= current.length) {
          return null;
        }
        current = current[index];
      }
    }
    return current;
  }

  static String? _primitive(Object? value) =>
      value is String || value is num || value is bool
      ? value.toString()
      : null;

  List<String> text(String message) {
    final pending = BytesBuilder(copy: false);
    final before = finished;
    _eventAudio = pending;
    try {
      final outgoing = _text(message);
      final format = pcmFormat;
      final grace = config['finishGrace'];
      if (finished &&
          format != null &&
          !(grace is num && grace > 0) &&
          (audioBytes + pending.length) % (format.channels * 2) != 0) {
        throw const FormatException('无效或不完整的 PCM 音频');
      }
      _eventAudio = null;
      append(pending.takeBytes());
      return outgoing;
    } catch (_) {
      finished = before;
      rethrow;
    } finally {
      _eventAudio = null;
    }
  }

  List<String> _text(String message) {
    if (message.length > maxMessageBytes ||
        utf8.encode(message).length > maxMessageBytes) {
      throw const FormatException('流式朗读消息超过大小限制');
    }
    Object? root;
    try {
      root = jsonDecode(message);
    } on FormatException {
      return const [];
    }
    marks.accept(root);
    final rules = config['textRules'];
    if (rules != null && rules is! List) {
      throw const FormatException('无效的流式朗读规则');
    }
    final outgoing = <String>[];
    if (rules is List && rules.isNotEmpty) {
      if (rules.length > 128) throw const FormatException('流式朗读规则过多');
      for (final rule in rules) {
        if (rule is! Map || rule['matchPath'] is! String) {
          throw const FormatException('流式朗读规则缺少 matchPath');
        }
        final value = _primitive(atPath(root, rule['matchPath'] as String));
        final matches = rule.containsKey('equals')
            ? value == _primitive(rule['equals'])
            : rule.containsKey('notEquals')
            ? value != null && value != _primitive(rule['notEquals'])
            : value != null;
        if (!matches) continue;
        if (rule['errorPath'] != null) {
          throw const FormatException('流式朗读服务返回错误');
        }
        outgoing.addAll(messages(rule['sendMessages']));
        if (rule['audioPath'] case final String path) {
          final encoded = _primitive(atPath(root, path));
          if (encoded != null) {
            _decode(encoded, rule['audioEncoding']?.toString() ?? 'base64');
          }
        }
        finished |= rule['finish'] == true;
      }
    } else if (root is Map) {
      final data =
          root['audioBase64'] ??
          root['audio_base64'] ??
          root['audio'] ??
          root['audioContent'] ??
          root['audio_content'];
      if (data is String) _decode(data, 'base64');
      if (data is List) {
        if (!data.every(
          (value) => value is int && value >= 0 && value <= 255,
        )) {
          throw const FormatException('无效的流式朗读音频字节');
        }
        append(data.cast<int>());
      }
      if (root['error'] != null && root['error'] != false) {
        throw const FormatException('流式朗读服务返回错误');
      }
      finished |=
          root['done'] == true ||
          root['isFinal'] == true ||
          root['type'] == 'done';
    }
    return outgoing;
  }

  void _decode(String value, String encoding) {
    switch (encoding.toLowerCase()) {
      case '':
      case 'base64':
        final payload =
            value.startsWith('data:audio/') && value.contains(';base64,')
            ? value.split(';base64,').last
            : value;
        append(base64Decode(payload.replaceAll(RegExp(r'\s'), '')));
      case 'text':
      case 'utf8':
      case 'utf-8':
        append(utf8.encode(value));
      default:
        throw const FormatException('不支持的流式朗读音频编码');
    }
  }

  Uint8List finishAudio() {
    if (audioBytes == 0) throw const FormatException('流式朗读服务没有返回音频');
    final bytes = _audio.takeBytes();
    final pcm = config['pcm'];
    if (pcm == null) return bytes;
    if (pcm is! Map) throw const FormatException('无效的 PCM 配置');
    final rate = pcm['sampleRate'] ?? pcm['sample_rate'];
    final channels = pcm['channels'] ?? 1;
    final bits = pcm['bitsPerSample'] ?? pcm['bits_per_sample'] ?? 16;
    if (rate is! int ||
        rate < 8000 ||
        rate > 384000 ||
        channels is! int ||
        channels < 1 ||
        channels > 8 ||
        bits is! int ||
        !const [8, 16, 24, 32].contains(bits) ||
        bytes.length % (channels * bits ~/ 8) != 0) {
      throw const FormatException('无效或不完整的 PCM 音频');
    }
    final wav = Uint8List(44 + bytes.length);
    final header = ByteData.sublistView(wav);
    void ascii(int offset, String value) =>
        wav.setRange(offset, offset + value.length, asciiEncode(value));
    ascii(0, 'RIFF');
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    ascii(36, 'data');
    header.setUint32(4, bytes.length + 36, Endian.little);
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, channels, Endian.little);
    header.setUint32(24, rate, Endian.little);
    header.setUint32(28, rate * channels * bits ~/ 8, Endian.little);
    header.setUint16(32, channels * bits ~/ 8, Endian.little);
    header.setUint16(34, bits, Endian.little);
    header.setUint32(40, bytes.length, Endian.little);
    wav.setRange(44, wav.length, bytes);
    return wav;
  }

  static List<int> asciiEncode(String text) => text.codeUnits;
}
