import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/read_aloud_player_panel.dart';
import 'package:fqapp/widgets/wenku/src/easy_glass.dart';
import 'package:fqapp/widgets/wenku/src/performance_preferences.dart';
import 'package:fqapp/widgets/wenku/wenku_glass.dart' show LiquidGlass;
import 'package:liquid_glass_easy/liquid_glass_easy.dart' show LiquidGlassLens;
import 'package:material_ui/material_ui.dart';

Widget _host(
  Widget child, {
  Brightness brightness = Brightness.light,
  bool highContrast = false,
  bool reducedMotion = false,
  PerformancePreferences preferences = const PerformancePreferences(),
  double width = 240,
  double textScale = 1,
}) => MaterialApp(
  theme: ThemeData(brightness: brightness),
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        highContrast: highContrast,
        disableAnimations: reducedMotion,
        textScaler: TextScaler.linear(textScale),
      ),
      child: PerformanceScope(
        preferences: preferences,
        child: Scaffold(
          body: Center(
            child: SizedBox(width: width, height: 100, child: child),
          ),
        ),
      ),
    ),
  ),
);

ReadAloudPanelHighlightPainter _highlight(WidgetTester tester) =>
    tester
            .widget<CustomPaint>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is CustomPaint &&
                    widget.painter is ReadAloudPanelHighlightPainter,
              ),
            )
            .painter!
        as ReadAloudPanelHighlightPainter;

void main() {
  for (final subtitle in [false, true]) {
    testWidgets(
      'NG ${subtitle ? 'subtitle' : 'transport'} saturates its lens',
      (tester) async {
        await tester.pumpWidget(
          _host(
            ReadAloudPlayerPanel(
              eink: false,
              liquid: true,
              subtitle: subtitle,
              child: const Text('清晰前景'),
            ),
          ),
        );
        final saturation = subtitle ? 1.15 : 1.30;
        expect(
          tester.widget<LiquidGlass>(find.byType(LiquidGlass)).saturation,
          saturation,
        );
        expect(
          tester
              .widget<EasyGlassSurface>(find.byType(EasyGlassSurface))
              .saturation,
          saturation,
        );
        final lens = tester.widget<LiquidGlassLens>(
          find.byType(LiquidGlassLens),
        );
        expect(lens.style.saturation, saturation);
        expect(lens.physicalOptics, isTrue);
        expect(lens.child, isNull);
        expect(lens.style.blur, subtitle ? 15 : 14);
        expect(lens.style.refractionWidth, subtitle ? 6 : 8);
        expect(lens.style.refractionIndex, 1.02);
        expect(lens.style.dispersion, subtitle ? .32 : .50);
        expect(lens.style.magnification, 1);
        expect(lens.style.color, Colors.transparent);
        expect(lens.style.specular!.intensity, 0);
        expect(lens.style.glow!.intensity, 0);
        final glass = tester.widget<LiquidGlass>(find.byType(LiquidGlass));
        expect(glass.radius, subtitle ? 15 : 19);
        expect(glass.tintOpacity, 0);
        expect(glass.shadowStrength, 0);
        final material = tester.widget<DecoratedBox>(
          find.byKey(
            ValueKey(
              subtitle ? 'ng-subtitle-material' : 'ng-transport-material',
            ),
          ),
        );
        final decoration = material.decoration as BoxDecoration;
        expect(decoration.border, isNull);
        final gradient = decoration.gradient! as LinearGradient;
        expect(gradient.begin, Alignment.topLeft);
        expect(gradient.end, Alignment.bottomRight);
        final scale = subtitle ? .68 : .44;
        final top = Color(subtitle ? 0x8f183b63 : 0x4f4376a6);
        final bottom = Color(subtitle ? 0x91041739 : 0x660a2543);
        expect(gradient.colors, [
          top.withValues(alpha: top.a * scale),
          bottom.withValues(alpha: bottom.a * scale),
        ]);
        final highlight = _highlight(tester);
        expect(highlight.highlightWidth, .5);
        expect(
          highlight.edgeHighlight.a,
          closeTo((0x50 / 255) * (subtitle ? .60 : .65), .00001),
        );
        expect(highlight.surfaceGloss.a, closeTo((0x0a / 255) * .24, .00001));
        expect(find.text('清晰前景'), findsOneWidget);
        expect(find.byType(ColorFiltered), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('shared glass keeps the existing neutral saturation default', (
    tester,
  ) async {
    await tester.pumpWidget(_host(const LiquidGlass(child: Text('默认玻璃'))));
    expect(tester.widget<LiquidGlass>(find.byType(LiquidGlass)).saturation, 1);
    expect(
      tester.widget<LiquidGlass>(find.byType(LiquidGlass)).lensStyle,
      isNull,
    );
    expect(
      tester.widget<EasyGlassSurface>(find.byType(EasyGlassSurface)).saturation,
      1,
    );
    expect(
      tester.widget<EasyGlassSurface>(find.byType(EasyGlassSurface)).lensStyle,
      isNull,
    );
    final lens = tester.widget<LiquidGlassLens>(find.byType(LiquidGlassLens));
    expect(lens.style.refractionWidth, 20);
    expect(lens.style.dispersion, 0);
    expect(lens.style.liteGlass, isFalse);
    expect(lens.physicalOptics, isFalse);
    expect(
      tester
          .widget<LiquidGlassLens>(find.byType(LiquidGlassLens))
          .style
          .saturation,
      1,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('NG transparent material keeps its original alpha and border', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const ReadAloudPlayerPanel(
          eink: false,
          liquid: false,
          child: Text('透明玻璃'),
        ),
      ),
    );
    expect(find.byType(LiquidGlass), findsNothing);
    final decoration =
        tester
                .widget<DecoratedBox>(
                  find.byKey(const ValueKey('ng-transport-material')),
                )
                .decoration
            as BoxDecoration;
    expect(decoration.border!.top.width, .5);
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('ng-transport-material')),
        matching: find.byWidgetPredicate(
          (w) => w is ColoredBox && w.color.a == 1,
        ),
      ),
      findsNothing,
    );
    expect(decoration.gradient!.colors, const [
      Color(0x4f4376a6),
      Color(0x660a2543),
    ]);
    expect(_highlight(tester).highlightWidth, .65);
    expect(_highlight(tester).highlightAlphaScale, 1);
    expect(_highlight(tester).glossAlphaScale, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('NG glass honours the blur performance preference', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const ReadAloudPlayerPanel(
          eink: false,
          liquid: true,
          child: Text('关闭模糊'),
        ),
        preferences: const PerformancePreferences(
          enabled: true,
          effects: {PerformanceEffect.glass, PerformanceEffect.motion},
        ),
      ),
    );
    final lens = tester.widget<LiquidGlassLens>(find.byType(LiquidGlassLens));
    expect(lens.style.blur, 0);
    expect(lens.style.refractionWidth, 8);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('non-Android NG glass uses the frosted renderer fallback', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.pumpWidget(
      _host(
        const ReadAloudPlayerPanel(
          eink: false,
          liquid: true,
          child: Text('降级玻璃'),
        ),
      ),
    );
    final lens = tester.widget<LiquidGlassLens>(find.byType(LiquidGlassLens));
    expect(lens.style.liteGlass, isTrue);
    expect(lens.child, isNull);
    expect(find.text('降级玻璃'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'panel settings preserve control bounds and pointer interaction',
    (tester) async {
      var taps = 0;
      Rect? original;
      for (final mode in [
        'liquid',
        'transparent',
        'plain',
        'eink',
        'high contrast',
        'reduced motion',
        'performance',
        'dark',
        'large text',
      ]) {
        await tester.pumpWidget(
          _host(
            ReadAloudPlayerPanel(
              eink: mode == 'eink',
              liquid: mode != 'transparent',
              plain: mode == 'plain',
              child: TextButton(
                key: const ValueKey('play-control'),
                onPressed: () => taps++,
                child: const Text('播放'),
              ),
            ),
            width: 160,
            textScale: mode == 'large text' ? 2 : 1,
            brightness: mode == 'dark' ? Brightness.dark : Brightness.light,
            highContrast: mode == 'high contrast',
            reducedMotion: mode == 'reduced motion',
            preferences: mode == 'performance'
                ? const PerformancePreferences(enabled: true)
                : const PerformancePreferences(),
          ),
        );
        final control = find.byKey(const ValueKey('play-control'));
        final bounds = tester.getRect(control);
        original ??= bounds;
        expect(bounds, original, reason: mode);
        if (!['liquid', 'dark', 'large text'].contains(mode)) {
          expect(find.byType(LiquidGlass), findsNothing, reason: mode);
        }
        final before = taps;
        await tester.tap(control);
        await tester.pump();
        expect(taps, before + 1, reason: mode);
        expect(tester.takeException(), isNull, reason: mode);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('NG highlight repaints when its material changes', () {
    const original = ReadAloudPanelHighlightPainter(19);
    expect(
      const ReadAloudPanelHighlightPainter(19).shouldRepaint(original),
      isFalse,
    );
    expect(
      const ReadAloudPanelHighlightPainter(
        19,
        highlightAlphaScale: .65,
      ).shouldRepaint(original),
      isTrue,
    );
    expect(
      const ReadAloudPanelHighlightPainter(
        19,
        glossAlphaScale: .24,
      ).shouldRepaint(original),
      isTrue,
    );
    expect(
      const ReadAloudPanelHighlightPainter(
        19,
        highlightWidth: .5,
      ).shouldRepaint(original),
      isTrue,
    );
  });
}
