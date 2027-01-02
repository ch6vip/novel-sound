import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/models/book_detail.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shell_layout.dart';
import 'package:fqapp/widgets/home/home_media_card.dart';
import 'package:fqapp/widgets/home/personalized_recommend_strip.dart';

class _Legado extends Fake implements LegadoBookService {
  final calls = <(String, String)>[];
  final pending = <String, Completer<List<LegadoBookItem>>>{};
  @override
  Future<List<LegadoBookItem>> search(
    LegadoBookSource source,
    String keyword, {
    int page = 1,
  }) async {
    calls.add((source.bookSourceName, keyword));
    final delayed = pending[source.bookSourceName];
    if (delayed != null) return delayed.future;
    return [];
  }
}

class _Api extends Fake implements ApiClient {
  final calls = <String>[];
  Completer<BookDetail>? pending;
  Completer<List<RelatedWork>>? related;
  @override
  Future<BookDetail> bookDetail(String bookId) async {
    calls.add(bookId);
    if (pending != null) return pending!.future;
    return const BookDetail(category: '历史');
  }

  @override
  Future<List<SearchTab>> searchTabs(
    String query, {
    int page = 1,
    int? tabType,
    int? offset,
  }) async {
    calls.add(query);
    return [
      SearchTab(
        title: '小说',
        items: [
          for (var i = 1; i <= 6; i++)
            MediaItem(
              id: '$i',
              title: '书$i',
              author: '作者$i',
              cover: '',
              badge: '',
              ep: '',
              kind: 'book',
              categories: ['历史'],
            ),
        ],
      ),
    ];
  }

  @override
  Future<List<RelatedWork>> relatedWorks(String bookId) async {
    calls.add('related:$bookId');
    if (related != null) return related!.future;
    return [];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('旧设置不推送，第三方推荐需单独授权', () {
    final old = ShellLayout.decode('{}');
    expect(old.personalized, isFalse);
    expect(old.legadoRecommendations, isFalse);
    final enabled = ShellLayout.decode(
      old.copyWith(personalized: true).encode(),
    );
    expect(enabled.personalized, isTrue);
    expect(enabled.legadoRecommendations, isFalse);
    expect(
      ShellLayout.decode(
        enabled.copyWith(legadoRecommendations: true).encode(),
      ).legadoRecommendations,
      isTrue,
    );
  });

  test('先排除外部书源、本地书和听书，再按实际时长选前三本', () {
    final rows = [
      for (var i = 1; i <= 5; i++) {'id': '$i', 'title': '书$i'},
      {'id': '6', 'title': '外部', 'source': 'shuqi', 'author': '外部作者'},
      {'id': 'local_123_a', 'title': '本地'},
      {'id': '7', 'title': '听书', 'kind': 'audio'},
    ];
    final times = <String, Map<String, double>>{
      for (var i = 1; i <= 5; i++) '$i': {'day': i == 1 ? 1799.0 : 1800.0 + i},
      for (final id in ['shuqi:6', 'local_123_a', 'audio:7'])
        id: {'day': 99999.0},
    };
    expect(recommendationSeeds(rows, times).map((s) => s.bookId), [
      '5',
      '4',
      '3',
    ]);
    expect(recommendationSeeds(rows.take(1).toList(), times), isEmpty);
  });

  group('推荐区', () {
    late Directory dir;
    final store = LibraryStore.instance;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dir = await Directory.systemTemp.createTemp('recommend-strip-');
      Hive.init(dir.path);
      await store.init();
      await store.addHistory({
        'id': '1',
        'title': '书1',
        'kind': 'book',
        'author': '作者',
      });
      await store.accumulateReadTime('1', 'book', 1800);
      await store.addHistory({
        'id': 'shuqi:6',
        'contentId': '6',
        'source': 'shuqi',
        'title': '外部',
        'author': '绝不能发出',
      });
      await store.accumulateReadTime('shuqi:6', 'book', 25000);
    });
    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    Widget panel(_Api api) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PersonalizedRecommendStrip(api: api, allowLegado: false),
        ),
      ),
    );
    testWidgets('推荐不发外源作者，换一批不请求网络，过滤已读并适配大字', (tester) async {
      final api = _Api();
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(panel(api));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(api.calls, ['1', '历史', '作者', 'related:1']);
      expect(find.text('猜你喜欢'), findsOneWidget);
      String first() => tester
          .widget<HomeMediaCard>(find.byType(HomeMediaCard).first)
          .item
          .id;
      final before = first();
      expect(before, isNot('1'));
      await tester.tap(find.text('换一批'));
      await tester.pumpAndSettle();
      expect(first(), isNot(before));
      expect(api.calls.length, 4);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    Future<void> installSources(WidgetTester tester) async {
      await tester.runAsync(() async {
        final sources = LegadoSourceStore.instance;
        await sources.init();
        await sources.upsertAll([
          for (var i = 0; i < 4; i++)
            LegadoBookSource.fromJson({
              'bookSourceUrl': 'https://source$i.example.org',
              'bookSourceName': '书源$i',
              'enabled': i != 0,
              'searchUrl': '/search?q={{key}}',
              'ruleSearch': {'bookList': 'class.list'},
            }),
        ]);
      });
    }

    testWidgets('已返回的分类推荐不等待相关作品和慢书源，两路第三方独立返回', (tester) async {
      await installSources(tester);
      final api = _Api()..related = Completer<List<RelatedWork>>();
      final legado = _Legado();
      for (final name in ['书源1', '书源2']) {
        legado.pending[name] = Completer<List<LegadoBookItem>>();
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PersonalizedRecommendStrip(
              api: api,
              legado: legado,
              allowLegado: true,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(api.calls, contains('related:1'));
      expect(find.text('猜你喜欢'), findsOneWidget);
      api.related!.complete([]);
      await tester.pumpAndSettle();
      expect(legado.calls, hasLength(2));
      expect(find.text('猜你喜欢'), findsOneWidget);
      legado.pending['书源2']!.complete([
        const LegadoBookItem(
          sourceUrl: 'https://source2.example.org',
          sourceName: '书源2',
          bookUrl: 'https://source2.example.org/b',
          name: '第二路新书',
        ),
      ]);
      await tester.pumpAndSettle();
      final list = tester.widget<ListView>(
        find.byKey(const Key('home_personalized_recommend')),
      );
      expect(list.childrenDelegate.estimatedChildCount, 11);
      await tester.pump(const Duration(seconds: 13));
      await tester.pumpAndSettle();
      expect(find.text('猜你喜欢'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    testWidgets('仅授权后向前两个可用书源发送单一分类，撤销后停止', (tester) async {
      await installSources(tester);
      final api = _Api();
      final legado = _Legado();
      Future<void> show(bool allow) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PersonalizedRecommendStrip(
                api: api,
                legado: legado,
                allowLegado: allow,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
      }

      await show(false);
      expect(legado.calls, isEmpty);
      legado.pending['书源1'] = Completer<List<LegadoBookItem>>();
      await show(true);
      expect(legado.calls, [('书源1', '历史'), ('书源2', '历史')]);
      await show(false);
      expect(legado.calls.length, 2);
      legado.pending['书源1']!.complete([
        const LegadoBookItem(
          sourceUrl: 'https://source1.example.org',
          sourceName: '书源1',
          bookUrl: 'https://source1.example.org/b',
          name: '撤销后返回',
        ),
      ]);
      await tester.pumpAndSettle();
      final list = tester.widget<ListView>(
        find.byKey(const Key('home_personalized_recommend')),
      );
      expect(list.childrenDelegate.estimatedChildCount, 9);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('页面隐藏期间不加载，切回时复用已缓存的推荐', (tester) async {
      final api = _Api();
      Future<void> show(bool active) async {
        await tester.pumpWidget(TickerMode(enabled: active, child: panel(api)));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
      }

      await show(false);
      expect(api.calls, isEmpty);
      await show(true);
      expect(api.calls.length, 4);
      await show(false);
      await show(true);
      expect(api.calls.length, 4);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('关闭推荐后，迟到的书籍详情不再触发搜索', (tester) async {
      final api = _Api()..pending = Completer<BookDetail>();
      await tester.pumpWidget(panel(api));
      await tester.pump(const Duration(milliseconds: 500));
      expect(api.calls, ['1']);
      await tester.pumpWidget(const SizedBox.shrink());
      api.pending!.complete(const BookDetail(category: '历史'));
      await tester.pumpAndSettle();
      expect(api.calls, ['1']);
    });
  });
}
