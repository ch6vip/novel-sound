import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_image_generation.dart';
import 'package:fqapp/services/ai_image_output_sizes.dart';

void main() {
  AiImageOutputSizeTable table(
    AiImageProtocol protocol,
    String model, {
    String base = 'https://proxy.invalid/v1',
  }) => aiImageOutputSizes(baseUrl: base, model: model, protocol: protocol);

  test(
    'NG Gemini tables preserve aspect ratios, model-specific tiers and dimensions',
    () {
      final flash = table(
        AiImageProtocol.gemini,
        'models/gemini-2.5-flash-image',
      );
      expect(flash.entries.length, 10);
      expect(flash.sizeTiers, isEmpty);
      expect(flash.matching('864x1184')!.selectionKey, '3:4/864x1184');
      final pro = table(AiImageProtocol.gemini, 'gemini-3-pro-image-preview');
      expect(pro.entries.length, 30);
      expect(pro.sizeTiers, ['1K', '2K', '4K']);
      expect(pro.matching('3:4/4K')!.dimensions, '3584 × 4800');
      expect(pro.matching('3:4/3K'), isNull);
      final wide = table(
        AiImageProtocol.gemini,
        'gemini-3.1-flash-image-preview',
      );
      expect(wide.entries.length, 42);
      expect(wide.matching('1:8/4K')!.dimensions, '1536 × 12288');
      expect(table(AiImageProtocol.gemini, 'custom-image').ratios, isEmpty);
    },
  );

  test('NG Agnes 2.0 pixel sizes and 2.1/2.5 four tiers remain distinct', () {
    expect(
      table(
        AiImageProtocol.agnes,
        'agnes-image-2.0-flash',
      ).matching('768x1024')!.ratio,
      '3:4',
    );
    for (final model in ['agnes-image-2.1-flash', 'agnes-image-2.5-flash']) {
      final sizes = table(AiImageProtocol.agnes, model);
      expect(sizes.entries.length, 32);
      expect(sizes.sizeTiers, ['1K', '2K', '3K', '4K']);
      expect(sizes.matching('3:4/3K')!.dimensions, '2592 × 3456');
      expect(sizes.matching('9:16/4K')!.dimensions, '2944 × 5248');
    }
  });

  test(
    'NG Seedream tables follow model version instead of offering every tier',
    () {
      expect(
        table(AiImageProtocol.ark, 'doubao-seedream-4-0').entries.length,
        21,
      );
      final v45 = table(AiImageProtocol.ark, 'doubao-seedream-4-5');
      expect(v45.entries.length, 14);
      expect(v45.matching('3:4/3520x4704')!.dimensions, '3520 × 4704');
      expect(v45.matching('3:4/2592x3456'), isNull);
      expect(
        table(
          AiImageProtocol.ark,
          'doubao-seedream-5-0-lite',
        ).matching('3:4/2592x3456'),
        isNotNull,
      );
      for (final model in [
        'dola-seedream-5-0-pro',
        'doubao-seedream-5-0-flash',
        'seedream-5-5',
      ]) {
        final sizes = table(AiImageProtocol.ark, model);
        expect(sizes.entries.length, 21);
        expect(sizes.matching('3:4/1776x2368'), isNotNull);
        expect(sizes.matching('3:4/3520x4704'), isNull);
      }
      expect(table(AiImageProtocol.ark, 'ep-user-endpoint').ratios, isEmpty);
    },
  );

  test('OpenAI official, GPT-image and compatible custom tables match NG', () {
    expect(table(AiImageProtocol.openAi, 'gpt-image-1').entries.length, 3);
    expect(
      table(
        AiImageProtocol.openAi,
        'team/gpt-image-2.1-2026-12-01',
      ).entries.length,
      7,
    );
    expect(table(AiImageProtocol.openAi, 'custom').ratios, isEmpty);
    expect(
      table(
        AiImageProtocol.openAi,
        'custom',
        base: 'https://api.openai.com/v1',
      ).entries.length,
      3,
    );
  });

  test('every offered preset produces the selected native request size', () {
    for (final choice in [
      (api: AiImageProtocol.gemini, model: 'gemini-2.5-flash-image'),
      (api: AiImageProtocol.gemini, model: 'gemini-3-pro-image-preview'),
      (api: AiImageProtocol.gemini, model: 'gemini-3.1-flash-image-preview'),
      (api: AiImageProtocol.agnes, model: 'agnes-image-2.0-flash'),
      (api: AiImageProtocol.agnes, model: 'agnes-image-2.5-flash'),
      (api: AiImageProtocol.ark, model: 'doubao-seedream-4-0'),
      (api: AiImageProtocol.ark, model: 'doubao-seedream-4-5'),
      (api: AiImageProtocol.ark, model: 'doubao-seedream-5-0-lite'),
      (api: AiImageProtocol.ark, model: 'doubao-seedream-5-0-pro'),
      (api: AiImageProtocol.openAi, model: 'gpt-image-2'),
    ]) {
      final sizes = table(choice.api, choice.model);
      for (final size in sizes.entries) {
        final request = buildAiImageRequest(
          baseUrl: 'https://proxy.invalid/v1',
          protocol: choice.api,
          model: choice.model,
          prompt: 'test portrait',
          apiKey: 'test-key',
          sizeKey: size.selectionKey,
        );
        final body = jsonDecode(utf8.decode(request.body)) as Map;
        if (choice.api == AiImageProtocol.gemini) {
          final config = body['generationConfig']['imageConfig'];
          expect(config['aspectRatio'], size.ratio);
          expect(
            config['imageSize'],
            sizes.sizeTiers.isEmpty ? isNull : size.size,
          );
        } else {
          expect(body['size'], size.size);
          if (choice.api == AiImageProtocol.agnes &&
              sizes.sizeTiers.isNotEmpty) {
            expect(body['ratio'], size.ratio);
          }
        }
      }
    }
  });
}
