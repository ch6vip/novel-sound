import 'dart:io';
import 'dart:typed_data' show Endian;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_http_tts_cache.dart';
import 'package:fqapp/services/system_tts_file_synthesizer.dart';

import 'support/tts_wave.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = SystemTtsFileSynthesizer.channel;
  late Directory dir;
  late LegadoHttpTtsCache cache;
  late Future<String> Function() respond;
  var attempts = 0;

  Future<String> stage(Uint8List bytes) async {
    final file = File('${dir.path}/speech-$attempts.wav');
    await file.writeAsBytes(bytes);
    return file.path;
  }

  setUp(() async {
    attempts = 0;
    SystemTtsFileSynthesizer.resetCapabilities();
    dir = await Directory.systemTemp.createTemp('system-tts-');
    cache = LegadoHttpTtsCache(directory: () async => dir);
    respond = () => stage(ttsWave());
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'fileSynthesisSupported') return true;
      if (call.method == 'synthesizeFile') {
        attempts++;
        return respond();
      }
      return null;
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    SystemTtsFileSynthesizer.resetCapabilities();
    await cache.trim();
    await dir.delete(recursive: true);
  });
  Future<HttpTtsCachedClip> obtain({
    BackendRequest? request,
    Future<bool> Function(File)? validate,
  }) {
    final cancellation = request ?? BackendRequest();
    return cache.obtain(
      key: 'clip',
      cancellation: cancellation,
      validateFile: validate ?? SystemTtsFileSynthesizer.validateFile,
      shouldRetry: SystemTtsFileSynthesizer.shouldRetry,
      synthesize: () => SystemTtsFileSynthesizer().synthesize(
        text: '私密正文',
        engine: 'engine',
        voice: 'voice',
        rate: 1,
        pitch: 1,
        cancellation: cancellation,
      ),
    );
  }

  SystemTtsFileCapability observed() =>
      SystemTtsFileSynthesizer.capability('engine', 'voice');

  test('validates chunk size, padding, frame alignment and payload', () {
    expect(isSystemTtsWav(ttsWave()), isTrue);
    expect(isSystemTtsWav(ttsWave(metadata: true)), isTrue);
    final valid = ttsWave();
    for (var length = 0; length < valid.length; length++) {
      expect(isSystemTtsWav(Uint8List.sublistView(valid, 0, length)), isFalse);
    }
    for (final mutation in [
      (0, 0),
      (8, 0),
      (16, 0),
      (22, 0),
      (32, 0),
      (34, 0),
      (36, 0),
      (40, 0),
      (40, 63),
      (40, 65),
    ]) {
      final bytes = ttsWave()..[mutation.$1] = mutation.$2;
      expect(isSystemTtsWav(bytes), isFalse, reason: '$mutation');
    }
    expect(isSystemTtsWav(Uint8List(100)), isFalse);
    final silent = ttsWave()..fillRange(44, valid.length, 0);
    expect(isSystemTtsWav(silent), isFalse);
    silent.last = 1;
    expect(isSystemTtsWav(silent), isTrue);
  });
  test(
    'extensible WAV requires a bounded extension and complete subtype GUID',
    () {
      for (final format in [1, 3]) {
        final pcm = ttsWave();
        final bytes = Uint8List.fromList([
          ...pcm.take(36),
          22,
          0,
          16,
          0,
          4,
          0,
          0,
          0,
          format,
          0,
          0,
          0,
          0,
          0,
          16,
          0,
          128,
          0,
          0,
          170,
          0,
          56,
          155,
          113,
          ...pcm.skip(36),
        ]);
        final data = ByteData.sublistView(bytes);
        data.setUint32(4, bytes.length - 8, Endian.little);
        data.setUint32(16, 40, Endian.little);
        data.setUint16(20, 0xfffe, Endian.little);
        if (format == 3) {
          data.setUint32(28, 64000, Endian.little);
          bytes[32] = 4;
          bytes[34] = bytes[38] = 32;
        }
        expect(isSystemTtsWav(bytes), isTrue);
        for (final (index, value) in [
          (36, 21),
          (36, 23),
          (38, bytes[34] + 1),
          (44, 2),
          for (var i = 45; i < 60; i++) (i, bytes[i] ^ 1),
        ]) {
          final forged = Uint8List.fromList(bytes)..[index] = value;
          expect(isSystemTtsWav(forged), isFalse, reason: 'offset $index');
        }
      }
    },
  );

  for (final competing in [false, true]) {
    for (final duringValidation in [false, true]) {
      test(
        'evicted hit at validation=$duringValidation, competing=$competing is a miss',
        () async {
          final candidate = File('${dir.path}/clip.wav');
          if (competing) {
            respond = () async {
              await candidate.writeAsBytes(ttsWave());
              return stage(ttsWave());
            };
          } else {
            await candidate.writeAsBytes(ttsWave());
          }
          var checks = 0;
          final clip = await obtain(
            validate: (file) async {
              checks++;
              await file.delete();
              if (duringValidation) await file.length();
              return true; // The subsequent timestamp update races eviction.
            },
          );
          expect(checks, 1);
          expect(attempts, 1);
          expect(await clip.file.readAsBytes(), ttsWave());
          clip.release();
        },
      );
    }
  }
  test(
    'evicted pinned file cannot be republished at its leased path',
    () async {
      final old = await obtain();
      await old.file.delete();
      final replacement = await obtain();
      expect(old.isValid, isFalse);
      expect(replacement.file.path, isNot(old.file.path));
      expect(await old.file.exists(), isFalse);
      old.release();
      replacement.release();
      await cache.trim();
      await replacement.file.delete();
      final fresh = await obtain();
      expect(fresh.file.path, old.file.path);
      fresh.release();
    },
  );

  test(
    'capability requires a valid live output from that engine and voice',
    () async {
      expect(await SystemTtsFileSynthesizer.supported(), isTrue);
      expect(observed(), SystemTtsFileCapability.unknown);
      (await obtain()).release();
      expect(observed(), SystemTtsFileCapability.available);
      expect(
        SystemTtsFileSynthesizer.capability('other', 'voice'),
        SystemTtsFileCapability.unknown,
      );
      expect(
        SystemTtsFileSynthesizer.capability('engine', 'other'),
        SystemTtsFileCapability.unknown,
      );
      SystemTtsFileSynthesizer.resetCapabilities();
      (await obtain()).release();
      expect(attempts, 1);
      expect(observed(), SystemTtsFileCapability.unknown);
    },
  );
  test(
    'reset while synthesis is pending ignores old capability evidence',
    () async {
      respond = () {
        SystemTtsFileSynthesizer.resetCapabilities();
        return stage(ttsWave());
      };
      (await obtain()).release();
      expect(observed(), SystemTtsFileCapability.unknown);
    },
  );
  test(
    'invalid output is removed and never published, only one retry',
    () async {
      respond = () => stage(Uint8List(100));
      await expectLater(
        obtain(),
        throwsA(
          isA<SystemTtsFileFailure>().having(
            (e) => e.kind,
            'kind',
            SystemTtsFileFailureKind.malformed,
          ),
        ),
      );
      expect(attempts, 2);
      expect(observed(), SystemTtsFileCapability.unknown);
      expect(await dir.list().toList(), isEmpty);
    },
  );
  test('empty file retries once and recovers', () async {
    respond = () => stage(attempts == 1 ? Uint8List(44) : ttsWave());
    final clip = await obtain();
    expect(attempts, 2);
    expect(await clip.file.readAsBytes(), ttsWave());
    expect(observed(), SystemTtsFileCapability.available);
    clip.release();
  });
  test('corrupt hit is replaced without deleting a pinned clip', () async {
    final old = await obtain();
    await old.file.writeAsBytes(Uint8List(78));
    final fresh = await obtain();
    expect(attempts, 2);
    expect(fresh.file.path, isNot(old.file.path));
    expect(old.isValid, isFalse);
    expect(await old.file.exists(), isTrue);
    old.release();
    await cache.trim();
    expect(await old.file.exists(), isFalse);
    expect(await fresh.file.readAsBytes(), ttsWave());
    fresh.release();
  });
  test(
    'concurrent publication checks the competing file before reuse',
    () async {
      respond = () async {
        await File('${dir.path}/clip.wav').writeAsBytes(Uint8List(91));
        return stage(ttsWave());
      };
      final clip = await obtain();
      expect(await clip.file.readAsBytes(), ttsWave());
      clip.release();
    },
  );
  test(
    'cancellation suppresses late results, capability writes and retries',
    () async {
      final request = BackendRequest();
      respond = () async {
        final file = await stage(ttsWave());
        request.cancel();
        return file;
      };
      await expectLater(
        obtain(request: request),
        throwsA(isA<BackendRequestAborted>()),
      );
      expect(observed(), SystemTtsFileCapability.unknown);
      expect(attempts, 1);
      expect(await dir.list().toList(), isEmpty);
    },
  );
  for (final (reason, code, kind, tries, fallback) in [
    ('rejected', -1, SystemTtsFileFailureKind.rejected, 1, true),
    ('synthesis', -5, SystemTtsFileFailureKind.synthesis, 2, true),
    ('synthesis', -6, SystemTtsFileFailureKind.network, 2, false),
    ('synthesis', -8, SystemTtsFileFailureKind.invalid, 1, false),
    ('synthesis', -9, SystemTtsFileFailureKind.voice, 1, false),
    ('timeout', null, SystemTtsFileFailureKind.timeout, 1, true),
    ('stopped', null, SystemTtsFileFailureKind.stopped, 1, false),
    ('cancelled', null, SystemTtsFileFailureKind.cancelled, 1, false),
  ]) {
    test(
      'classifies $reason $code and retains only safe diagnostics',
      () async {
        respond = () async => throw PlatformException(
          code: 'file_synthesis_failed',
          message: '私密正文',
          details: {'kind': reason, 'nativeCode': code, 'data': '私密正文'},
        );
        await expectLater(
          obtain(),
          throwsA(
            isA<SystemTtsFileFailure>()
                .having((e) => e.kind, 'kind', kind)
                .having((e) => e.nativeCode, 'code', code)
                .having((e) => e.canFallback, 'fallback', fallback)
                .having((e) => e.toString(), 'safe', isNot(contains('私密正文'))),
          ),
        );
        expect(attempts, tries);
        expect(
          observed(),
          reason == 'rejected'
              ? SystemTtsFileCapability.rejected
              : SystemTtsFileCapability.unknown,
        );
      },
    );
  }
}
