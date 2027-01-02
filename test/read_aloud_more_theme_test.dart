import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_read_aloud_more.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/read_aloud_display.dart';
import 'package:fqapp/services/system_tts.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      '${brightness.name} drawer changes material using application brightness',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final display = ReadAloudDisplay();
        await display.set(ReadAloudOption.liquid, false);
        addTearDown(display.dispose);
        final playback = SystemTtsPlayback(
          SystemTtsBook(
            bookId: 'local:drawer-theme',
            title: '山间来信',
            chapters: [Chapter(itemId: 'one', title: '第一章', volumeName: '')],
            startIndex: 0,
            localOnly: true,
            initialContent: ChapterContent.fromPlainText('窗外的风轻轻吹过。'),
          ),
          beforePlay: () async {},
          onStop: () {},
        );
        addTearDown(playback.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: Scaffold(
                  body: TextButton(
                    onPressed: () => unawaited(
                      showReadAloudMore(
                        context,
                        playback: playback,
                        display: display,
                        dialogue: false,
                        previewHeight: (_) {},
                      ),
                    ),
                    child: const Text('打开设置'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开设置'));
        await tester.pumpAndSettle();
        final title = find.text('朗读设置');
        expect(Theme.of(tester.element(title)).brightness, Brightness.dark);
        await tester.ensureVisible(
          find.byKey(const ValueKey('read-aloud-setting-liquid-true')),
        );
        await tester.tap(
          find.byKey(const ValueKey('read-aloud-setting-liquid-true')),
        );
        await tester.pumpAndSettle();
        expect(display.liquid, isTrue);
        final liquidTheme = Theme.of(tester.element(title));
        expect(liquidTheme.brightness, brightness);
        final surface = liquidTheme.colorScheme.surface.computeLuminance();
        expect(
          surface,
          brightness == Brightness.light ? greaterThan(.75) : lessThan(.12),
        );
        await tester.tap(
          find.byKey(const ValueKey('read-aloud-setting-liquid-false')),
        );
        await tester.pumpAndSettle();
        expect(display.liquid, isFalse);
        expect(Theme.of(tester.element(title)).brightness, Brightness.dark);
        await tester.tap(find.byTooltip('关闭朗读设置'));
        await tester.pumpAndSettle();
        expect(title, findsNothing);
        final restored = ReadAloudDisplay();
        addTearDown(restored.dispose);
        await restored.load();
        expect(restored.liquid, isFalse);
      },
    );
  }
}
