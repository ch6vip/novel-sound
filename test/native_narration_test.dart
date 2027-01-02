import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/native_narration.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(
    () async => root = await Directory.systemTemp.createTemp('native-plan-'),
  );
  tearDown(() async => root.delete(recursive: true));

  test(
    'service options are passed with start and updated for the same owner',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('fqapp/native_player');
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const options = {
        'cacheBytes': 5 * 1024 * 1024 * 1024,
        'mediaButtonParagraph': true,
        'pauseOnCall': true,
        'ignoreAudioFocus': true,
        'wakeLock': false,
        'thoughtEnabled': false,
      };
      await NativeNarration.start(
        'private-plan',
        chapter: 0,
        clip: 1,
        positionMs: 42,
        options: options,
      );
      expect((calls.single.arguments as Map)['options'], options);
      expect(await NativeNarration.configure('native_owner', options), true);
      expect(calls.last.method, 'nativeNarrationConfigure');
      expect(calls.last.arguments, {
        'owner': 'native_owner',
        'options': options,
      });
    },
  );

  test(
    'commits only after every chapter text and recipe has been written',
    () async {
      final seen = <int>[];
      final directory = await NativeNarrationPlanWriter.write(
        root: root,
        owner: 'test',
        metadata: {'bookId': 'book'},
        count: 3,
        cancelled: () => false,
        chapter: (index) async {
          expect(await File('${root.path}/test/manifest.json').exists(), false);
          seen.add(index);
          return {'text': 'chapter $index', 'clips': []};
        },
      );
      expect(seen, [0, 1, 2]);
      expect(
        jsonDecode(
          await File('${directory.path}/manifest.json').readAsString(),
        ),
        {'version': 1, 'bookId': 'book', 'owner': 'test', 'count': 3},
      );
      expect(await File('${directory.path}/2.json').exists(), true);
    },
  );

  test(
    'cancellation during a chapter load deletes the incomplete plan',
    () async {
      var cancelled = false;
      await expectLater(
        NativeNarrationPlanWriter.write(
          root: root,
          owner: 'cancel',
          metadata: {},
          count: 3,
          cancelled: () => cancelled,
          chapter: (index) async {
            if (index == 1) cancelled = true;
            return {'text': '$index'};
          },
        ),
        throwsStateError,
      );
      expect(await Directory('${root.path}/cancel').exists(), false);
    },
  );

  test(
    'a source failure cannot leave a partially usable native queue',
    () async {
      await expectLater(
        NativeNarrationPlanWriter.write(
          root: root,
          owner: 'failed',
          metadata: {},
          count: 3,
          cancelled: () => false,
          chapter: (index) async {
            if (index == 2) throw StateError('offline');
            return {'text': '$index'};
          },
        ),
        throwsStateError,
      );
      expect(await Directory('${root.path}/failed').exists(), false);
    },
  );

  test(
    'prepared HTTP JSON preserves raw bytes, contentType and transport options',
    () {
      final rule = LegadoHttpTtsRule.fromJson({
        'name': 'native',
        'contentType': 'audio/mpeg',
        'url':
            'https://speech.example/tts,${jsonEncode({
              'method': 'POST',
              'retry': 2,
              'headers': {'X-Voice': 'test'},
              'body': {'text': '{{speakText}}', 'rate': '{{speakSpeed}}'},
            })}',
      });
      final request = LegadoHttpTtsSynthesizer.prepareRequest(
        rule: rule,
        text: '中文 "测试"\n下一行',
        rate: 1,
      );
      expect(request['method'], 'POST');
      expect(request['retry'], 2);
      expect(request['responseContentType'], 'audio/mpeg');
      expect(
        (request['headers'] as Map)['content-type'],
        contains('application/json'),
      );
      expect(jsonDecode(utf8.decode(base64Decode(request['body'] as String))), {
        'text': '中文 "测试" 下一行',
        'rate': '10',
      });
      expect(request['allowLocalTarget'], false);
    },
  );

  test('prepared form body keeps legacy charset bytes and literal escaping', () {
    final rule = LegadoHttpTtsRule.fromJson({
      'name': 'legacy',
      'url':
          'https://speech.example/tts,${jsonEncode({'method': 'POST', 'charset': 'gbk', 'body': 'text={{speakText}}'})}',
    });
    final request = LegadoHttpTtsSynthesizer.prepareRequest(
      rule: rule,
      text: '中文&+',
      rate: 1,
    );
    final body = ascii.decode(base64Decode(request['body'] as String));
    expect(body, contains('%D6%D0%CE%C4'));
    expect(body, contains('%26%2B'));
    expect((request['headers'] as Map)['content-type'], contains('gbk'));
  });
}
