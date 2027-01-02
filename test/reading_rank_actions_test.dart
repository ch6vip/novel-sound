import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/models/reading_stats.dart';
import 'package:fqapp/widgets/mine/reading_rank_delete.dart';

void main() {
  testWidgets('选择仅限可见排行，取消确认不删除，长按不打开详情', (tester) async {
    final items = [
      for (final id in ['a', 'b', 'c'])
        ReadingRankItem(entry: {'id': id, 'title': id}, minutes: 12),
    ];
    Future<void> render(int count) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReadingRankActions(
            items: items.take(count).toList(),
            rowBuilder: (_, i, item) => TextButton(
              onPressed: () => fail('opened'),
              child: Text(item.title),
            ),
          ),
        ),
      ),
    );
    await render(3);
    await tester.longPress(find.text('a'));
    await tester.pumpAndSettle();
    expect(find.text('删除(1)'), findsOneWidget);
    await tester.tap(find.text('全选'));
    await tester.pump();
    expect(find.text('删除(3)'), findsOneWidget);
    await render(2);
    await tester.tap(find.text('删除(2)'));
    await tester.pumpAndSettle();
    expect(find.textContaining('选中的 2 条'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除阅读记录').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('《a》'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('删除阅读记录'), findsNWidgets(2));
  });
}
