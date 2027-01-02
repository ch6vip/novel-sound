import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_device.dart';
import 'package:fqapp/services/reader_config_values.dart';
import 'package:fqapp/widgets/reader/reader_configurable_tips.dart';

void main() {
  test('旧配置不自动启用预设', () {
    expect(readerHasConfiguredTips(const ReaderConfigValues()), isFalse);
    expect(
      const ReaderConfigValues({
        'tipsConfigured': true,
      }).flag('chapterTipsLayout'),
      isFalse,
    );
  });
  for (final width in [280.0, 320.0, 360.0, 430.0, 800.0]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('长章节名、进度与时间 $width dp × $scale', (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 360));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        var back = 0;
        final title = '第八章 一个很长的章节名' * 8;
        Widget panel({
          bool progress = true,
          Map<String, dynamic> edits = const {},
        }) => MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 360),
                textScaler: TextScaler.linear(scale),
              ),
              child: Column(
                children: [
                  for (final header in [true, false])
                    ReaderConfigurableTips(
                      header: header,
                      style: const ReaderConfigValues(
                        readerChapterTipsPreset,
                      ).update(edits),
                      preset: ReaderThemePreset.light,
                      status: ReaderDeviceStatus(
                        time: DateTime(2026, 1, 1, 12, 34),
                        battery: 90,
                      ),
                      bookTitle: '书名',
                      chapterTitle: title,
                      progress: 1,
                      chapterIndex: 7,
                      chapterCount: 8,
                      onBack: () => back++,
                      showProgress: progress,
                    ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpWidget(panel());
        expect(
          tester.getSize(find.text(title)).width,
          greaterThan(width * .65),
        );
        expect(find.text('100.0%'), findsOneWidget);
        expect(find.text('12:34'), findsOneWidget);
        expect(find.byIcon(Icons.battery_full), findsOneWidget);
        await tester.tap(find.byTooltip('返回'));
        expect(back, 1);
        final height = tester
            .getSize(find.byType(ReaderConfigurableTips).last)
            .height;
        await tester.pumpWidget(panel(progress: false));
        expect(
          tester.getSize(find.byType(ReaderConfigurableTips).last).height,
          height,
        );
        await tester.pumpWidget(panel(edits: {'tipHeaderMiddle': 7}));
        expect(find.text('书名'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
