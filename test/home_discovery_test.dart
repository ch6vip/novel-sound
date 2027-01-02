import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/rank.dart';
import 'package:fqapp/services/shell_layout.dart';
import 'package:fqapp/services/app_theme.dart' show einkModeNotifier;
import 'package:fqapp/widgets/home/home_discovery.dart';

void main() {
  final books = List.generate(
    24,
    (i) => MediaItem(
      id: '$i',
      title: '一个超过两行的长书名$i',
      cover: '',
      author: '作者',
      badge: '金榜分类',
      recTags: const [
        MediaRecTag(text: ' '),
        MediaRecTag(text: '历史'),
        MediaRecTag(text: ' 精选 ', textColor: '#FFFFFF', bgColor: '#FFFFFF'),
        MediaRecTag(text: '精选'),
        MediaRecTag(text: '这是一条很长很长的推荐理由'),
        MediaRecTag(text: '超出上限'),
      ],
      ep: '',
      kind: 'book',
      categories: ['历史'],
      readCount: '3200',
      intro: i.isEven ? '这是简介' * 20 : '',
    ),
  );
  test('旧设置保留原样，两项可独立保存', () {
    final old = ShellLayout.decode('{}');
    expect(old.masonry, isFalse);
    expect(old.rankStyle, HomeRankStyle.theme);
    final layout = ShellLayout.decode(
      old.copyWith(masonry: true, rankStyle: HomeRankStyle.pages).encode(),
    );
    expect(layout.masonry, isTrue);
    expect(layout.rankStyle, HomeRankStyle.pages);
  });
  test('分页去重、限制请求次数与条数，后续失败保留部分数据', () async {
    final offsets = <int>[];
    RankBoard board(int offset, int count) => RankBoard(
      hasMore: true,
      entries: List.generate(
        count,
        (i) => RankEntry(position: i + 1, id: '${offset + i}', title: '书'),
      ),
    );
    final result = await loadDiscoveryRank((offset) async {
      offsets.add(offset);
      return board(offset == 0 ? 0 : offset - 1, 5);
    });
    expect(offsets, [0, 5, 10]);
    expect(result.length, 14);
    expect((await loadDiscoveryRank((_) async => board(0, 32))).length, 24);
    expect(
      (await loadDiscoveryRank((offset) async {
        if (offset > 0) throw StateError('offline');
        return board(0, 5);
      })).length,
      5,
    );
  });
  for (final mode in ['light', 'dark', 'eink']) {
    testWidgets('推荐理由过滤空白与重复，上限两条，榜单和卡片保持可读对比度 $mode', (tester) async {
      final old = einkModeNotifier.value;
      addTearDown(() => einkModeNotifier.value = old);
      einkModeNotifier.value = mode == 'eink';
      await tester.pumpWidget(
        MaterialApp(
          theme: mode == 'dark' ? ThemeData.dark() : ThemeData.light(),
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: DiscoveryRank(
                    books: [books.first],
                    loading: false,
                    onOpen: (_) {},
                  ),
                ),
                DiscoveryMasonry(
                  items: [books.first],
                  width: 768,
                  onOpen: (_, _) {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('历史'), findsOneWidget);
      expect(find.text('这是一条很长很长的推荐理由'), findsOneWidget);
      expect(find.text('超出上限'), findsNothing);
      for (final label in ['金榜分类', '精选']) {
        final text = find.text(label);
        final fg = tester.widget<Text>(text).style!.color!;
        final box = tester.widget<DecoratedBox>(
          find.ancestor(of: text, matching: find.byType(DecoratedBox)).first,
        );
        final bg = (box.decoration as BoxDecoration).color!;
        final levels = [fg.computeLuminance(), bg.computeLuminance()]..sort();
        expect(
          (levels.last + .05) / (levels.first + .05),
          greaterThanOrEqualTo(4.5),
        );
        expect(fg.computeLuminance() > bg.computeLuminance(), mode == 'dark');
      }
    });
  }
  for (final width in [320.0, 360.0, 430.0, 800.0]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('分页榜单、简介卡片 $width dp × $scale', (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        MediaItem? opened;
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 1100),
                textScaler: TextScaler.linear(scale),
              ),
              child: Scaffold(
                body: CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(
                      child: DiscoveryRank(
                        books: books,
                        loading: false,
                        onOpen: (b) => opened = b,
                      ),
                    ),
                    DiscoveryMasonry(
                      items: books,
                      width: width - 32,
                      onOpen: (b, _) => opened = b,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final pages = find.byType(PageView);
        final first = find.descendant(
          of: pages,
          matching: find.text(books.first.title),
        );
        await tester.tap(first);
        expect(opened, books.first);
        await tester.drag(pages, Offset(-width * .85, 0));
        await tester.pumpAndSettle();
        expect(first.hitTestable(), findsNothing);
        expect(find.text('历史'), findsWidgets);
        expect(find.text(books.first.intro), findsWidgets);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
