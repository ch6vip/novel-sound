import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_image_generation.dart';
import 'package:fqapp/services/ai_reading/ai_client.dart';

void main() {
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
  );
  AiImageRequest request(
    AiImageProtocol protocol, {
    String model = 'custom-image',
    String size = '',
    List<Uint8List> references = const [],
    String base = 'https://images.invalid/v1',
  }) => buildAiImageRequest(
    protocol: protocol,
    baseUrl: base,
    model: model,
    prompt: '同一个人物，换为冬装',
    apiKey: 'test-secret',
    sizeKey: size,
    references: references,
  );
  Map body(AiImageRequest value) => jsonDecode(utf8.decode(value.body)) as Map;

  test('automatic protocol selection trusts exact official hosts only', () {
    expect(
      resolveAiImageProtocol(
        'https://generativelanguage.googleapis.com/v1beta',
      ),
      AiImageProtocol.gemini,
    );
    expect(
      resolveAiImageProtocol('https://ark.cn-beijing.volces.com/api/v3'),
      AiImageProtocol.ark,
    );
    expect(
      resolveAiImageProtocol('https://apihub.agnes-ai.cn/v1'),
      AiImageProtocol.agnes,
    );
    expect(
      resolveAiImageProtocol('https://apihub.agnes-ai.com/v1'),
      AiImageProtocol.agnes,
    );
    expect(
      resolveAiImageProtocol('https://apihub.agnes-ai.com.evil.invalid/v1'),
      AiImageProtocol.openAi,
    );
    expect(
      resolveAiImageProtocol('https://proxy.invalid/v1'),
      AiImageProtocol.openAi,
    );
    expect(
      resolveAiImageProtocol(
        'https://proxy.invalid/v1',
        AiImageProtocol.gemini,
      ),
      AiImageProtocol.gemini,
    );
  });

  test(
    'Gemini sends native inline reference and tiered aspect ratio without bearer credentials',
    () {
      final value = request(
        AiImageProtocol.gemini,
        model: 'models/gemini-3-pro-image-preview',
        size: '3:4/4K',
        references: [png],
        base: 'https://gemini.invalid/v1beta',
      );
      expect(
        value.uri.toString(),
        'https://gemini.invalid/v1beta/models/gemini-3-pro-image-preview:generateContent',
      );
      expect(value.headers['x-goog-api-key'], 'test-secret');
      expect(value.headers.containsKey('Authorization'), isFalse);
      expect(value.uri.query, isEmpty);
      final fields = body(value);
      expect(fields['generationConfig'], {
        'responseModalities': ['IMAGE'],
        'imageConfig': {'aspectRatio': '3:4', 'imageSize': '4K'},
      });
      final parts = (fields['contents'] as List).single['parts'] as List;
      expect(parts.first, {'text': '同一个人物，换为冬装'});
      expect(parts.last, {
        'inlineData': {'mimeType': 'image/png', 'data': base64Encode(png)},
      });
      final flash = body(
        request(
          AiImageProtocol.gemini,
          model: 'gemini-2.5-flash-image',
          size: '3:4/864x1184',
        ),
      );
      expect(flash['generationConfig']['imageConfig'], {'aspectRatio': '3:4'});
    },
  );

  test(
    'Ark uses JSON image data URLs and requests base64 for native 3K output',
    () {
      final value = request(
        AiImageProtocol.ark,
        model: 'doubao-seedream-5-0-lite',
        size: '3:4/2592x3456',
        references: [png],
        base: 'https://ark.invalid/api/v3',
      );
      expect(
        value.uri.toString(),
        'https://ark.invalid/api/v3/images/generations',
      );
      expect(value.headers['Authorization'], 'Bearer test-secret');
      expect(body(value), {
        'model': 'doubao-seedream-5-0-lite',
        'prompt': '同一个人物，换为冬装',
        'size': '2592x3456',
        'response_format': 'b64_json',
        'image': 'data:image/png;base64,${base64Encode(png)}',
      });
      expect(
        () => request(
          AiImageProtocol.ark,
          model: 'doubao-seedream-3-0-t2i',
          references: [png],
        ),
        throwsA(isA<AiNetworkException>()),
      );
    },
  );

  test(
    'Agnes uses return_base64 or extra_body image references with native ratio and tier',
    () {
      final generated = body(
        request(
          AiImageProtocol.agnes,
          model: 'agnes-image-2.5-flash',
          size: '3:4/3K',
        ),
      );
      expect(generated['size'], '3K');
      expect(generated['ratio'], '3:4');
      expect(generated['return_base64'], isTrue);
      final edited = body(
        request(
          AiImageProtocol.agnes,
          model: 'agnes-image-2.1-flash',
          size: '9:16/4K',
          references: [png],
        ),
      );
      expect(edited.containsKey('return_base64'), isFalse);
      expect(edited['extra_body'], {
        'image': ['data:image/png;base64,${base64Encode(png)}'],
        'response_format': 'b64_json',
      });
      expect(edited['ratio'], '9:16');
      expect(edited['size'], '4K');
    },
  );

  test('OpenAI compatible generation and multipart edits remain available', () {
    final value = request(AiImageProtocol.openAi, size: '1024x1536');
    expect(value.uri.path, '/v1/images/generations');
    expect(body(value)['response_format'], 'b64_json');
    expect(body(value)['size'], '1024x1536');
    expect(
      body(
        request(AiImageProtocol.openAi, model: 'gpt-image-1'),
      ).containsKey('response_format'),
      isFalse,
    );
    final edit = request(AiImageProtocol.openAi, references: [png]);
    expect(edit.uri.path, '/v1/images/edits');
    expect(edit.contentType, startsWith('multipart/form-data; boundary='));
    expect(
      utf8.decode(edit.body, allowMalformed: true),
      contains('name="image"'),
    );
  });

  test(
    'image requests reject unsafe endpoints and invalid selections before transport',
    () {
      for (final base in [
        'https://user:secret@images.invalid/v1',
        'https://images.invalid/v1?key=secret',
        'https://images.invalid/v1#secret',
        'http://images.invalid/v1',
      ]) {
        expect(
          () => request(AiImageProtocol.gemini, base: base),
          throwsA(isA<AiNetworkException>()),
        );
      }
      expect(
        () => request(
          AiImageProtocol.agnes,
          model: 'agnes-image-2.0-flash',
          size: '3:4/4K',
        ),
        throwsA(isA<AiNetworkException>()),
      );
      expect(
        () => request(
          AiImageProtocol.gemini,
          model: 'gemini-3-pro-image-preview',
          size: '3:4/3K',
        ),
        throwsA(isA<AiNetworkException>()),
      );
    },
  );

  test('Gemini ignores thought images and refuses a non-STOP candidate', () {
    Map<String, Object> response({String finish = 'STOP'}) => {
      'candidates': [
        {
          'finishReason': finish,
          'content': {
            'parts': [
              {
                'thought': true,
                'inlineData': {'mimeType': 'image/png', 'data': 'ignored'},
              },
              {'text': 'result'},
              {
                'inlineData': {
                  'mimeType': 'image/png',
                  'data': base64Encode(png),
                },
              },
            ],
          },
        },
      ],
    };
    expect(
      decodeAiImageResponse(response(), AiImageProtocol.gemini).bytes,
      png,
    );
    expect(
      () => decodeAiImageResponse(
        response(finish: 'SAFETY'),
        AiImageProtocol.gemini,
      ),
      throwsA(isA<AiNetworkException>()),
    );
    expect(
      () => decodeAiImageResponse({'candidates': []}, AiImageProtocol.gemini),
      throwsA(isA<AiNetworkException>()),
    );
  });

  test('native scene image protocols retain all four character references', () {
    final references = List.generate(4, (_) => png);
    final gemini = body(
      request(
        AiImageProtocol.gemini,
        model: 'gemini-3-pro-image-preview',
        references: references,
      ),
    );
    expect((gemini['contents'][0]['parts'] as List).length, 5);
    final ark = body(
      request(
        AiImageProtocol.ark,
        model: 'doubao-seedream-5-0-lite',
        references: references,
      ),
    );
    expect(
      ark['image'],
      List.filled(4, 'data:image/png;base64,${base64Encode(png)}'),
    );
    final agnes = body(
      request(
        AiImageProtocol.agnes,
        model: 'agnes-image-2.5-flash',
        references: references,
      ),
    );
    expect((agnes['extra_body']['image'] as List).length, 4);
  });

  test(
    'base64 and returned URLs are bounded and never carry API credentials',
    () {
      for (final protocol in [
        AiImageProtocol.openAi,
        AiImageProtocol.ark,
        AiImageProtocol.agnes,
      ]) {
        expect(
          decodeAiImageResponse({
            'data': [
              {'b64_json': base64Encode(png)},
            ],
          }, protocol).bytes,
          png,
        );
      }
      final image = decodeAiImageResponse({
        'data': [
          {'url': 'https://cdn.invalid/result.png?signature=test'},
        ],
      }, AiImageProtocol.openAi);
      expect(image.url!.host, 'cdn.invalid');
      for (final url in [
        'http://cdn.invalid/a.png',
        'https://user:pass@cdn.invalid/a.png',
      ]) {
        expect(
          () => decodeAiImageResponse({
            'data': [
              {'url': url},
            ],
          }, AiImageProtocol.openAi),
          throwsA(isA<AiNetworkException>()),
        );
      }
      expect(
        () => decodeAiImageResponse(
          {
            'data': [
              {'b64_json': base64Encode(png)},
            ],
          },
          AiImageProtocol.ark,
          maximumImageBytes: 1,
        ),
        throwsA(isA<AiNetworkException>()),
      );
      expect(
        () => decodeAiImageResponse({
          'data': [
            {'b64_json': 'not base64'},
          ],
        }, AiImageProtocol.agnes),
        throwsA(isA<AiNetworkException>()),
      );
    },
  );
}
