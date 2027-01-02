import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'backend_transport.dart';
import 'legado_http_tts_cache.dart';
import 'platform_channel.dart';

/// Exposes a single growing input to the foreground decoder, while the
/// original scheduler and cache retain ownership of the complete synthesis.
class ReadAloudLiveAudio {
  ReadAloudLiveAudio(this.bookId, this.request);
  static const _channel = AppMethodChannel('fqapp/native_player');
  final String bookId;
  final BackendRequest request;
  final _ready = Completer<HttpTtsCachedClip>();
  final _settled = Completer<void>();
  HttpTtsCachedClip? _cached;
  String? _path;
  bool _disabled = false, _released = false, _failed = false;
  bool _encoded = false;
  static const _chunkSize = 256 * 1024;
  int _bytes = 0;
  (int, int)? _format;
  bool get started => _ready.isCompleted && _path != null;
  bool get _stopped => request.isCancelled || _released || _disabled;

  Future<T?> _call<T>(String action, Map<String, Object> arguments) async {
    try {
      final kind = _encoded ? 'Encoded' : 'Pcm';
      return await _channel.invokeMethod<T>('readAloud$action$kind', arguments);
    } catch (_) {
      // A missing or older bridge still supports complete audio files.
      return null;
    }
  }

  Future<String?> _open(Map<String, Object> options) async {
    if (_stopped) return null;
    final path = await _call<String>('Open', {'bookId': bookId, ...options});
    if (path == null || path.isEmpty) {
      _disabled = true;
      return null;
    }
    if (_stopped || _ready.isCompleted) {
      await _call<void>('Release', {'path': path});
      return null;
    }
    return _path = path;
  }

  // A retry before first audio gets a fresh stream and WAV header.
  Future<String?> openSystem() async {
    if (_path != null && !started) await _releasePath();
    return _open({'system': true});
  }

  void publish(String path) {
    if (_stopped || _ready.isCompleted || _path != path) return;
    _ready.complete(
      HttpTtsCachedClip.streaming(
        file: File(path),
        producer: request,
        settled: _settled.future,
        completed: () => _cached,
        valid: () => !_released && !_failed && !request.isCancelled,
        close: () {
          _released = true;
          if (_cached == null) request.cancel();
          _cached?.release();
          unawaited(_releasePath());
        },
      ),
    );
  }

  Future<void> append(int rate, int channels, Uint8List bytes) async {
    if (_stopped || bytes.isEmpty) return;
    if (_encoded ||
        rate < 8000 ||
        rate > 192000 ||
        channels < 1 ||
        channels > 2 ||
        _format != null && _format != (rate, channels)) {
      await _disable();
      return;
    }
    _format = (rate, channels);
    final path =
        _path ?? await _open({'sampleRate': rate, 'channels': channels});
    if (path == null || _stopped) return;
    for (final block in _blocks(bytes)) {
      if (_stopped) return;
      if (await _call<bool>('Append', {'path': path, 'bytes': block}) != true) {
        await _disable();
        return;
      }
      _bytes += block.length;
      if (_bytes >= channels * 2) publish(path);
    }
  }

  static Iterable<Uint8List> _blocks(Uint8List data) sync* {
    for (var start = 0; start < data.length; start += _chunkSize) {
      final end = start + _chunkSize;
      yield Uint8List.sublistView(
        data,
        start,
        end > data.length ? data.length : end,
      );
    }
  }

  // An incomplete probe belongs to just one HTTP response. Never append
  // bytes from a retry to it, even if the first response timed out mid-write.
  Future<bool> retryHttp() async {
    if (started) return false;
    if (_encoded) {
      _disabled = true;
      await _releasePath();
    }
    return true;
  }

  Future<void> appendEncoded(String type, Uint8List bytes) async {
    if (_stopped || bytes.isEmpty) return;
    if (_format != null) {
      await _disable();
      return;
    }
    _encoded = true;
    final path = _path ?? await _open({'mimeType': type});
    if (path == null || _stopped) return;
    for (final block in _blocks(bytes)) {
      if (_stopped) return;
      final result = await _call<Map>('Append', {'path': path, 'bytes': block});
      if (_stopped) return;
      if (result?['accepted'] != true) {
        await _disable();
        return;
      }
      if (result?['ready'] == true) publish(path);
    }
  }

  Future<void> _disable() async {
    _disabled = true;
    if (started) {
      _failed = true;
      await _call<bool>('End', {'path': _path!, 'success': false});
    } else {
      await _releasePath();
    }
  }

  Future<void> _releasePath() async {
    final path = _path;
    _path = null;
    if (path != null) await _call<void>('Release', {'path': path});
  }

  Future<HttpTtsCachedClip> listen(Future<HttpTtsCachedClip> producer) {
    unawaited(_settle(producer));
    return _ready.future;
  }

  Future<void> _settle(Future<HttpTtsCachedClip> producer) async {
    try {
      final clip = await producer;
      if (_released) {
        clip.release();
      } else if (!_ready.isCompleted) {
        _ready.complete(clip);
        await _releasePath();
      } else {
        _cached = clip;
        if (!_failed &&
            _path != null &&
            await _call<bool>('End', {'path': _path!, 'success': true}) !=
                true) {
          await _disable();
        }
      }
    } catch (error, stack) {
      if (!_ready.isCompleted) {
        _ready.completeError(error, stack);
        await _releasePath();
      } else if (!_released) {
        await _disable();
      }
    } finally {
      _settled.complete();
    }
  }
}
