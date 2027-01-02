import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_credentials.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/read_aloud_board_recovery.dart';
import 'package:fqapp/services/reader_ai_features.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/secure_key_storage_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = AiSettingsStore.instance;
  late final features = ReaderAiFeaturesStore.instance;
  final recovery = ReadAloudBoardRecovery();
  const route = ReaderAiFeatureRoute(providerId: 'main', modelId: 'reader');
  late Map<String, String> secureValues;
  late AiProviderProfile provider;

  setUpAll(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final directory = await Directory.systemTemp.createTemp(
      'recovery-settings-',
    );
    Hive.init(directory.path);
    SharedPreferences.setMockInitialValues({});
    secureValues = mockSecureKeyStorage();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
    await settings.init();
    await features.load();
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await Hive.close();
      await directory.delete(recursive: true);
    });
  });

  setUp(() async {
    secureValues = mockSecureKeyStorage();
    await settings.saveGlobal(const AiGlobalSettings(enabled: true));
    await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
    await settings.clearBookOverrides('book');
    await settings.clearBookOverrides('other-book');
    provider = AiProviderProfile(
      id: 'main',
      label: 'Main',
      baseUrl: 'https://main.invalid/v1',
      credentialRef: 'main-key',
      outputMode: AiOutputMode.jsonObject,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    await settings.upsertProvider(provider);
    await settings.upsertProvider(
      AiProviderProfile(
        id: 'other',
        label: 'Other',
        baseUrl: 'https://other.invalid/v1',
        credentialRef: 'other-key',
        outputMode: AiOutputMode.jsonObject,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );
    await features.saveRoute(ReaderAiFeature.characters, route);
  });

  Future<void> grant() => recovery.enable(
    'owner',
    'scope',
    {
      'chapter': ['signature', 2],
    },
    bookId: 'book',
    providerId: 'main',
    credentialRef: 'main-key',
  );

  Future<void> expectRevoked() async {
    expect(await ReadAloudBoardRecovery().read('owner', 'scope'), isNull);
  }

  test('global AI disable survives re-enabling without any player', () async {
    await grant();
    await settings.saveGlobal(const AiGlobalSettings(enabled: false));
    await settings.saveGlobal(const AiGlobalSettings(enabled: true));
    await expectRevoked();
  });

  test('book disable survives re-enabling without any player', () async {
    await grant();
    await settings.setBookOverride('book', 'enabled', false);
    await settings.setBookOverride('book', 'enabled', true);
    await expectRevoked();
  });

  test(
    'clearing a book override revokes when the global fallback is off',
    () async {
      await settings.saveGlobal(const AiGlobalSettings(enabled: false));
      await settings.setBookOverride('book', 'enabled', true);
      await grant();
      await settings.clearBookOverrides('book');
      await settings.setBookOverride('book', 'enabled', true);
      await expectRevoked();
    },
  );

  for (final disabledDevice in [false, true]) {
    test(
      'device ${disabledDevice ? 'disable' : 'consent withdrawal'} survives restoring settings',
      () async {
        await grant();
        await settings.saveDevice(
          AiDeviceSettings(
            cloudConsent: disabledDevice,
            deviceDisabled: disabledDevice,
          ),
        );
        await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
        await expectRevoked();
      },
    );
  }

  for (final remove in [false, true]) {
    test(
      'rotation at the same reference revokes recovery, delete=$remove',
      () async {
        final credentials = AiCredentialStore.instance;
        await credentials.write('main-key', 'fixture-A');
        await grant();
        await credentials.write('other-key', 'fixture-B');
        expect(await recovery.read('owner', 'scope'), isNotNull);
        if (remove) {
          await credentials.delete('main-key');
          await expectRevoked();
        }
        await credentials.write('main-key', 'fixture-C');
        await expectRevoked();
        expect(await credentials.read('main-key'), 'fixture-C');
      },
    );
  }

  for (final change in ['address', 'credential', 'delete']) {
    test(
      'provider $change invalidates recovery even after restoring it',
      () async {
        await grant();
        switch (change) {
          case 'address':
            await settings.upsertProvider(
              provider.copyWith(baseUrl: 'https://changed.invalid/v1'),
            );
          case 'credential':
            await settings.upsertProvider(
              provider.copyWith(credentialRef: 'changed-key'),
            );
          case 'delete':
            await settings.deleteProvider(provider.id);
        }
        await settings.upsertProvider(provider);
        await expectRevoked();
      },
    );
  }

  test(
    'character context route changes remain revoked when changed back',
    () async {
      await grant();
      await features.saveRoute(
        ReaderAiFeature.characters,
        route.copyWith(contextWindow: 4096, outputTokenLimit: 512),
      );
      await features.saveRoute(ReaderAiFeature.characters, route);
      await expectRevoked();
    },
  );

  test(
    'unrelated settings preserve the exact existing recovery grant',
    () async {
      await grant();
      final before = await recovery.read('owner', 'scope');
      await settings.setBookOverride('other-book', 'enabled', false);
      await settings.upsertProvider(
        settings
            .provider('other')!
            .copyWith(baseUrl: 'https://changed.invalid/v1'),
      );
      await settings.deleteProvider('other');
      await settings.upsertProvider(provider.copyWith(label: 'Renamed'));
      await settings.setBehaviorPrompt('book', '自定义阅读说明');
      await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
      await features.saveRoute(ReaderAiFeature.characters, route);
      await features.saveRoute(
        ReaderAiFeature.scene,
        const ReaderAiFeatureRoute(providerId: 'other', modelId: 'image'),
      );
      expect(await recovery.read('owner', 'scope'), before);
    },
  );

  for (final operation in ['device', 'route']) {
    test(
      'a secure-store failure blocks the $operation change explicitly',
      () async {
        await grant();
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          const MethodChannel('fqapp/secure_keys'),
          (call) async {
            final key = (call.arguments as Map)['key'] as String;
            if (call.method == 'read') return secureValues[key];
            throw PlatformException(code: 'SECURE_STORE_UNAVAILABLE');
          },
        );
        try {
          await expectLater(
            operation == 'device'
                ? settings.saveDevice(
                    const AiDeviceSettings(cloudConsent: false),
                  )
                : features.saveRoute(
                    ReaderAiFeature.characters,
                    route.copyWith(modelId: 'changed'),
                  ),
            throwsA(
              isA<StateError>().having(
                (error) => error.message,
                'message',
                contains('恢复授权失败'),
              ),
            ),
          );
          expect(settings.device.hasCloudConsent, isTrue);
          expect(
            features.route(ReaderAiFeature.characters).toJson(),
            route.toJson(),
          );
        } finally {
          secureValues = mockSecureKeyStorage(secureValues);
        }
        expect(await recovery.read('owner', 'scope'), isNotNull);
      },
    );
  }
}
