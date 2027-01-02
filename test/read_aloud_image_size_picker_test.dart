import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/read_aloud_image_size_picker.dart';
import 'package:fqapp/services/ai_image_generation.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'switching models preserves legacy manual dimensions and exposes their own preset tiers',
    (tester) async {
      final size = TextEditingController(text: '2592x3456');
      addTearDown(size.dispose);
      Future<void> show(AiImageProtocol protocol, String model) =>
          tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: ReadAloudImageSizePicker(
                    controller: size,
                    baseUrl: 'https://proxy.invalid/v1',
                    protocol: protocol,
                    model: model,
                  ),
                ),
              ),
            ),
          );
      await show(AiImageProtocol.ark, 'doubao-seedream-5-0-lite');
      expect(size.text, '2592x3456');
      final resolution = find.byKey(
        const ValueKey('read-aloud-portrait-size-resolution'),
      );
      expect(
        tester
            .widget<DropdownButton<String>>(
              find.descendant(
                of: resolution,
                matching: find.byType(DropdownButton<String>),
              ),
            )
            .items!
            .length,
        3,
      );
      await show(AiImageProtocol.gemini, 'gemini-3-pro-image-preview');
      expect(size.text, '2592x3456');
      expect(find.text('手工尺寸（保留原值）'), findsOneWidget);
      final ratio = find.byKey(
        const ValueKey('read-aloud-portrait-size-ratio'),
      );
      await tester.tap(ratio);
      await tester.pumpAndSettle();
      await tester.tap(find.text('3:4').last);
      await tester.pumpAndSettle();
      expect(size.text, '3:4/1K');
      await tester.tap(resolution);
      await tester.pumpAndSettle();
      expect(find.textContaining('3K ·'), findsNothing);
      await tester.tap(find.text('4K · 3584 × 4800').last);
      await tester.pumpAndSettle();
      expect(size.text, '3:4/4K');
      await show(AiImageProtocol.agnes, 'agnes-image-2.5-flash');
      expect(size.text, '3:4/4K');
      expect(
        tester
            .widget<DropdownButton<String>>(
              find.descendant(
                of: resolution,
                matching: find.byType(DropdownButton<String>),
              ),
            )
            .items!
            .length,
        4,
      );
      await tester.tap(resolution);
      await tester.pumpAndSettle();
      await tester.tap(find.text('3K · 2592 × 3456').last);
      await tester.pumpAndSettle();
      expect(size.text, '3:4/3K');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'unknown compatible models keep manual values and an empty model default',
    (tester) async {
      final size = TextEditingController(text: '1200x1800');
      addTearDown(size.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReadAloudImageSizePicker(
              controller: size,
              baseUrl: 'https://proxy.invalid/v1',
              protocol: AiImageProtocol.openAi,
              model: 'custom',
            ),
          ),
        ),
      );
      expect(size.text, '1200x1800');
      expect(
        find.byKey(const ValueKey('read-aloud-portrait-size-resolution')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-portrait-size-ratio')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('跟随模型').last);
      await tester.pumpAndSettle();
      expect(size.text, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
