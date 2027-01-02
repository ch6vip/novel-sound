import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/drama_ambient.dart';
import 'package:fqapp/widgets/player/drama_ambient_sides.dart';
import 'package:fqapp/widgets/player/playlet_more_panel_side.dart';

void main() {
  testWidgets('仅平板横屏更多菜单可切换并保存环境光', (tester) async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => DramaAmbient.current.value = DramaAmbient.medium);
    Widget menu(bool tablet) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 320,
          child: PlayletMorePanelSide(
            tabletLandscape: tablet,
            showOrientation: true,
            onStep: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpWidget(menu(false));
    expect(find.text('竖剧环境光'), findsNothing);
    await tester.pumpWidget(menu(true));
    expect(find.text('竖剧环境光'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    for (final level in [DramaAmbient.bright, DramaAmbient.off]) {
      await tester.tap(find.byKey(ValueKey('ambient-${level.name}')));
      await tester.pumpAndSettle();
      expect(DramaAmbient.current.value, level);
      expect(prefs.getString(DramaAmbient.key), level.name);
    }
  });

  testWidgets('两侧随同一画面换色，不影响正片和外部区域', (tester) async {
    const root = Key('root');
    const area = Rect.fromLTWH(200, 0, 200, 360);
    final reverse = ValueNotifier(false);
    addTearDown(reverse.dispose);
    addTearDown(() => DramaAmbient.current.value = DramaAmbient.medium);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: root,
          child: ColoredBox(
            color: const Color(0xff00ff00),
            child: Center(
              child: SizedBox(
                width: 600,
                height: 360,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: Colors.black),
                    Positioned.fromRect(
                      rect: area,
                      child: ValueListenableBuilder<bool>(
                        valueListenable: reverse,
                        builder: (_, swap, _) => Row(
                          children: [
                            for (final red in [!swap, swap])
                              Expanded(
                                child: ColoredBox(
                                  color: red
                                      ? const Color(0xffff0000)
                                      : const Color(0xff0000ff),
                                  child: const SizedBox.expand(),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const DramaAmbientSides(frame: area),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Future<List<int>> sample({int scale = 1}) async {
      await tester.pump();
      return (await tester.runAsync(() async {
        final img = await tester
            .renderObject<RenderRepaintBoundary>(find.byKey(root))
            .toImage(pixelRatio: scale.toDouble());
        try {
          final data = (await img.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          return [
            for (final x in [50, 200, 340, 460, 600, 750])
              data.getUint32((300 * img.width + x) * scale * 4) >> 8,
          ];
        } finally {
          img.dispose();
        }
      }))!;
    }

    final first = await sample();
    expect(first[0], 0x00ff00);
    expect(first[5], 0x00ff00);
    expect(first[2], 0xff0000);
    expect(first[3], 0x0000ff);
    expect(first[1] >> 16, greaterThan(30));
    expect(first[4] & 255, greaterThan(30));
    final dense = await sample(scale: 2);
    expect(dense[1] >> 16, greaterThan(30));
    expect(dense[4] & 255, greaterThan(30));
    reverse.value = true;
    final next = await sample();
    expect(next[1] & 255, greaterThan(30));
    expect(next[4] >> 16, greaterThan(30));
    DramaAmbient.current.value = DramaAmbient.bright;
    final bright = await sample();
    expect(bright[4], greaterThan(next[4]));
    DramaAmbient.current.value = DramaAmbient.off;
    expect(await sample(), [0x00ff00, 0, 0x0000ff, 0xff0000, 0, 0x00ff00]);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  test('环境光档位重载，未知值恢复中档', () async {
    SharedPreferences.setMockInitialValues({DramaAmbient.key: 'invalid'});
    final prefs = await SharedPreferences.getInstance();
    DramaAmbient.load(prefs);
    expect(DramaAmbient.current.value, DramaAmbient.medium);
    for (final level in DramaAmbient.values) {
      expect(await DramaAmbient.save(level), isTrue);
      DramaAmbient.current.value = DramaAmbient.medium;
      DramaAmbient.load(prefs);
      expect(DramaAmbient.current.value, level);
    }
    DramaAmbient.current.value = DramaAmbient.medium;
  });
}
