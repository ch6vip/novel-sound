import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/native_narration.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'shared cache channel sends each transaction and its complete pin snapshot',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(NativeNarration.channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(NativeNarration.channel, null),
      );
      expect(
        await NativeNarration.cacheMaintenance(
          begin: true,
          session: 'dart-session',
          operation: 42,
          path: '/private/cache',
          pins: {'/private/cache/a.wav'},
          capacityBytes: 100,
        ),
        isTrue,
      );
      expect(
        await NativeNarration.cacheMaintenance(
          begin: false,
          session: 'dart-session',
          operation: 42,
          path: '/private/cache',
          pins: {},
          capacityBytes: 100,
        ),
        isTrue,
      );
      expect(calls.first.method, 'nativeNarrationCacheBegin');
      expect(calls.first.arguments, {
        'session': 'dart-session',
        'operation': 42,
        'path': '/private/cache',
        'pins': ['/private/cache/a.wav'],
        'capacityBytes': 100,
      });
      expect(calls.last.method, 'nativeNarrationCacheEnd');
      expect((calls.last.arguments as Map)['pins'], isEmpty);
      expect((calls.last.arguments as Map)['operation'], 42);
    },
  );
}
