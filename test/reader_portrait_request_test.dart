import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/ai_reading/ai_credentials.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/reader_ai_features.dart';
import 'support/secure_key_storage_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'chapter text stays on the text route, only a chosen reference uses an edit request',
    () async {
      final root = await Directory.systemTemp.createTemp('portrait-request-');
      Hive.init(root.path);
      addTearDown(() async {
        await Hive.close();
        await root.delete(recursive: true);
      });
      mockSecureKeyStorage();
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => root.path,
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/ai_request'),
        (call) async => call.method == 'acquire' ? 'test-lease' : null,
      );
      final calls = <http.Request>[];
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
      );
      final client = MockClient((request) async {
        calls.add(request);
        final chat = request.url.path.endsWith('chat/completions');
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              if (chat)
                'choices': [
                  {
                    'message': {
                      'role': 'assistant',
                      'content': jsonEncode({
                        'scene': 'clicked',
                        'description': '白衣',
                        'quotes': ['白衣如雪'],
                      }),
                    },
                    'finish_reason': 'stop',
                  },
                ]
              else
                'data': [
                  {'b64_json': base64Encode(bytes)},
                ],
              'usage': {
                'prompt_tokens': 10,
                'completion_tokens': 8,
                'total_tokens': 18,
              },
            }),
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      await http.runWithClient(() async {
        final features = ReaderAiFeaturesStore.instance;
        await features.load();
        final settings = AiSettingsStore.instance;
        for (final feature in [
          ReaderAiFeature.characters,
          ReaderAiFeature.scene,
        ]) {
          final id = feature.name;
          await settings.upsertProvider(
            AiProviderProfile(
              id: id,
              label: id,
              baseUrl: 'https://$id.invalid/v1',
              credentialRef: 'key-$id',
              outputMode: AiOutputMode.jsonObject,
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
            ),
          );
          await AiCredentialStore.instance.write('key-$id', 'mock-$id');
          await features.saveRoute(
            feature,
            ReaderAiFeatureRoute(providerId: id, modelId: 'model-$id'),
          );
        }
        await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
        await features.savePortraitStyle('book', 'campus');
        await features.savePortraitImageSize('book', '1024x1536');
        final result = await features.extractCharacterLook(
          chapterTitle: '骤雨初歇',
          bookId: 'book',
          chapterId: 'chapter',
          name: '小林',
          text: '小林白衣如雪，窗外细雨。',
          offset: 3,
        );
        expect(result.description, '白衣');
        expect(calls.single.url.host, 'characters.invalid');
        expect(utf8.decode(calls.single.bodyBytes), contains('窗外细雨'));
        expect(utf8.decode(calls.single.bodyBytes), contains('骤雨初歇'));
        final photo = await features.generateCharacterPortrait(
          bookId: 'book',
          chapterId: 'chapter',
          name: '小林',
          prompt: result.description,
          gender: '女',
          reference: bytes,
        );
        expect(photo, bytes);
        final edit = calls.last;
        expect(edit.url.toString(), 'https://scene.invalid/v1/images/edits');
        expect(
          edit.headers['content-type'],
          startsWith('multipart/form-data; boundary='),
        );
        final payload = utf8.decode(edit.bodyBytes, allowMalformed: true);
        expect(payload, contains('name="image"'));
        expect(payload, contains('1024x1536'));
        expect(payload, contains('角色为女性'));
        expect(payload, contains(portraitTemplates['campus']!.prompt));
        expect(payload, isNot(contains('窗外细雨')));
        expect(payload, isNot(contains('骤雨初歇')));
        expect(payload, isNot(contains('白衣如雪')));
        expect(edit.headers['authorization'], 'Bearer mock-scene');
        expect(features.scenesFor('book'), isEmpty);
        await features.generateCharacterPortrait(
          bookId: 'book',
          chapterId: 'chapter',
          name: '小林',
          prompt: '冬装',
          styleId: '',
          imageSizeKey: '',
        );
        expect(calls.last.url.path, '/v1/images/generations');
        final json = jsonDecode(utf8.decode(calls.last.bodyBytes)) as Map;
        expect(json.containsKey('size'), isFalse);
        expect(json['prompt'], isNot(contains('容貌参考')));
        expect(json['prompt'], isNot(contains('角色为')));
        expect(
          json['prompt'],
          isNot(contains(portraitTemplates['campus']!.prompt)),
        );
        const changed = (
          providerId: 'scene',
          baseUrl: 'https://changed.invalid/v1',
          modelId: 'model-scene',
        );
        for (final changedPrompt in [true, false]) {
          await expectLater(
            features.generateCharacterPortrait(
              bookId: 'book',
              chapterId: 'chapter',
              name: '小林',
              prompt: '冬装',
              confirmedDestination: changedPrompt
                  ? features.portraitDestination(ReaderAiFeature.scene)
                  : changed,
              confirmedPrompt: changedPrompt ? '旧画风' : null,
              reference: bytes,
            ),
            throwsA(
              isA<AiNetworkException>().having(
                (e) => e.code,
                'code',
                changedPrompt ? 'PROMPT_CHANGED' : 'PROVIDER_CHANGED',
              ),
            ),
          );
        }
        await expectLater(
          features.extractCharacterLook(
            bookId: 'book',
            chapterId: 'chapter',
            name: '小林',
            text: '小林白衣如雪',
            offset: 0,
            confirmedDestination: changed,
          ),
          throwsA(
            isA<AiNetworkException>().having(
              (e) => e.code,
              'code',
              'PROVIDER_CHANGED',
            ),
          ),
        );
        expect(calls, hasLength(3));
        await settings.saveDevice(const AiDeviceSettings(cloudConsent: false));
        await expectLater(
          features.extractCharacterLook(
            bookId: 'book',
            chapterId: 'chapter',
            name: '林默',
            text: '禁止发送',
            offset: 0,
          ),
          throwsA(isA<AiNetworkException>()),
        );
        expect(calls, hasLength(3));
      }, () => client);
    },
  );
}
