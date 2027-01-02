import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/read_aloud_character_detail.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/read_aloud_character_art.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/read_aloud_preview.dart';

const _boundary = ValueKey('read-aloud-character-capture');

Future<void> _settleArtwork(WidgetTester tester) async {
  final context = tester.element(find.byKey(_boundary));
  final subscriptions = <(ImageStream, ImageStreamListener)>[];
  final errors = <Object>[];
  var pending = 0;
  try {
    final providers = tester
        .widgetList<Image>(find.byType(Image))
        .map((widget) => widget.image)
        .toSet();
    for (final provider in providers) {
      pending++;
      final stream = provider.resolve(createLocalImageConfiguration(context));
      var completed = false;
      final listener = ImageStreamListener(
        (image, synchronouslyLoaded) {
          image.dispose();
          if (!completed) {
            completed = true;
            pending--;
          }
        },
        onError: (Object error, StackTrace? stack) {
          errors.add(error);
          if (!completed) {
            completed = true;
            pending--;
          }
        },
      );
      subscriptions.add((stream, listener));
      stream.addListener(listener);
    }
    for (var attempt = 0; attempt < 300 && pending > 0; attempt++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(errors, isEmpty);
    expect(
      pending,
      0,
      reason: 'The character artwork must be visible before capture',
    );
    await tester.pumpAndSettle();
  } finally {
    for (final (stream, listener) in subscriptions) {
      stream.removeListener(listener);
    }
  }
}

Future<void> _capture(WidgetTester tester, String name) async {
  await _settleArtwork(tester);
  await captureReadAloudPreview(tester, name, _boundary);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late ReadAloudCharacterArtStore store;
  late ReadAloudCharacterArtDraft draft;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('character-detail-');
    store = ReadAloudCharacterArtStore(
      'detail-book',
      directory: () async => directory,
    );
    await store.load();
    draft = store.draft();
    draft.setStyle(CharacterSilhouetteStyle.ancient);
    draft.set(
      '林雨',
      const ReadAloudCharacterArt(
        gender: CharacterArtGender.female,
        role: CharacterArtRole.lead,
        imagePrompt: '青色长衫，乌发挽髻，神情平静。',
      ),
    );
  });

  tearDown(() async {
    await draft.discard();
    draft.dispose();
    store.dispose();
    await directory.delete(recursive: true);
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  Future<void> open(
    WidgetTester tester, {
    bool dark = false,
    bool eink = false,
    double scale = 1,
    bool contrast = false,
    double statusBar = 0,
    bool Function()? current,
    Listenable? session,
  }) async {
    await loadReadAloudPreviewFonts(tester);
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            highContrast: contrast,
            accessibleNavigation: contrast,
            padding: EdgeInsets.only(top: statusBar),
            viewPadding: EdgeInsets.only(top: statusBar),
          ),
          child: RepaintBoundary(key: _boundary, child: child!),
        ),
        home: ReadAloudCharacterDetailPage(
          draft: draft,
          name: '林雨',
          description: '皇宫朝堂的故事',
          eink: eink,
          isCurrent: current ?? () => true,
          voiceLabel: '本书音色 · 青年女声',
          onVoice: () {},
          aliases: const ['小雨', '雨儿'],
          session: session,
          controls: const SizedBox(height: 320, child: Text('阶段音色设置')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _settleArtwork(tester);
  }

  for (final action in ['edit', 'generate']) {
    testWidgets('$action scrolls the heading below the status bar', (
      tester,
    ) async {
      await open(tester, statusBar: 44, scale: 1.6);
      await tester.tap(
        find.byKey(ValueKey('read-aloud-character-detail-$action')),
      );
      await tester.pumpAndSettle();
      final heading = action == 'edit'
          ? find.text('角色形象')
          : find.text('立绘相册 · 0 张');
      expect(tester.getTopLeft(heading).dy, inInclusiveRange(44.0, 90.0));
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final variant in [
    (name: 'light', dark: false, eink: false, scale: 1.0, contrast: false),
    (name: 'dark-large', dark: true, eink: false, scale: 2.0, contrast: false),
    (name: 'eink-large', dark: false, eink: true, scale: 2.0, contrast: false),
    (name: 'contrast', dark: false, eink: false, scale: 1.6, contrast: true),
  ]) {
    testWidgets('portrait detail and editor render at 320px ${variant.name}', (
      tester,
    ) async {
      await open(
        tester,
        dark: variant.dark,
        eink: variant.eink,
        scale: variant.scale,
        contrast: variant.contrast,
      );
      expect(
        find.byKey(const ValueKey('read-aloud-character-detail')),
        findsOneWidget,
      );
      expect(find.text('林雨'), findsOneWidget);
      await _capture(tester, 'character-detail-${variant.name}');
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-character-detail-edit')),
      );
      await tester.pumpAndSettle();
      final avatar = find.byKey(const ValueKey('read-aloud-role-avatar-林雨'));
      expect(tester.getTopLeft(avatar).dy, lessThan(740));
      await _capture(tester, 'character-editor-${variant.name}');
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'portrait swipe keeps the cover and removal retains valid selection',
    (tester) async {
      await tester.runAsync(() async {
        final bytes = Uint8List.fromList(
          img.encodePng(img.Image(width: 80, height: 120)),
        );
        await draft.addPortrait('林雨', bytes, title: '日常', description: '白衣');
        await draft.addPortrait('林雨', bytes, title: '雨夜', description: '青衣');
      });
      final cover = draft['林雨'].portraitPath;
      final second = draft['林雨'].portraits.last;
      await open(tester);
      final pager = find.byKey(
        const ValueKey('read-aloud-character-portraits'),
      );
      await tester.drag(pager, const Offset(-280, 0));
      await tester.pumpAndSettle();
      final controller = tester.widget<PageView>(pager).controller!;
      final delegate =
          tester.widget<PageView>(pager).childrenDelegate
              as SliverChildBuilderDelegate;
      expect(
        delegate.findChildIndexCallback!(
          ValueKey('read-aloud-character-portrait-${second.id}'),
        ),
        1,
      );
      expect(controller.page, closeTo(1, .01));
      expect(draft['林雨'].portraitPath, cover);
      draft.removePortrait('林雨', second.id);
      await tester.pumpAndSettle();
      expect(controller.page, closeTo(0, .01));
      expect(draft['林雨'].portraits.single.path, cover);
      final latest =
          tester.widget<PageView>(pager).childrenDelegate
              as SliverChildBuilderDelegate;
      expect(
        latest.findChildIndexCallback!(
          ValueKey('read-aloud-character-portrait-${second.id}'),
        ),
        isNull,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a session change disables character editing', (tester) async {
    var current = true;
    final session = ValueNotifier(0);
    addTearDown(session.dispose);
    await open(tester, current: () => current, session: session);
    current = false;
    session.value++;
    await tester.pumpAndSettle();
    expect(
      tester
          .getSemantics(
            find.byKey(const ValueKey('read-aloud-character-detail-edit')),
          )
          .getSemanticsData()
          .hasAction(ui.SemanticsAction.tap),
      isFalse,
    );
    final avatar = tester.widget<TextButton>(
      find.byKey(const ValueKey('read-aloud-role-avatar-林雨')),
    );
    expect(avatar.onPressed, isNull);
    expect(find.textContaining('章节或朗读引擎已改变'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  for (final eink in [false, true]) {
    testWidgets(
      'explicit portrait preview zooms and resets on ${eink ? 'eink' : 'colour'}',
      (tester) async {
        await tester.runAsync(() async {
          await draft.addPortrait(
            '林雨',
            Uint8List.fromList(
              img.encodePng(img.Image(width: 80, height: 120)),
            ),
            title: '日常',
            description: '白衣',
          );
        });
        final cover = draft['林雨'].portraitPath;
        await open(tester, eink: eink);
        await tester.tap(
          find.byKey(const ValueKey('read-aloud-character-detail-preview')),
        );
        await tester.pumpAndSettle();
        final zoom = find.byKey(
          const ValueKey('read-aloud-character-portrait-zoom'),
        );
        final controller = tester
            .widget<InteractiveViewer>(zoom)
            .transformationController!;
        expect(controller.value.getMaxScaleOnAxis(), 1);
        await tester.tap(find.byTooltip('放大立绘'));
        await tester.pump();
        expect(controller.value.getMaxScaleOnAxis(), 2);
        await tester.tap(find.byTooltip('缩小立绘'));
        await tester.pump();
        expect(controller.value.getMaxScaleOnAxis(), 1);
        await tester.tap(find.byTooltip('放大立绘'));
        await tester.pump();
        await tester.tap(find.text('重置缩放'));
        await tester.pump();
        expect(controller.value.getMaxScaleOnAxis(), 1);
        expect(draft['林雨'].portraitPath, cover);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        expect(zoom, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  test(
    'portrait extraction uses full original chapter and preserves inline spaces',
    () {
      final content = ChapterContent(
        blocks: const [
          ChapterParagraph('她穿着  青色长衫。'),
          ChapterParagraph('雨水打湿了衣摆。'),
        ],
      );
      final source = characterPortraitChapter(
        content: content,
        title: '夜雨',
        sourceOffset: '夜雨'.length + 1 + '她穿着  青色长衫。'.length + 1 + 2,
      );
      expect(source.text, '她穿着  青色长衫。\n雨水打湿了衣摆。');
      expect(source.offset, '她穿着  青色长衫。'.length + 1 + 2);
      expect(source.text.substring(source.offset), '打湿了衣摆。');
    },
  );

  test('hidden variant chapter headings keep source-to-body coordinates', () {
    const title = '第21章 圣洞';
    const heading = '第二十一章 圣洞';
    final content = ChapterContent.fromPlainText('$heading\n甲\n乙');
    final source = characterPortraitChapter(
      content: content,
      title: title,
      sourceOffset: title.length + 1 + heading.length + 1 + 2,
    );
    expect(source.text, '甲\n乙');
    expect(source.offset, 2);
    expect(source.text.substring(source.offset), '乙');
  });
}
