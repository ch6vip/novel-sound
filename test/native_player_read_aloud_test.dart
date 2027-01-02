import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/native_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('fqapp/native_player');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  Object? measured;

  setUp(() {
    calls = [];
    measured = -18.4;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'analyzeReadAloudLoudness') return measured;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('local loudness measurement carries cancellation identity', () async {
    final result = await NativePlayer.analyzeReadAloudLoudness(
      '/data/user/0/app/cache/clip.mp3',
      requestId: 'session-1-piece-2',
    );
    expect(result, -18.4);
    expect(calls.single.arguments, {
      'filePath': '/data/user/0/app/cache/clip.mp3',
      'requestId': 'session-1-piece-2',
    });
    await NativePlayer.cancelReadAloudLoudness('session-1-piece-2');
    expect(calls.last.method, 'cancelReadAloudLoudness');
    expect(calls.last.arguments, {'requestId': 'session-1-piece-2'});
  });

  test('unsupported platforms do not invoke Android measurement', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(
      await NativePlayer.analyzeReadAloudLoudness('/tmp/clip.wav'),
      isNull,
    );
    await NativePlayer.cancelReadAloudLoudness('unused');
    expect(calls, isEmpty);
  });

  test('unavailable and nonfinite results preserve dynamic fallback', () async {
    measured = double.nan;
    expect(await NativePlayer.analyzeReadAloudLoudness('/cache/clip'), isNull);
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'unsupported');
    });
    expect(await NativePlayer.analyzeReadAloudLoudness('/cache/clip'), isNull);
  });

  test('cancellation can settle an outstanding native measurement', () async {
    final pending = Completer<double?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'analyzeReadAloudLoudness') return pending.future;
      if (call.method == 'cancelReadAloudLoudness') pending.complete(null);
      return null;
    });
    final result = NativePlayer.analyzeReadAloudLoudness(
      '/cache/clip',
      requestId: 'cancel-me',
    );
    await Future<void>.delayed(Duration.zero);
    await NativePlayer.cancelReadAloudLoudness('cancel-me');
    expect(await result, isNull);
  });
}
