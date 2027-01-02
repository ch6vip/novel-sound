import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/widgets/detail/detail_directory_sheet.dart';
import 'package:fqapp/widgets/detail/legado_book_directory.dart';
import 'package:fqapp/widgets/search/expressive_search.dart';
import 'package:fqapp/widgets/search/search_result_collection.dart';
import 'package:fqapp/widgets/volume_paging_region.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final layout in SearchResultLayout.values) {
    testWidgets('provider results register their $layout scroll controller', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SearchResultCollection(
              layout: layout,
              itemCount: 80,
              itemBuilder: (_, index) =>
                  SizedBox(height: 80, child: Text('Result $index')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final region = tester.widget<VolumePagingRegion>(
        find.byType(VolumePagingRegion),
      );
      expect(region.enabled, isTrue);
      expect(region.controller.positions, hasLength(1));
      expect(region.controller.position.maxScrollExtent, greaterThan(0));
      final scrollable = tester.widget<Scrollable>(find.byType(Scrollable));
      expect(scrollable.controller, same(region.controller));
    });
  }

  testWidgets('detail directory modal registers its draggable list', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDetailDirectory(
                context,
                chapters: _chapters,
                chapterUnit: '章',
              ),
              child: const Text('Open directory'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open directory'));
    await tester.pumpAndSettle();
    final region = tester.widget<VolumePagingRegion>(
      find.byType(VolumePagingRegion),
    );
    final view = tester.widget<CustomScrollView>(
      find.byKey(const Key('detail_directory_scroll')),
    );
    expect(view.controller, same(region.controller));
    expect(region.controller.position.maxScrollExtent, greaterThan(0));
  });

  testWidgets('inactive Legado directory leaves volume paging disabled', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LegadoBookDirectory.offline(
            bookId: 'offline',
            chapters: _chapters,
            cachedIds: const {},
            currentIndex: null,
            volumePagingEnabled: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final region = tester.widget<VolumePagingRegion>(
      find.byType(VolumePagingRegion),
    );
    expect(region.enabled, isFalse);
    expect(
      tester
          .widget<ListView>(find.byKey(const Key('legado-toc-list')))
          .controller,
      same(region.controller),
    );
  });
}

final _chapters = [
  for (var i = 0; i < 80; i++)
    Chapter(itemId: '$i', title: 'Chapter $i', volumeName: 'Volume'),
];
