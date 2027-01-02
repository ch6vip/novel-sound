import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/related_series.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/widgets/player/playlet_quick_catalog_sheet.dart';

import 'support/fakes.dart';
import 'support/series_detail_fixtures.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });
  for (final (size, scale) in [
    (const Size(800, 600), 1.0),
    (const Size(1280, 800), 1.8),
    (const Size(390, 844), 1.0),
  ]) {
    testWidgets('快速选集同系列与目录共同滚动，不挤掉选集 $size $scale', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final selected = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.dark,
            style: AppThemeStyle.classic,
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => PlayletQuickCatalogSheet.show(
                  context,
                  item: MediaItem(
                    id: '123',
                    title: '测试短剧',
                    author: '',
                    cover: '',
                    badge: '',
                    ep: '',
                    kind: 'video',
                  ),
                  historyStore: MemoryReaderStore(),
                  directoryLoader: (_, _) async => [
                    [for (var i = 0; i < 100; i++) chapterAt(i)],
                  ],
                  seriesLoader: (_) async =>
                      seriesDetailFixture(relatedAlbumId: '456'),
                  relatedSeriesLoader: (_) async => [
                    for (var i = 0; i < 4; i++)
                      RelatedSeries(id: '${i + 200}', title: '系列剧$i'),
                  ],
                  onEpisodeSelected: (index, _) => selected.add(index),
                  onRelatedSeriesSelected: (_) {},
                  onFullscreen: () {},
                ),
                child: const Text('打开选集'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开选集'));
      await tester.pumpAndSettle();
      expect(find.text('同系列剧'), findsOneWidget);
      expect(find.byKey(const ValueKey('quick-catalog-close')), findsOneWidget);
      expect(tester.takeException(), isNull);
      final closePosition = tester.getTopLeft(
        find.byKey(const ValueKey('quick-catalog-close')),
      );
      final target = find.byKey(const ValueKey('quick-catalog-episode-30'));
      await tester.dragUntilVisible(
        target,
        find.byKey(const ValueKey('quick-catalog-scroll')),
        const Offset(0, -180),
        maxIteration: 20,
      );
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('quick-catalog-close'))),
        closePosition,
      );
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(selected, [30]);
      expect(find.byType(PlayletQuickCatalogSheet), findsNothing);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }
}
