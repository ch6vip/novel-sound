import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/read_aloud_character_art.dart';
import 'package:fqapp/services/read_aloud_character_art.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final variant in [
    (dark: false, eink: false, scale: 1.0),
    (dark: true, eink: false, scale: 2.0),
    (dark: false, eink: true, scale: 2.0),
  ]) {
    testWidgets('character editor renders narrow screen $variant', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = ReadAloudCharacterArtStore('editor-test');
      await store.load();
      final draft = store.draft();
      await tester.pumpWidget(
        MaterialApp(
          theme: variant.dark ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(variant.scale)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: ReadAloudCharacterArtEditor(
                  draft: draft,
                  name: '林雨',
                  description: '皇宫朝堂的故事',
                  eink: variant.eink,
                  isCurrent: () => true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('设置头像'), findsOneWidget);
      expect(find.text('设置立绘'), findsOneWidget);
      expect(find.byType(ReadAloudCharacterAvatar), findsOneWidget);
      expect(find.byType(ReadAloudCharacterPortrait), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      draft.dispose();
      store.dispose();
    });
  }

  testWidgets('resetting each image only changes the draft until application', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = ReadAloudCharacterArtStore('reset-test');
    await store.load();
    final draft = store.draft();
    draft.set(
      '甲',
      ReadAloudCharacterArt(
        avatarPath: '${Directory.systemTemp.path}/missing-avatar.png',
        portraitPath: '${Directory.systemTemp.path}/missing-portrait.png',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ReadAloudCharacterArtEditor(
              draft: draft,
              name: '甲',
              description: '',
              eink: true,
              isCurrent: () => true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final previews = tester
        .widgetList<Image>(find.byType(Image))
        .where((image) => image.image is ResizeImage);
    expect(previews, isNotEmpty);
    for (final image in previews) {
      final provider = image.image as ResizeImage;
      expect(provider.width, inInclusiveRange(64, 2048));
      expect(provider.height, inInclusiveRange(64, 2048));
      expect(provider.policy, ResizeImagePolicy.fit);
    }
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-role-avatar-reset-甲')),
    );
    await tester.pumpAndSettle();
    expect(draft['甲'].avatarPath, isNull);
    expect(draft['甲'].portraitPath, isNotNull);
    expect(store['甲'].avatarPath, isNull);
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-role-portrait-reset-甲')),
    );
    await tester.pumpAndSettle();
    expect(draft['甲'].portraitPath, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    draft.dispose();
    store.dispose();
  });
}
