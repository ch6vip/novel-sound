import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_read_aloud_storyboard.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/app_theme.dart' show einkModeNotifier;
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/read_aloud_local_chapter.dart';
import 'package:fqapp/services/storyboard_dialogue.dart';
import 'package:fqapp/services/story_performance.dart';
import 'package:fqapp/services/reader_epub_document.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const firstBody = '🌆夜幕降临。林雨说：“请进。”';
  const secondBody = '多年以后，林雨说：“好久不见。”';
  late _Playback playback;
  late _ChapterCache cache;
  int networkReads = 0;
  NarrationRoles script(String id, String title, String body, int chapter) =>
      NarrationRoles(
        'book',
        id,
        '$title\n$body',
        'engine',
        position: (chapter: chapter, base: 0),
      )..enabled = true;
  Future<void> seed(NarrationRoles roles, String title, String stage) async {
    final index = roles.source.units.indexWhere(
      (unit) => roles.text.substring(unit.start, unit.end).contains('“'),
    );
    final parts = <int, StoryPart>{
      index: (kind: SpeechKind.dialogue, speaker: '林雨', stage: stage),
    };
    await roles.storyboardCache.save(
      roles.source,
      parts,
      title: title,
      scenes: [
        StoryScene(
          start: 0,
          end: roles.source.units.length,
          title: title == '第一章' ? '夜色中的门外' : '重逢',
        ),
      ],
    );
    roles.useStoryboard(parts);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    networkReads = 0;
    cache = _ChapterCache();
    final current = script('c1', '第一章', firstBody, 0);
    await seed(current, '第一章', '童年');
    await seed(script('c2', '第二章', secondBody, 1), '第二章', '青年');
    cache.texts['c2'] = ChapterContent.fromPlainText(secondBody).toCacheText();
    playback = _Playback(
      current,
      SystemTtsBook(
        bookId: 'book',
        title: '测试小说',
        chapters: [
          Chapter(itemId: 'c1', title: '第一章', volumeName: ''),
          Chapter(itemId: 'c2', title: '第二章', volumeName: ''),
        ],
        startIndex: 0,
        initialContent: ChapterContent.fromPlainText(firstBody),
        cache: cache,
        textLoader: (_) async {
          networkReads++;
          throw StateError('No network');
        },
      ),
    );
  });

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  Future<void> mount(
    WidgetTester tester, {
    double width = 390,
    double scale = 1,
  }) async {
    tester.view.physicalSize = Size(width, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showReadAloudStoryboard(context, playback, liquid: false),
              child: const Text('打开分镜'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开分镜'));
    await flush(tester);
  }

  testWidgets(
    'scene groups show exact current text and seek with source UTF-16 coordinates',
    (tester) async {
      await mount(tester);
      expect(find.text('夜色中的门外'), findsOneWidget);
      final unit = playback.roles.source.units.indexWhere(
        (unit) =>
            playback.roles.text.substring(unit.start, unit.end).contains('“'),
      );
      await tester.ensureVisible(
        find.byKey(ValueKey('read-aloud-story-$unit')),
      );
      await tester.tap(find.byKey(ValueKey('read-aloud-story-preview-$unit')));
      await flush(tester);
      expect(playback.seek, (
        chapter: 'c1',
        offset: playback.roles.source.units[unit].start,
      ));
      expect(playback.applied, 0);
    },
  );

  testWidgets('scene headers collapse and restore their exact source rows', (
    tester,
  ) async {
    await mount(tester);
    final header = find.byKey(const ValueKey('read-aloud-story-scene-0'));
    final first = find.byKey(const ValueKey('read-aloud-story-0'));
    expect(first, findsOneWidget);
    await tester.tap(header);
    await flush(tester);
    expect(first, findsNothing);
    expect(header, findsOneWidget);
    expect(playback.seek, isNull);
    await tester.tap(header);
    await flush(tester);
    expect(first, findsOneWidget);
    expect(networkReads, 0);
    expect(playback.applied, 0);
  });

  testWidgets(
    'segment details expand independently from playback and correction',
    (tester) async {
      const instruction = '压低声音，句末停顿';
      final roles = playback.roles;
      await roles.storyboardCache.save(
        roles.source,
        roles.storyboard!,
        title: '第一章',
        scenes: [
          StoryScene(start: 0, end: roles.source.units.length, title: '夜色中的门外'),
        ],
        performances: StoryPerformance.decodeOptional([
          {'unit': 1, 'performanceInstruction': instruction},
        ], roles.source.units.length),
      );
      await mount(tester);
      final row = find.byKey(const ValueKey('read-aloud-story-0'));
      expect(find.textContaining(instruction), findsNothing);
      await tester.tap(row);
      await flush(tester);
      expect(find.textContaining(instruction), findsOneWidget);
      expect(playback.seek, isNull);
      expect(playback.applied, 0);
      await tester.tap(row);
      await flush(tester);
      expect(find.textContaining(instruction), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-preview-0')),
      );
      await flush(tester);
      expect(playback.seek, (
        chapter: 'c1',
        offset: roles.source.units.first.start,
      ));
      expect(networkReads, 0);
    },
  );

  for (final followPlayback in [false, true]) {
    testWidgets(
      'scene groups initially expand ${followPlayback ? 'the current' : 'the first'} scene and retain manual collapse',
      (tester) async {
        final roles = playback.roles;
        final units = roles.source.units;
        expect(units.length, greaterThan(1));
        await roles.storyboardCache.save(
          roles.source,
          roles.storyboard!,
          title: '第一章',
          scenes: [
            const StoryScene(start: 0, end: 1, title: '场景一'),
            StoryScene(start: 1, end: units.length, title: '场景二'),
          ],
        );
        playback.offset = followPlayback ? units[1].start : -1;
        await mount(tester);
        final expanded = followPlayback ? 1 : 0;
        final collapsed = followPlayback ? 0 : 1;
        expect(
          find.byKey(ValueKey('read-aloud-story-$expanded')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey('read-aloud-story-$collapsed')),
          findsNothing,
        );
        await tester.tap(
          find.byKey(ValueKey('read-aloud-story-scene-$expanded')),
        );
        await flush(tester);
        playback.notifyListeners();
        await flush(tester);
        expect(
          find.byKey(ValueKey('read-aloud-story-$expanded')),
          findsNothing,
        );
        expect(networkReads, 0);
        expect(playback.seek, isNull);
        expect(playback.applied, 0);
      },
    );
  }

  testWidgets(
    'book cache opens a different local chapter without switching or network',
    (tester) async {
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-2')));
      await flush(tester);
      await tester.tap(find.text('第二章'));
      await flush(tester);
      expect(find.text('重逢'), findsOneWidget);
      expect(find.text('“好久不见。”'), findsOneWidget);
      expect(find.text('仅查看缓存，不改变当前朗读'), findsOneWidget);
      expect(cache.reads, ['c2']);
      expect(networkReads, 0);
      expect(playback.roles.chapterId, 'c1');
      expect(playback.applied, 0);
      expect(find.byTooltip('校正第 1 段说话人'), findsNothing);
      await tester.tap(find.text('返回当前章'));
      await flush(tester);
      expect(find.text('夜色中的门外'), findsOneWidget);
    },
  );

  testWidgets(
    'legacy chapter preview uses saved coordinates and manual corrections',
    (tester) async {
      const body = "'Hello,' she said. 林雨说：“好久不见。”";
      final old = script('c2', '第二章', body, 1);
      final source = StoryboardSource(
        old.text,
        storyboardDialogues(old.text, legacy: true),
      );
      expect(source.signature, isNot(old.source.signature));
      final unit = source.units.indexWhere((u) => u.suggestion != null);
      await old.storyboardCache.save(source, {
        unit: (kind: SpeechKind.dialogue, speaker: '林雨', stage: null),
      }, title: '第二章');
      await old.reloadStoryboard();
      old.correctStoryboardUnit(unit, '苏雨');
      await old.save();
      cache.texts['c2'] = ChapterContent.fromPlainText(body).toCacheText();
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-2')));
      await flush(tester);
      await tester.tap(find.text('第二章'));
      await flush(tester);
      expect(find.text('苏雨 · 已校正'), findsOneWidget);
      expect(find.text('“好久不见。”'), findsOneWidget);
      expect(networkReads, 0);
      expect(playback.roles.chapterId, 'c1');
      await old.reloadStoryboard();
      expect(old.source.signature, source.signature);
    },
  );

  testWidgets(
    'imported book cache can read its local chapter loader without a text cache',
    (tester) async {
      const localId = 'local_123_abcdef';
      final first = NarrationRoles(
        localId,
        'c1',
        '第一章\n$firstBody',
        'engine',
        position: (chapter: 0, base: 0),
      )..enabled = true;
      final second = NarrationRoles(
        localId,
        'c2',
        '第二章\n$secondBody',
        'engine',
        position: (chapter: 1, base: 0),
      )..enabled = true;
      await seed(first, '第一章', '童年');
      await seed(second, '第二章', '青年');
      var localReads = 0;
      playback = _Playback(
        first,
        SystemTtsBook(
          bookId: localId,
          title: '本地小说',
          chapters: playback.book.chapters,
          startIndex: 0,
          initialContent: ChapterContent.fromPlainText(firstBody),
          localOnly: true,
          textLoader: (chapter) async {
            localReads++;
            expect(chapter.itemId, 'c2');
            return ChapterContent.fromPlainText(secondBody).toCacheText();
          },
        ),
      );
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-2')));
      await flush(tester);
      await tester.tap(find.text('第二章'));
      await flush(tester);
      expect(find.text('“好久不见。”'), findsOneWidget);
      expect(localReads, 1);
      expect(networkReads, 0);
      expect(playback.roles.chapterId, 'c1');
    },
  );

  testWidgets('missing or changed local body shows labels and coordinates', (
    tester,
  ) async {
    cache.texts['c2'] = ChapterContent.fromPlainText('被替换的章节正文。').toCacheText();
    await mount(tester);
    await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-2')));
    await flush(tester);
    await tester.tap(find.text('第二章'));
    await flush(tester);
    expect(find.textContaining('本地正文缺失或与分镜签名不符'), findsOneWidget);
    expect(find.textContaining('UTF-16'), findsWidgets);
    expect(find.textContaining('被替换'), findsNothing);
    expect(find.text('林雨 · 青年'), findsOneWidget);
    expect(networkReads, 0);
    expect(playback.seek, isNull);
  });

  testWidgets(
    'stage timeline is original-book ordered and opens cached details',
    (tester) async {
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-1')));
      await flush(tester);
      expect(find.text('林雨 · 童年'), findsOneWidget);
      expect(find.text('林雨 · 青年'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('林雨 · 童年')).dy,
        lessThan(tester.getTopLeft(find.text('林雨 · 青年')).dy),
      );
      await tester.tap(find.text('林雨 · 青年'));
      await flush(tester);
      expect(find.text('重逢'), findsOneWidget);
      expect(playback.roles.chapterId, 'c1');
    },
  );

  Future<void> openCache(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-2')));
    await flush(tester);
  }

  Future<void> deleteMenu(WidgetTester tester, {String? cacheId}) async {
    await tester.tap(
      find.byKey(
        ValueKey(
          cacheId == null
              ? 'read-aloud-story-cache-selection-menu'
              : 'read-aloud-story-cache-menu-$cacheId',
        ),
      ),
    );
    await flush(tester);
    await tester.tap(find.text('删除').last);
    await flush(tester);
  }

  testWidgets(
    'long press, selection toggles, all, invert, done and back retain cache',
    (tester) async {
      final chapters = await StoryboardCache.chapters('book');
      await mount(tester);
      await openCache(tester);
      final first = find.byKey(
        ValueKey('read-aloud-story-cache-${chapters.first.cacheId}'),
      );
      final second = find.byKey(
        ValueKey('read-aloud-story-cache-${chapters.last.cacheId}'),
      );
      expect(
        tester.getTopLeft(first).dy,
        lessThan(tester.getTopLeft(second).dy),
      );
      await tester.longPress(second);
      await flush(tester);
      expect(find.text('已选 1 项'), findsOneWidget);
      await tester.tap(first);
      await flush(tester);
      expect(find.text('已选 2 项'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-cache-invert-selection')),
      );
      await flush(tester);
      expect(find.text('已选 0 项'), findsOneWidget);
      expect(
        tester
            .widget<PopupMenuButton<String>>(
              find.byKey(
                const ValueKey('read-aloud-story-cache-selection-menu'),
              ),
            )
            .enabled,
        isFalse,
      );
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-cache-select-all')),
      );
      await flush(tester);
      expect(find.text('已选 2 项'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-cache-selection-done')),
      );
      await flush(tester);
      expect(
        find.byKey(const ValueKey('read-aloud-story-cache-selection-dock')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-cache-manage')),
      );
      await flush(tester);
      expect(find.text('已选 0 项'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await flush(tester);
      expect(
        find.byKey(const ValueKey('read-aloud-story-cache-list')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('read-aloud-story-cache-selection-dock')),
        findsNothing,
      );
      expect(await StoryboardCache.chapters('book'), hasLength(2));
      expect(playback.applied, 0);
      expect(playback.seek, isNull);
    },
  );

  testWidgets(
    'single delete confirmation persists removal and keeps current chapter and playback intent',
    (tester) async {
      final second = (await StoryboardCache.chapters('book')).last;
      playback.playIntent = true;
      await mount(tester);
      await openCache(tester);
      await deleteMenu(tester, cacheId: second.cacheId);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-cache-delete-cancel')),
      );
      await flush(tester);
      expect(await StoryboardCache.chapters('book'), hasLength(2));
      await deleteMenu(tester, cacheId: second.cacheId);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-cache-delete-confirm')),
      );
      await flush(tester);
      await (await SharedPreferences.getInstance()).reload();
      expect((await StoryboardCache.chapters('book')).single.chapterId, 'c1');
      expect(
        find.byKey(ValueKey('read-aloud-story-cache-${second.cacheId}')),
        findsNothing,
      );
      expect(find.text('已删除 1 章分镜缓存'), findsOneWidget);
      expect(playback.deleted, [
        {second.cacheId},
      ]);
      expect(playback.roles.chapterId, 'c1');
      expect(playback.wantPlay, isTrue);
      expect(playback.seek, isNull);
      expect(cache.texts['c2'], isNotNull);
      expect(networkReads, 0);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-1')));
      await flush(tester);
      expect(find.text('林雨 · 青年'), findsNothing);
    },
  );

  testWidgets(
    'swiping current cache leaves an unselectable current row and batch deletion persists',
    (tester) async {
      final first = (await StoryboardCache.chapters('book')).first;
      await mount(tester);
      await openCache(tester);
      await tester.drag(
        find.byKey(ValueKey('read-aloud-story-cache-swipe-${first.cacheId}')),
        const Offset(-500, 0),
      );
      await flush(tester);
      expect(find.text('删除分镜缓存？'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-cache-delete-confirm')),
      );
      await flush(tester);
      final uncached = find.byKey(
        const ValueKey('read-aloud-story-cache-current-uncached'),
      );
      expect(uncached, findsOneWidget);
      expect(playback.roles.storyboard, isNull);
      expect(playback.wantPlay, isFalse);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-cache-manage')),
      );
      await flush(tester);
      expect(
        tester
            .widget<Checkbox>(
              find.byKey(
                const ValueKey('read-aloud-story-cache-current-disabled'),
              ),
            )
            .onChanged,
        isNull,
      );
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-cache-select-all')),
      );
      await flush(tester);
      expect(find.text('已选 1 项'), findsOneWidget);
      await deleteMenu(tester);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-cache-delete-cancel')),
      );
      await flush(tester);
      expect(find.text('已选 1 项'), findsOneWidget);
      await deleteMenu(tester);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-story-cache-delete-confirm')),
      );
      await flush(tester);
      await (await SharedPreferences.getInstance()).reload();
      expect(await StoryboardCache.chapters('book'), isEmpty);
      expect(uncached, findsOneWidget);
      expect(find.textContaining('尚未生成'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(
              find.byKey(const ValueKey('read-aloud-story-cache-manage')),
            )
            .onPressed,
        isNull,
      );
      expect(playback.seek, isNull);
      expect(networkReads, 0);
    },
  );

  testWidgets('refresh reconciles selected ids with actual persistent cache', (
    tester,
  ) async {
    final chapters = await StoryboardCache.chapters('book');
    await mount(tester);
    await openCache(tester);
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-story-cache-manage')),
    );
    await flush(tester);
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-story-cache-select-all')),
    );
    await flush(tester);
    await StoryboardCache.clearChapters('book', [chapters.last.cacheId]);
    await tester.tap(find.byTooltip('刷新分镜缓存'));
    await flush(tester);
    expect(find.text('已选 1 项'), findsOneWidget);
    expect(
      find.byKey(ValueKey('read-aloud-story-cache-${chapters.last.cacheId}')),
      findsNothing,
    );
  });

  for (final eink in [false, true]) {
    testWidgets(
      'narrow large-text cache selection remains operable with eink=$eink',
      (tester) async {
        einkModeNotifier.value = eink;
        addTearDown(() => einkModeNotifier.value = false);
        await mount(tester, width: 320, scale: 2);
        await openCache(tester);
        await tester.tap(
          find.byKey(const ValueKey('read-aloud-story-cache-manage')),
        );
        await flush(tester);
        expect(tester.takeException(), isNull);
        final all = find.byKey(
          const ValueKey('read-aloud-story-cache-select-all'),
        );
        await tester.ensureVisible(all);
        await tester.tap(all);
        await flush(tester);
        expect(find.text('已选 2 项'), findsOneWidget);
        expect(tester.takeException(), isNull);
        final done = find.byKey(
          const ValueKey('read-aloud-story-cache-selection-done'),
        );
        await tester.ensureVisible(done);
        await tester.tap(done);
        await flush(tester);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('unquoted narrator can be corrected, persisted and restored', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.byKey(const ValueKey('read-aloud-story-correct-0')));
    await flush(tester);
    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-story-correction-name')),
      '林雨',
    );
    await tester.tap(find.text('保存校正'));
    await flush(tester);
    expect(playback.applied, 1);
    expect(playback.roles.speaker(0), '林雨');
    expect(playback.roles.manual[0], '林雨');
    expect(find.textContaining('已校正'), findsWidgets);
    final restored = script('c1', '第一章', firstBody, 0);
    await restored.load();
    expect(restored.manual[0], '林雨');
    await tester.tap(find.byKey(const ValueKey('read-aloud-story-correct-0')));
    await flush(tester);
    await tester.tap(find.text('恢复自动'));
    await flush(tester);
    expect(playback.applied, 2);
    expect(playback.roles.manual, isEmpty);
    expect(playback.seek, isNull);
  });

  test('context stops at an EPUB anchor inside the same paragraph', () async {
    const prefix = '上卷\n';
    const prior = '🌆林雨说：“你来了。”';
    const current = '“好久不见。”';
    final boundary = prefix.length + prior.length;
    final body = ChapterContent.fromPlainText('上卷\n$prior$current');
    final book = SystemTtsBook(
      bookId: 'book',
      title: '测试小说',
      chapters: [Chapter(itemId: 'c1', title: '上卷', volumeName: '')],
      startIndex: 0,
      initialContent: body,
      outline: EpubChapterIndex.decode([
        {
          'label': '第一章',
          'chapterId': 'c1',
          'sectionIndex': 0,
          'start': prefix.length,
          'end': boundary,
        },
        {
          'label': '第二章',
          'chapterId': 'c1',
          'sectionIndex': 0,
          'start': boundary,
          'end': boundary + current.length,
        },
      ]),
    );
    final roles = NarrationRoles(
      'book',
      'c1@$boundary',
      current,
      'engine',
      position: (chapter: 0, base: boundary),
    );
    expect(
      await previousStoryboardTail(book, roles, (id) async {
        expect(id, 'c1');
        return body;
      }),
      prior,
    );
    expect(
      await previousStoryboardTail(book, roles, (_) async => null),
      isEmpty,
    );
    final unknown = script('c1@999', '第三章', current, 0);
    expect(await localPortraitNeighbors(book, roles.chapterId, 0), [
      (relative: -1, title: '第一章', text: prior),
    ]);
    expect(await localPortraitNeighbors(book, 'c1@${prefix.length}', 0), [
      (relative: 1, title: '第二章', text: current),
    ]);
    expect(await localPortraitNeighbors(book, unknown.chapterId, 0), isEmpty);
    expect(
      await previousStoryboardTail(
        book,
        unknown,
        (_) async => fail('unknown anchor'),
      ),
      isEmpty,
    );
  });

  testWidgets('confirmation discloses only locally available preceding text', (
    tester,
  ) async {
    playback.roles = script('c2', '第二章', secondBody, 1);
    await playback.roles.reloadStoryboard();
    await mount(tester);
    await tester.tap(find.text('重新生成'));
    await flush(tester);
    expect(
      find.textContaining('前章末尾（${firstBody.runes.length} 字）'),
      findsOneWidget,
    );
    expect(find.textContaining('自动重试一次'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await flush(tester);
    expect(networkReads, 0);
    expect(playback.applied, 0);
  });

  testWidgets(
    'generation requires explicit external-send confirmation and cancel leaves cache',
    (tester) async {
      await mount(tester);
      await tester.tap(find.text('重新生成'));
      await flush(tester);
      expect(find.text('生成本章分镜？'), findsOneWidget);
      expect(find.textContaining('前章末尾'), findsNothing);
      expect(find.textContaining('发送给「人物卡提取」配置的服务商'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await flush(tester);
      expect(playback.applied, 0);
      expect(await StoryboardCache.chapters('book'), hasLength(2));
      expect(networkReads, 0);
    },
  );

  testWidgets(
    'narrow screen large text keeps controls reachable without overflow',
    (tester) async {
      await mount(tester, width: 320, scale: 2);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-2')));
      await flush(tester);
      expect(find.text('本书已缓存分镜'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('read-aloud-story-view-1')));
      await flush(tester);
      expect(find.text('人物阶段时间线'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

class _ChapterCache implements ChapterCache {
  final texts = <String, String>{};
  final reads = <String>[];
  @override
  Future<String?> read({
    required String bookId,
    required String chapterId,
  }) async {
    reads.add(chapterId);
    return texts[chapterId];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Playback extends ChangeNotifier implements SystemTtsPlayback {
  _Playback(this.roles, this.book);
  @override
  NarrationRoles roles;
  @override
  final SystemTtsBook book;
  @override
  bool get closed => false;
  @override
  bool get canSeekSentence => true;
  @override
  int get spokenOffset => offset;
  int offset = 0;
  @override
  String get chapterTitle => '第一章';
  ({String chapter, int offset})? seek;
  int applied = 0;
  bool playIntent = false;
  @override
  bool get wantPlay => playIntent;
  final deleted = <Set<String>>[];
  @override
  Future<int> clearStoryboards({Iterable<String>? cacheIds}) async {
    final selected = cacheIds?.toSet();
    if (selected != null) deleted.add(selected);
    final count = selected == null
        ? await StoryboardCache.clearBook(book.bookId)
        : await StoryboardCache.clearChapters(book.bookId, selected);
    if (count > 0) {
      final next = roles.draft();
      await next.reloadStoryboard();
      await applyRoles(next);
    }
    return count;
  }

  @override
  void seekToSentence(String chapterId, int offset) =>
      seek = (chapter: chapterId, offset: offset);
  @override
  Future<void> applyRoles(NarrationRoles draft) async {
    await draft.save();
    roles = draft;
    applied++;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
