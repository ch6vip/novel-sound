import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/portrait_styles.dart';
import 'package:fqapp/pages/read_aloud_portrait_styles.dart';
import 'package:fqapp/pages/read_aloud_surface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'portrait presets are separate, ordered, mutable and scoped to the book',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = PortraitStyleStore();
      await store.load();
      expect(store.enabled.length, 5);
      expect(store.selected('book', fallback: 'GUOMAN'), 'donghua_2d');
      await store.save(label: '墨线', prompt: '黑白线描');
      final key = store.all.keys.last;
      await store.save(id: key, label: '水墨', prompt: '浓淡墨线');
      await store.reorder([key, ...portraitTemplates.keys]);
      await store.remember('book', key);
      await store.remember('other', '');
      await store.rememberImageSize('book', '1024x1536');
      await store.rememberImageSize('other', '');
      final restored = PortraitStyleStore();
      await restored.load();
      expect(restored.imageSize('book'), '1024x1536');
      expect(restored.imageSize('other'), '');
      expect(restored.imageSize('unconfigured'), isNull);
      expect(restored.enabled.keys.first, key);
      expect(restored.enabled[key]?.prompt, '浓淡墨线');
      expect(restored.selected('book'), key);
      expect(restored.selected('other', fallback: 'GUOMAN'), '');
      await restored.setEnabled({key}, false);
      expect(restored.selected('book'), '');
      await restored.setEnabled({key}, true);
      expect(restored.selected('book'), key);
      await expectLater(
        restored.save(id: 'campus', label: 'A', prompt: 'b'),
        throwsFormatException,
      );
      await restored.delete({'campus', key});
      final last = PortraitStyleStore();
      await last.load();
      expect(last.enabled.keys, portraitTemplates.keys);
      expect(last.selected('book'), '');
    },
  );

  test('only the selected reference adds identity guidance to the prompt', () {
    final prompt = characterPortraitPrompt(
      name: '甲',
      description: '青衣',
      styleId: 'campus',
      hasReference: true,
    );
    expect(prompt, contains('容貌参考'));
    expect(prompt, contains(portraitTemplates['campus']!.prompt));
    expect(
      characterPortraitPrompt(name: '甲', description: '青衣'),
      isNot(contains('容貌参考')),
    );
    expect(portraitReferenceSupported('openai/dall-e-3'), isFalse);
    expect(portraitReferenceSupported('gpt-image-1'), isTrue);
    expect(
      () => characterPortraitPrompt(
        name: '甲',
        description: '青衣',
        styleId: 'unknown',
      ),
      throwsFormatException,
    );
  });

  testWidgets(
    'small e-ink layout supports create, hide and delete without losing presets',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(320, 660);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: Scaffold(
            body: ReadAloudSurfaceStyle(
              eink: true,
              liquid: false,
              child: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showPortraitStyleManager(context),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新建画风'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('portrait-style-label')),
        '素描',
      );
      await tester.enterText(
        find.byKey(const ValueKey('portrait-style-prompt')),
        '铅笔素描',
      );
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final key = portraitStyles.keys.last;
      expect(portraitStyles[key]?.label, '素描');
      await tester.scrollUntilVisible(
        find.text('素描'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final row = find.byKey(ValueKey('portrait-style-$key'));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: row, matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      expect(portraitStyles.containsKey(key), isFalse);
      await tester.tap(find.byTooltip('管理素描'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除').last);
      await tester.pumpAndSettle();
      expect(PortraitStyleStore.instance.all.containsKey(key), isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
