import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/ai_reading/ai_budget.dart';
import 'package:fqapp/services/ai_reading/ai_credentials.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/reader_ai_features.dart';

import 'support/secure_key_storage_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('image protocol selection survives route serialization', () {
    for (final protocol in AiImageProtocol.values) {
      final route = ReaderAiFeatureRoute(
        providerId: 'image-provider',
        modelId: 'image-model',
        imageProtocol: protocol,
      );
      expect(
        ReaderAiFeatureRoute.fromJson(route.toJson()).imageProtocol,
        protocol,
      );
      expect(route.copyWith(modelId: 'another-model').imageProtocol, protocol);
    }
    expect(
      ReaderAiFeatureRoute.fromJson({'modelId': 'legacy'}).imageProtocol,
      AiImageProtocol.auto,
    );
  });

  test(
    'native portrait transports keep consent, references and CDN credentials isolated',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'native-portrait-request-',
      );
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
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
      );
      final calls = <http.Request>[];
      final client = MockClient((request) async {
        calls.add(request);
        if (request.url.host == 'cdn.invalid') {
          expect(request.headers.containsKey('authorization'), isFalse);
          expect(request.headers.containsKey('x-goog-api-key'), isFalse);
          return http.Response.bytes(png, 200);
        }
        final fields = jsonDecode(request.body) as Map;
        expect(request.url.query, isEmpty);
        expect(request.body, isNot(contains('mock-native-secret')));
        expect(request.body, isNot(contains('章节原文禁止发送')));
        if (request.url.path.contains(':generateContent')) {
          expect(request.headers['x-goog-api-key'], 'mock-native-secret');
          expect(request.headers.containsKey('authorization'), isFalse);
          expect(fields['generationConfig']['imageConfig'], {
            'aspectRatio': '3:4',
            'imageSize': '4K',
          });
          expect(
            fields['contents'][0]['parts'][1]['inlineData']['data'],
            base64Encode(png),
          );
          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'finishReason': 'STOP',
                  'content': {
                    'parts': [
                      {
                        'inlineData': {
                          'mimeType': 'image/png',
                          'data': base64Encode(png),
                        },
                      },
                    ],
                  },
                },
              ],
            }),
            200,
          );
        }
        expect(request.headers['authorization'], 'Bearer mock-native-secret');
        if (fields['model'] == 'doubao-seedream-5-0-lite') {
          expect(fields['size'], '2592x3456');
          expect(fields['image'], 'data:image/png;base64,${base64Encode(png)}');
          return http.Response(
            jsonEncode({
              'data': [
                {
                  'url':
                      'https://cdn.invalid/generated.png?signature=public-test',
                },
              ],
            }),
            200,
          );
        }
        expect(fields['model'], 'agnes-image-2.5-flash');
        expect(fields['size'], '3K');
        expect(fields['ratio'], '3:4');
        expect(fields['extra_body']['image'], [
          'data:image/png;base64,${base64Encode(png)}',
        ]);
        return http.Response(
          jsonEncode({
            'data': [
              {'b64_json': base64Encode(png)},
            ],
          }),
          200,
        );
      });
      await http.runWithClient(() async {
        final features = ReaderAiFeaturesStore.instance;
        await features.load();
        final settings = AiSettingsStore.instance;
        await settings.upsertProvider(
          AiProviderProfile(
            id: 'native-image',
            label: 'native-image',
            baseUrl: 'https://image-proxy.invalid/v1beta',
            credentialRef: 'native-key',
            outputMode: AiOutputMode.jsonObject,
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
          ),
        );
        await AiCredentialStore.instance.write(
          'native-key',
          'mock-native-secret',
        );
        await features.saveRoute(
          ReaderAiFeature.scene,
          const ReaderAiFeatureRoute(
            providerId: 'native-image',
            modelId: 'gemini-3-pro-image-preview',
            imageProtocol: AiImageProtocol.gemini,
          ),
        );
        await expectLater(
          features.generateCharacterPortrait(
            bookId: 'native-book',
            chapterId: 'chapter',
            name: '小林',
            prompt: '冬装立绘',
            confirmedImageProtocol: AiImageProtocol.openAi,
          ),
          throwsA(
            isA<AiNetworkException>().having(
              (error) => error.code,
              'code',
              'PROVIDER_CHANGED',
            ),
          ),
        );
        expect(calls, isEmpty);
        await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
        await AiStore.instance.init();
        final beforeBudget = await AiBudgetService.instance.snapshot(
          'native-book',
        );
        final beforeRuns = (await AiStore.instance.runs()).length;
        for (final invalid in [
          (
            protocol: AiImageProtocol.gemini,
            model: 'gemini-3-pro-image-preview',
            size: '3:4/3K',
            reference: png,
          ),
          (
            protocol: AiImageProtocol.ark,
            model: 'doubao-seedream-3-0-t2i',
            size: '',
            reference: png,
          ),
          (
            protocol: AiImageProtocol.agnes,
            model: 'agnes-image-2.0-flash',
            size: '3:4/4K',
            reference: png,
          ),
          (
            protocol: AiImageProtocol.gemini,
            model: 'gemini-3-pro-image-preview',
            size: '',
            reference: (Uint8List(8 * 1024 * 1024 + 1)
              ..setRange(0, png.length, png)),
          ),
        ]) {
          await features.saveRoute(
            ReaderAiFeature.scene,
            ReaderAiFeatureRoute(
              providerId: 'native-image',
              modelId: invalid.model,
              imageProtocol: invalid.protocol,
            ),
          );
          await expectLater(
            features.generateCharacterPortrait(
              bookId: 'native-book',
              chapterId: 'chapter',
              name: '小林',
              prompt: '冬装立绘',
              imageSizeKey: invalid.size,
              reference: invalid.reference,
            ),
            throwsA(isA<AiNetworkException>()),
          );
        }
        final afterBudget = await AiBudgetService.instance.snapshot(
          'native-book',
        );
        expect(
          afterBudget.book.totalRequestCount,
          beforeBudget.book.totalRequestCount,
        );
        expect(
          afterBudget.book.totalTaskCount,
          beforeBudget.book.totalTaskCount,
        );
        expect((await AiStore.instance.runs()).length, beforeRuns);
        expect(await AiStore.instance.requests(), isEmpty);
        expect(calls, isEmpty);
        for (final choice in [
          (
            protocol: AiImageProtocol.gemini,
            model: 'gemini-3-pro-image-preview',
            size: '3:4/4K',
          ),
          (
            protocol: AiImageProtocol.ark,
            model: 'doubao-seedream-5-0-lite',
            size: '3:4/2592x3456',
          ),
          (
            protocol: AiImageProtocol.agnes,
            model: 'agnes-image-2.5-flash',
            size: '3:4/3K',
          ),
        ]) {
          await features.saveRoute(
            ReaderAiFeature.scene,
            ReaderAiFeatureRoute(
              providerId: 'native-image',
              modelId: choice.model,
              imageProtocol: choice.protocol,
            ),
          );
          await settings.saveDevice(
            const AiDeviceSettings(cloudConsent: false),
          );
          final before = calls.length;
          await expectLater(
            features.generateCharacterPortrait(
              bookId: 'native-book',
              chapterId: '章节原文禁止发送',
              name: '小林',
              prompt: '冬装立绘',
              reference: png,
              imageSizeKey: choice.size,
            ),
            throwsA(isA<AiNetworkException>()),
          );
          expect(calls.length, before);
          await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
          expect(
            await features.generateCharacterPortrait(
              bookId: 'native-book',
              chapterId: '章节原文禁止发送',
              name: '小林',
              prompt: '冬装立绘',
              reference: png,
              imageSizeKey: choice.size,
            ),
            png,
          );
        }
        expect(calls, hasLength(4));
        expect(
          calls.where((request) => request.url.host == 'cdn.invalid'),
          hasLength(1),
        );
        expect(features.scenesFor('native-book'), isEmpty);
      }, () => client);
    },
  );
}
