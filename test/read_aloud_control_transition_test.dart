import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/pages/read_aloud_control_transition.dart';

void main() {
  for (final top in [true, false]) {
    testWidgets(
      'NG ${top ? 'top' : 'bottom'} controls use separate fade timings',
      (tester) async {
        Widget host(
          bool visible, {
          bool animate = true,
          bool reclaim = false,
        }) => MaterialApp(
          home: Scaffold(
            body: Center(
              child: ReadAloudControlTransition(
                visible: visible,
                top: top,
                animate: animate,
                reclaimSpace: reclaim,
                child: const SizedBox(
                  width: 200,
                  height: 100,
                  child: Text('控件'),
                ),
              ),
            ),
          ),
        );
        double opacity() => tester
            .widget<Opacity>(
              find.descendant(
                of: find.byType(ReadAloudControlTransition),
                matching: find.byType(Opacity),
              ),
            )
            .opacity;
        await tester.pumpWidget(host(false));
        final size = tester.getSize(find.byType(ReadAloudControlTransition));
        await tester.pumpWidget(host(true));
        await tester.pump(const Duration(milliseconds: 30));
        expect(opacity(), top ? greaterThan(0) : 0);
        await tester.pump(const Duration(milliseconds: 150));
        expect(opacity(), top ? 1 : lessThan(1));
        await tester.pump(const Duration(milliseconds: 40));
        expect(opacity(), 1);
        expect(tester.getSize(find.byType(ReadAloudControlTransition)), size);
        await tester.pumpWidget(host(false));
        expect(
          tester
              .widget<IgnorePointer>(
                find.descendant(
                  of: find.byType(ReadAloudControlTransition),
                  matching: find.byType(IgnorePointer),
                ),
              )
              .ignoring,
          isTrue,
        );
        await tester.pump(const Duration(milliseconds: 125));
        expect(opacity(), 0);
        await tester.pumpAndSettle();
        expect(tester.getSize(find.byType(ReadAloudControlTransition)), size);
        await tester.pumpWidget(host(true, animate: false));
        expect(opacity(), 1);
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('reversing and disabling motion preserve content identity', (
    tester,
  ) async {
    final key = GlobalKey();
    Widget host(bool visible, {bool animate = true}) => MaterialApp(
      home: ReadAloudControlTransition(
        visible: visible,
        top: false,
        animate: animate,
        reclaimSpace: true,
        child: SizedBox(key: key, height: 120, child: const Text('正文')),
      ),
    );
    await tester.pumpWidget(host(true));
    final element = key.currentContext;
    await tester.pumpWidget(host(false));
    await tester.pump(const Duration(milliseconds: 50));
    final before = tester.widget<Opacity>(find.byType(Opacity)).opacity;
    await tester.pumpWidget(host(true));
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, before);
    expect(key.currentContext, same(element));
    await tester.pumpWidget(host(false, animate: false));
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 0);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });
}
