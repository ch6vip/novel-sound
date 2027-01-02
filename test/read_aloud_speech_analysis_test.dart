import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/native_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('fqapp/native_player');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test(
    'shared PCM analysis returns measured windows and loudness through the channel',
    () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return {
          'lufs': -23.5,
          'speech': {
            'durationMs': 1000,
            'firstMs': 80,
            'lastMs': 920,
            'pauses': [
              [420, 580],
            ],
          },
        };
      });
      final analysis = await NativePlayer.analyzeReadAloudSpeech(
        '/app/cache/speech.wav',
        requestId: 'window',
      );
      expect(received?.method, 'analyzeReadAloudSpeech');
      expect(received?.arguments, {
        'filePath': '/app/cache/speech.wav',
        'requestId': 'window',
      });
      expect(analysis?.lufs, -23.5);
      final timing = analysis!.speech!.timing(
        '甲乙，丙丁。',
        const Duration(seconds: 2),
      )!;
      expect(timing.offset(const Duration(milliseconds: 1000)), 1);
      expect(timing.position(2), const Duration(milliseconds: 1160));
    },
  );

  test(
    'missing support and malformed optional windows preserve playback fallback',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      expect(
        await NativePlayer.analyzeReadAloudSpeech('/app/cache/speech.wav'),
        isNull,
      );
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'lufs': double.nan,
          'speech': {'durationMs': -1},
        },
      );
      final analysis = await NativePlayer.analyzeReadAloudSpeech(
        '/app/cache/speech.wav',
      );
      expect(analysis?.lufs, isNull);
      expect(analysis?.speech, isNull);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'cancelled'),
      );
      expect(
        await NativePlayer.analyzeReadAloudSpeech('/app/cache/speech.wav'),
        isNull,
      );
    },
  );
}
