import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'backend_transport.dart';
import 'legado_http_tts_synthesizer.dart';
import 'read_aloud_live_audio.dart';

/// Evidence from actual file synthesis only. Cache hits and bridge availability
/// say nothing about the currently installed voice pack.
enum SystemTtsFileCapability { unknown, available, rejected }

enum SystemTtsFileFailureKind {
  rejected('系统引擎拒绝文件合成', canFallback: true),
  empty('系统语音没有输出音频', retryable: true, canFallback: true),
  malformed('系统语音音频不完整或格式不受支持', retryable: true, canFallback: true),
  initialization('系统语音引擎初始化失败', retryable: true, canFallback: true),
  synthesis('系统语音合成失败', retryable: true, canFallback: true),
  network('系统语音引擎网络异常', retryable: true),
  voice('指定的音色或中文语音包不可用'),
  engine('指定的语音引擎不可用'),
  invalid('无效的系统语音参数'),
  storage('系统语音临时文件读写失败'),
  busy('系统语音合成忙碌', retryable: true),
  stopped('系统语音合成被中断'),
  cancelled('系统语音合成已取消'),
  // One native timeout already costs 30s of the 60s preparation deadline.
  timeout('系统语音合成超时', canFallback: true);

  const SystemTtsFileFailureKind(
    this.message, {
    this.retryable = false,
    this.canFallback = false,
  });
  final String message;
  final bool retryable;
  final bool canFallback;
}

/// Only forward known categories and numeric Android error codes. Vendor
/// messages may contain the sentence, voice names, or local paths.
class SystemTtsFileFailure extends PlatformException {
  SystemTtsFileFailure(this.kind, {this.nativeCode})
    : super(
        code: 'file_synthesis_failed',
        message: kind.message,
        details: {'kind': kind.name, 'nativeCode': nativeCode},
      );
  final SystemTtsFileFailureKind kind;
  final int? nativeCode;
  bool get retryable => kind.retryable;
  bool get canFallback => kind.canFallback;

  factory SystemTtsFileFailure.fromPlatform(PlatformException error) {
    final details = error.details;
    final raw = details is Map ? details['nativeCode'] : null;
    final code = raw is int ? raw : null;
    final reason = details is Map ? details['kind'] : null;
    var kind =
        SystemTtsFileFailureKind.values
            .where((it) => it.name == reason)
            .firstOrNull ??
        SystemTtsFileFailureKind.synthesis;
    if (kind == SystemTtsFileFailureKind.synthesis) {
      // android.speech.tts.TextToSpeech.ERROR_* constants.
      kind = switch (code) {
        -6 || -7 => SystemTtsFileFailureKind.network,
        -8 => SystemTtsFileFailureKind.invalid,
        -9 => SystemTtsFileFailureKind.voice,
        _ => kind,
      };
    }
    return SystemTtsFileFailure(kind, nativeCode: code);
  }
}

const _maxFileBytes = 40 * 1024 * 1024;

/// Validate the RIFF container before handing it to the decoder. Android
/// produces uncompressed samples. Metadata chunks can precede the payload.
bool isSystemTtsWav(Uint8List bytes) {
  if (bytes.length <= 44 || bytes.length > _maxFileBytes) return false;
  final data = ByteData.sublistView(bytes);
  int u32(int at) => data.getUint32(at, Endian.little);
  int u16(int at) => data.getUint16(at, Endian.little);
  String tag(int at) => String.fromCharCodes(bytes, at, at + 4);
  if (tag(0) != 'RIFF' || tag(8) != 'WAVE') return false;
  final limit = u32(4) + 8;
  if (limit > bytes.length || limit <= 44) return false;
  int? frame;
  var silence = 0;
  for (var offset = 12; offset + 8 <= limit;) {
    final kind = tag(offset);
    final size = u32(offset + 4);
    final start = offset + 8;
    if (size > limit - start) return false;
    if (kind == 'fmt ') {
      if (size < 16) return false;
      var format = u16(start);
      if (format == 0xfffe) {
        if (size < 40) return false;
        final extra = u16(start + 16);
        if (extra < 22 ||
            18 + extra > size ||
            u16(start + 18) > u16(start + 14)) {
          return false;
        }
        // KSDATAFORMAT_SUBTYPE_PCM / IEEE_FLOAT share the GUID suffix
        // 0000-0010-8000-00aa00389b71. Data1 is a full DWORD.
        if (u32(start + 28) != 0x00100000 ||
            u32(start + 32) != 0xaa000080 ||
            u32(start + 36) != 0x719b3800) {
          return false;
        }
        format = u32(start + 24);
      }
      final channels = u16(start + 2);
      final sampleRate = u32(start + 4);
      final bits = u16(start + 14);
      if (channels == 0 || sampleRate == 0) return false;
      final supported = switch (format) {
        1 => const {8, 16, 24, 32}.contains(bits),
        3 => bits == 32,
        _ => false,
      };
      if (!supported) return false;
      silence = bits == 8 ? 128 : 0;
      frame = channels * (bits ~/ 8);
      if (u16(start + 12) != frame || u32(start + 8) != sampleRate * frame) {
        return false;
      }
    } else if (kind == 'data') {
      if (frame == null || size < frame || size % frame != 0) return false;
      // A vendor may produce a completely silent buffer after reporting
      // success. Accept even the quietest nonzero sample, with no RMS cutoff.
      for (var i = start; i < start + size; i++) {
        if (bytes[i] != silence) return true;
      }
      return false;
    }
    offset = start + size + (size & 1);
  }
  return false;
}

/// Android's silent file engine is independent of the direct-speech engine.
/// Serialize across sessions: cancelling one request never stops its successor.
class SystemTtsFileSynthesizer {
  static const channel = MethodChannel('fqapp/system_tts');
  static const _pcm = MethodChannel('fqapp/read_aloud_file_pcm');
  static Future<void> _queue = Future<void>.value();
  static int _serial = 0;

  // Process-local, bounded observations. Never persist a transient issue as
  // a device policy. A settings recheck also discards stale pending results.
  static final _capabilities = <(String?, String?), SystemTtsFileCapability>{};
  static int _epoch = 0;
  static SystemTtsFileCapability capability(String? engine, String? voice) =>
      _capabilities[(engine, voice)] ?? SystemTtsFileCapability.unknown;
  static void resetCapabilities() {
    _epoch++;
    _capabilities.clear();
  }

  static bool shouldRetry(Object error) =>
      error is SystemTtsFileFailure && error.retryable;

  static Future<bool> validateFile(File file) async {
    try {
      final length = await file.length();
      return length > 44 &&
          length <= _maxFileBytes &&
          isSystemTtsWav(await file.readAsBytes());
    } on FileSystemException {
      return false;
    }
  }

  /// Whether the host exposes the bridge. Call [capability] for engine evidence.
  static Future<bool> supported() async {
    try {
      return await channel.invokeMethod<bool>('fileSynthesisSupported') == true;
    } on MissingPluginException {
      return false;
    }
  }

  static String key({
    required String text,
    required String? engine,
    required String? voice,
    required double rate,
    required double pitch,
  }) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            'android-system-file-v2-zh-default',
            engine,
            voice,
            rate,
            pitch,
            text,
          ]),
        ),
      )
      .toString();

  Future<LegadoHttpTtsAudio> synthesize({
    required String text,
    required String? engine,
    required String? voice,
    required double rate,
    required double pitch,
    required BackendRequest cancellation,
    ReadAloudLiveAudio? live,
  }) {
    final epoch = _epoch;
    void record(SystemTtsFileCapability state) {
      if (epoch != _epoch || cancellation.isCancelled) return;
      _capabilities.remove((engine, voice));
      _capabilities[(engine, voice)] = state;
      if (_capabilities.length > 64) {
        _capabilities.remove(_capabilities.keys.first);
      }
    }

    final result = _queue.then((_) async {
      if (cancellation.isCancelled) throw BackendRequestAborted('合成已取消');
      final id = 'file-${++_serial}';
      void cancel() {
        unawaited(
          channel
              .invokeMethod<void>('cancelFileSynthesis', {'id': id})
              .catchError((Object _) {}),
        );
      }

      cancellation.register(cancel);
      File? file;
      String? pcmPath;
      try {
        pcmPath = await live?.openSystem();
        if (cancellation.isCancelled) throw BackendRequestAborted('合成已取消');
        if (pcmPath != null) {
          // File synthesis is serialized. Ignore late vendor callbacks from
          // a previous attempt even if a new handler is already installed.
          _pcm.setMethodCallHandler((call) async {
            if (call.method == 'ready' && call.arguments == pcmPath) {
              live!.publish(pcmPath!);
            }
          });
        }
        final path = await channel.invokeMethod<String>('synthesizeFile', {
          'id': id,
          'pcmPath': ?pcmPath,
          'text': text,
          'engine': engine,
          'voice': voice,
          'rate': rate,
          'pitch': pitch,
        });
        if (path == null || path.isEmpty) {
          throw SystemTtsFileFailure(SystemTtsFileFailureKind.empty);
        }
        file = File(path);
        if (cancellation.isCancelled) throw BackendRequestAborted('合成已取消');
        final length = await file.length();
        if (length <= 44) {
          throw SystemTtsFileFailure(SystemTtsFileFailureKind.empty);
        }
        if (length > _maxFileBytes) {
          throw SystemTtsFileFailure(SystemTtsFileFailureKind.malformed);
        }
        final bytes = await file.readAsBytes();
        if (cancellation.isCancelled) throw BackendRequestAborted('合成已取消');
        if (!isSystemTtsWav(bytes)) {
          throw SystemTtsFileFailure(SystemTtsFileFailureKind.malformed);
        }
        record(SystemTtsFileCapability.available);
        return LegadoHttpTtsAudio(bytes: bytes, contentType: 'audio/wav');
      } on PlatformException catch (error) {
        if (cancellation.isCancelled) throw BackendRequestAborted('合成已取消');
        final failure = error is SystemTtsFileFailure
            ? error
            : SystemTtsFileFailure.fromPlatform(error);
        if (failure.kind == SystemTtsFileFailureKind.rejected) {
          record(SystemTtsFileCapability.rejected);
        }
        throw failure;
      } on FileSystemException {
        throw SystemTtsFileFailure(SystemTtsFileFailureKind.storage);
      } finally {
        if (pcmPath != null) _pcm.setMethodCallHandler(null);
        cancellation.unregister(cancel);
        if (file != null) {
          try {
            await file.delete();
          } on FileSystemException {
            // Cache eviction can race this cleanup.
          }
        }
      }
    });
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}

/// Match the direct engine's conservative loudness attenuation for PCM16 WAV.
/// Unsupported encodings keep their original level; quiet audio is not boosted.
double systemTtsWavGain(Uint8List bytes) {
  if (bytes.length < 44 ||
      String.fromCharCodes(bytes.take(4)) != 'RIFF' ||
      String.fromCharCodes(bytes.skip(8).take(4)) != 'WAVE') {
    return 1;
  }
  final data = ByteData.sublistView(bytes);
  var pcm16 = false;
  var sum = 0.0;
  var samples = 0;
  for (var offset = 12; offset + 8 <= bytes.length;) {
    final kind = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    final length = data.getUint32(offset + 4, Endian.little);
    final start = offset + 8;
    if (length > bytes.length - start) return 1;
    if (kind == 'fmt ' && length >= 16) {
      pcm16 =
          data.getUint16(start, Endian.little) == 1 &&
          data.getUint16(start + 14, Endian.little) == 16;
    } else if (kind == 'data' && pcm16) {
      for (var i = start; i + 1 < start + length; i += 2) {
        final value = data.getInt16(i, Endian.little) / 32768;
        if (value.abs() < .005) continue;
        sum += value * value;
        samples++;
      }
    }
    offset = start + length + (length & 1);
  }
  return samples < 1600 ? 1 : (.12 / math.sqrt(sum / samples)).clamp(.35, 1);
}
