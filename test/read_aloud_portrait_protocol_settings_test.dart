import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/read_aloud_character_album.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/read_aloud_character_art.dart';
import 'package:fqapp/services/reader_ai_features.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late ReadAloudCharacterArtStore art;
  late SharedPreferences preferences;
  late final ReaderAiFeaturesStore features;

  setUpAll(() async {
    features = ReaderAiFeaturesStore.instance;
    final settings = AiSettingsStore.instance;
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    directory = await Directory.systemTemp.createTemp('portrait-protocol-ui-');
    Hive.init(directory.path);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => directory.path,
    );
    await features.load();
    await settings.upsertProvider(
      AiProviderProfile(
        id: 'image-proxy',
        label: '图像代理',
        baseUrl: 'https://image-proxy.invalid/v1',
        credentialRef: 'unused-test-ref',
        outputMode: AiOutputMode.jsonObject,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );
    await features.saveRoute(
      ReaderAiFeature.scene,
      const ReaderAiFeatureRoute(
        providerId: 'image-proxy',
        modelId: 'gpt-image-1',
      ),
    );
    art = ReadAloudCharacterArtStore(
      'protocol-ui',
      directory: () async => directory,
    );
    await art.load();
  });
  tearDownAll(() async {
    art.dispose();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets(
    'native image protocol and per-book tier persist from a narrow settings dialog',
    (tester) async {
      final draft = art.draft();
      addTearDown(draft.dispose);
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(1.5)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ReadAloudCharacterAlbum(
                draft: draft,
                name: '小林',
                style: CharacterSilhouetteStyle.modern,
                eink: false,
                isCurrent: () => true,
                onImport: () {},
                onCrop: (_) {},
                bookId: 'protocol-ui',
                chapterId: 'chapter',
                generator: (_, _, _) async => throw StateError(
                  'this settings test must not generate images',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The stores were initialized in setUpAll outside the widget's fake
      // clock. Pump both zones until the settings route has reached the UI.
      Future<void> settleStores(bool Function() ready) async {
        for (var i = 0; i < 20 && !ready(); i++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(ready(), isTrue);
      }

      Future<void> configure() async {
        await tester.ensureVisible(find.text('AI 生成设置'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('AI 生成设置'));
        await settleStores(() => find.text('立绘生成设置').evaluate().isNotEmpty);
      }

      await configure();
      final protocol = find.byKey(
        const ValueKey('read-aloud-portrait-protocol'),
      );
      await tester.ensureVisible(protocol);
      await tester.tap(protocol);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Agnes 原生').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<DropdownButtonFormField<AiImageProtocol>>(protocol)
            .initialValue,
        AiImageProtocol.agnes,
      );
      final model = find.byKey(const ValueKey('read-aloud-portrait-model'));
      await tester.ensureVisible(model);
      await tester.enterText(model, 'agnes-image-2.5-flash');
      tester.testTextInput.hide();
      await tester.pumpAndSettle();
      final ratio = find.byKey(
        const ValueKey('read-aloud-portrait-size-ratio'),
      );
      await tester.ensureVisible(ratio);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<DropdownButton<String>>(
              find.descendant(
                of: ratio,
                matching: find.byType(DropdownButton<String>),
              ),
            )
            .items!
            .map((item) => item.value),
        contains('3:4'),
      );
      await tester.tap(ratio);
      await tester.pumpAndSettle();
      await tester.tap(find.text('3:4').hitTestable());
      await tester.pumpAndSettle();
      final resolution = find.byKey(
        const ValueKey('read-aloud-portrait-size-resolution'),
      );
      await tester.ensureVisible(resolution);
      await tester.tap(resolution);
      await tester.pumpAndSettle();
      await tester.tap(find.text('3K · 2592 × 3456').last);
      await tester.pumpAndSettle();
      final size = find.byKey(const ValueKey('read-aloud-portrait-size'));
      expect(tester.widget<TextField>(size).controller!.text, '3:4/3K');
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await settleStores(
        () => features.portraitImageSizeKey('protocol-ui') == '3:4/3K',
      );
      expect(
        features.route(ReaderAiFeature.scene).imageProtocol,
        AiImageProtocol.agnes,
      );
      expect(features.portraitImageSizeKey('protocol-ui'), '3:4/3K');
      final saved =
          jsonDecode(preferences.getString('reader_ai_features_v1')!) as Map;
      expect(saved['scene']['imageProtocol'], 'agnes');

      await configure();
      expect(
        tester
            .widget<DropdownButtonFormField<AiImageProtocol>>(protocol)
            .initialValue,
        AiImageProtocol.agnes,
      );
      expect(
        tester.widget<TextField>(model).controller!.text,
        'agnes-image-2.5-flash',
      );
      expect(tester.widget<TextField>(size).controller!.text, '3:4/3K');
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('取消'));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );
}
