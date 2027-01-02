// Native wire contracts follow Legado NG 18f1160b AiImageGenerationApi.kt.
import 'dart:convert';
import 'dart:typed_data';

import 'ai_reading/ai_client.dart';

enum AiImageProtocol {
  auto('自动识别官方端点'),
  openAi('OpenAI 兼容'),
  gemini('Gemini 原生'),
  ark('Ark / Seedream 原生'),
  agnes('Agnes 原生');

  const AiImageProtocol(this.label);
  final String label;
  static AiImageProtocol parse(Object? value) =>
      values.where((item) => item.name == value).firstOrNull ?? auto;
}

AiImageProtocol resolveAiImageProtocol(
  String baseUrl, [
  AiImageProtocol selected = AiImageProtocol.auto,
]) {
  if (selected != AiImageProtocol.auto) return selected;
  return switch (Uri.tryParse(baseUrl)?.host.toLowerCase()) {
    'generativelanguage.googleapis.com' => AiImageProtocol.gemini,
    'ark.cn-beijing.volces.com' ||
    'ark.ap-southeast.bytepluses.com' => AiImageProtocol.ark,
    'apihub.agnes-ai.com' || 'apihub.agnes-ai.cn' => AiImageProtocol.agnes,
    _ => AiImageProtocol.openAi,
  };
}

bool aiImageSupportsReference(AiImageProtocol protocol, String model) =>
    protocol == AiImageProtocol.ark
    ? !model.contains('seedream-3-')
    : model.split('/').last != 'dall-e-3';

const aiImageMaximumBytes = 32 * 1024 * 1024;
const aiImageReferenceMaximumBytes = 8 * 1024 * 1024;
const aiImageMaximumResponseBytes =
    ((aiImageMaximumBytes + 2) ~/ 3) * 4 + 64 * 1024;

/// Request-local credentials have no serialization or diagnostic representation.
class AiImageRequest {
  const AiImageRequest(this.uri, this.headers, this.body, this.contentType);
  final Uri uri;
  final Map<String, String> headers;
  final Uint8List body;
  final String contentType;
}

Uri aiImageEndpoint(
  String baseUrl,
  AiImageProtocol protocol,
  String model, {
  bool reference = false,
}) {
  final base = Uri.tryParse(baseUrl.trim());
  if (base == null ||
      base.scheme != 'https' ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty ||
      base.hasQuery ||
      base.hasFragment) {
    throw const AiNetworkException(
      'INVALID_BASE_URL',
      '图像服务地址须为不含账号、查询参数或片段的 HTTPS 地址',
    );
  }
  final segments = base.pathSegments.where((part) => part.isNotEmpty).toList();
  if (segments.length >= 2 &&
      (segments.sublist(segments.length - 2).join('/') == 'chat/completions' ||
          segments.sublist(segments.length - 2).join('/') ==
              'images/generations' ||
          segments.sublist(segments.length - 2).join('/') == 'images/edits')) {
    segments.removeRange(segments.length - 2, segments.length);
  }
  if (protocol == AiImageProtocol.gemini) {
    if (segments.lastOrNull == 'models') segments.removeLast();
    final id = model.startsWith('models/') ? model.substring(7) : model;
    return base.replace(
      pathSegments: [...segments, 'models', '$id:generateContent'],
    );
  }
  return base.replace(
    pathSegments: [
      ...segments,
      'images',
      reference && protocol == AiImageProtocol.openAi ? 'edits' : 'generations',
    ],
  );
}

typedef _ImageSize = ({String ratio, String size, bool tier});

_ImageSize _size(AiImageProtocol protocol, String model, String key) {
  final selected = key.trim();
  final id = model.split('/').last;
  final agnesTiered =
      id == 'agnes-image-2.1-flash' || id == 'agnes-image-2.5-flash';
  if (protocol == AiImageProtocol.agnes &&
      !agnesTiered &&
      id != 'agnes-image-2.0-flash') {
    throw const AiNetworkException(
      'UNSUPPORTED_IMAGE_MODEL',
      '请选择 NG 支持的 Agnes Image 2.0、2.1 或 2.5 Flash 图像模型',
    );
  }
  if (selected.isEmpty || selected == 'auto' || selected == 'auto/auto') {
    return protocol == AiImageProtocol.agnes
        ? (
            ratio: '3:4',
            size: agnesTiered ? '1K' : '768x1024',
            tier: agnesTiered,
          )
        : (ratio: 'auto', size: 'auto', tier: false);
  }
  final slash = selected.indexOf('/');
  var ratio = slash < 0 ? '' : selected.substring(0, slash);
  final size = slash < 0 ? selected : selected.substring(slash + 1);
  const gemini25Pixels = {
    '1024x1024': '1:1',
    '832x1248': '2:3',
    '1248x832': '3:2',
    '864x1184': '3:4',
    '1184x864': '4:3',
    '768x1344': '9:16',
    '1344x768': '16:9',
    '896x1152': '4:5',
    '1152x896': '5:4',
    '1536x672': '21:9',
  };
  if (ratio.isEmpty &&
      protocol == AiImageProtocol.gemini &&
      id.startsWith('gemini-2.5-flash-image')) {
    ratio = gemini25Pixels[size] ?? '';
  }
  final pixel = RegExp(r'^(\d{2,5})x(\d{2,5})$').firstMatch(size);
  if (ratio.isEmpty && pixel != null) {
    final width = int.parse(pixel[1]!), height = int.parse(pixel[2]!);
    int gcd(int a, int b) => b == 0 ? a : gcd(b, a % b);
    final divisor = gcd(width, height);
    ratio = '${width ~/ divisor}:${height ~/ divisor}';
  }
  if (ratio.isEmpty) ratio = '1:1';
  final tier = RegExp(r'^[1234]K$').hasMatch(size);
  final validRatio =
      RegExp(r'^\d{1,5}:\d{1,5}$').hasMatch(ratio) &&
      ratio.split(':').every((part) => int.parse(part) > 0);
  if (!validRatio || pixel == null && !tier) {
    throw const AiNetworkException(
      'INVALID_IMAGE_SIZE',
      '尺寸请填写像素尺寸或比例/档位，例如 1024x1536、3:4/4K',
    );
  }
  if (pixel != null) {
    final width = int.parse(pixel[1]!), height = int.parse(pixel[2]!);
    if (width <= 0 || height <= 0 || width * height > 50000000) {
      throw const AiNetworkException(
        'INVALID_IMAGE_SIZE',
        '图片尺寸须为正数且不超过 5000 万像素',
      );
    }
  }
  switch (protocol) {
    case AiImageProtocol.gemini:
      final supportedRatios = {
        '1:1',
        '2:3',
        '3:2',
        '3:4',
        '4:3',
        '9:16',
        '16:9',
        '4:5',
        '5:4',
        '21:9',
      };
      final wide =
          id.startsWith('gemini-3.1-flash-image') ||
          id.startsWith('gemini-nano-banana-2.1');
      if (wide) supportedRatios.addAll({'1:4', '4:1', '1:8', '8:1'});
      final tiered =
          wide ||
          id.startsWith('gemini-3-pro-image') ||
          id == 'nano-banana-pro-preview';
      final flash25 = id.startsWith('gemini-2.5-flash-image');
      if (!supportedRatios.contains(ratio) ||
          (tiered
              ? !tier || !{'1K', '2K', '4K'}.contains(size)
              : !flash25 || gemini25Pixels[size] != ratio)) {
        throw const AiNetworkException(
          'INVALID_IMAGE_SIZE',
          '所选 Gemini 模型不支持该比例或分辨率档位',
        );
      }
    case AiImageProtocol.agnes:
      if (agnesTiered
          ? !tier ||
                !{
                  '1:1',
                  '3:4',
                  '4:3',
                  '16:9',
                  '9:16',
                  '2:3',
                  '3:2',
                  '21:9',
                }.contains(ratio)
          : !{'1024x1024', '1024x768', '768x1024'}.contains(size)) {
        throw const AiNetworkException(
          'INVALID_IMAGE_SIZE',
          'Agnes 2.0 使用像素尺寸，2.1/2.5 使用比例与 1K、2K、3K、4K 档位',
        );
      }
    case AiImageProtocol.openAi:
    case AiImageProtocol.ark:
    case AiImageProtocol.auto:
      if (tier) {
        throw const AiNetworkException(
          'INVALID_IMAGE_SIZE',
          '此图像协议使用像素尺寸，请填写例如 2592x3456',
        );
      }
  }
  return (ratio: ratio, size: size, tier: tier);
}

typedef _ValidatedImageRequest = ({
  AiImageProtocol protocol,
  Uri uri,
  _ImageSize size,
});

_ValidatedImageRequest _validateAiImageRequest({
  required String baseUrl,
  required String model,
  required String prompt,
  String? apiKey,
  AiImageProtocol protocol = AiImageProtocol.auto,
  String sizeKey = '',
  List<Uint8List> references = const [],
}) {
  final api = resolveAiImageProtocol(baseUrl, protocol);
  final key = apiKey?.trim();
  if (key != null &&
      (key.isEmpty ||
          key.codeUnits.any((unit) => unit < 0x21 || unit > 0x7e))) {
    throw const AiNetworkException(
      'MISSING_KEY',
      '图像服务 API Key 无效，请在 AI 设置中检查',
    );
  }
  if (model.trim().isEmpty ||
      model.contains(RegExp(r'[\x00-\x1f\x7f]')) ||
      prompt.trim().isEmpty) {
    throw const AiNetworkException('INVALID_IMAGE_REQUEST', '请填写图像模型和生成提示词');
  }
  final uri = aiImageEndpoint(
    baseUrl,
    api,
    model,
    reference: references.isNotEmpty,
  );
  final size = _size(api, model, sizeKey);
  if (references.isNotEmpty && !aiImageSupportsReference(api, model)) {
    throw const AiNetworkException(
      'REFERENCE_UNSUPPORTED',
      '当前模型不支持参考图，请切换模型或明确取消参考图',
    );
  }
  final limit = api == AiImageProtocol.openAi
      ? 20 * 1024 * 1024
      : aiImageReferenceMaximumBytes;
  for (final image in references) {
    if (image.isEmpty || image.length > limit) {
      throw AiNetworkException(
        'REFERENCE_TOO_LARGE',
        '参考图片须为有效图片且不超过 ${limit ~/ (1024 * 1024)} MiB',
      );
    }
    aiImageMimeType(image);
  }
  return (protocol: api, uri: uri, size: size);
}

/// Performs local validation before a paid request is admitted. This deliberately
/// avoids base64 encoding, request allocation or network access.
void validateAiImageRequest({
  required String baseUrl,
  required String model,
  required String prompt,
  String? apiKey,
  AiImageProtocol protocol = AiImageProtocol.auto,
  String sizeKey = '',
  List<Uint8List> references = const [],
}) {
  _validateAiImageRequest(
    baseUrl: baseUrl,
    model: model,
    prompt: prompt,
    apiKey: apiKey,
    protocol: protocol,
    sizeKey: sizeKey,
    references: references,
  );
}

AiImageRequest buildAiImageRequest({
  required String baseUrl,
  required String model,
  required String prompt,
  required String apiKey,
  AiImageProtocol protocol = AiImageProtocol.auto,
  String sizeKey = '',
  List<Uint8List> references = const [],
}) {
  final validated = _validateAiImageRequest(
    baseUrl: baseUrl,
    model: model,
    prompt: prompt,
    apiKey: apiKey,
    protocol: protocol,
    sizeKey: sizeKey,
    references: references,
  );
  final api = validated.protocol, uri = validated.uri, size = validated.size;
  final key = apiKey.trim();
  String dataUrl(Uint8List bytes) =>
      'data:${aiImageMimeType(bytes)};base64,${base64Encode(bytes)}';
  final headers = api == AiImageProtocol.gemini
      ? {'x-goog-api-key': key}
      : {'Authorization': 'Bearer $key'};
  final fields = <String, Object>{};
  switch (api) {
    case AiImageProtocol.gemini:
      fields.addAll({
        'contents': [
          {
            'role': 'user',
            'parts': [
              {'text': prompt},
              for (final image in references)
                {
                  'inlineData': {
                    'mimeType': aiImageMimeType(image),
                    'data': base64Encode(image),
                  },
                },
            ],
          },
        ],
        'generationConfig': {
          'responseModalities': ['IMAGE'],
          if (size.size != 'auto')
            'imageConfig': {
              'aspectRatio': size.ratio,
              if (size.tier) 'imageSize': size.size,
            },
        },
      });
    case AiImageProtocol.agnes:
      fields.addAll({
        'model': model,
        'prompt': prompt,
        'size': size.size,
        if (size.tier) 'ratio': size.ratio,
        if (references.isEmpty)
          'return_base64': true
        else
          'extra_body': {
            'image': references.map(dataUrl).toList(),
            'response_format': 'b64_json',
          },
      });
    case AiImageProtocol.ark:
      fields.addAll({
        'model': model,
        'prompt': prompt,
        if (size.size != 'auto') 'size': size.size,
        'response_format': 'b64_json',
        if (references.isNotEmpty)
          'image': references.length == 1
              ? dataUrl(references.single)
              : references.map(dataUrl).toList(),
      });
    case AiImageProtocol.openAi:
    case AiImageProtocol.auto:
      fields.addAll({
        'model': model,
        'prompt': prompt,
        'n': 1,
        if (size.size != 'auto') 'size': size.size,
        if (!model.split('/').last.startsWith('gpt-image-'))
          'response_format': 'b64_json',
      });
      if (references.isNotEmpty) {
        final boundary = 'portrait_${DateTime.now().microsecondsSinceEpoch}';
        final bytes = BytesBuilder(copy: false);
        void text(String value) => bytes.add(utf8.encode(value));
        for (final field in fields.entries) {
          text(
            '--$boundary\r\nContent-Disposition: form-data; name="${field.key}"\r\n\r\n${field.value}\r\n',
          );
        }
        for (final (index, image) in references.indexed) {
          final mime = aiImageMimeType(image);
          final extension = mime == 'image/jpeg' ? 'jpg' : mime.substring(6);
          text(
            '--$boundary\r\nContent-Disposition: form-data; name="${references.length == 1 ? 'image' : 'image[]'}"; filename="reference_$index.$extension"\r\nContent-Type: $mime\r\n\r\n',
          );
          bytes.add(image);
          text('\r\n');
        }
        text('--$boundary--\r\n');
        return AiImageRequest(
          uri,
          Map.unmodifiable(headers),
          bytes.takeBytes(),
          'multipart/form-data; boundary=$boundary',
        );
      }
  }
  return AiImageRequest(
    uri,
    Map.unmodifiable(headers),
    Uint8List.fromList(utf8.encode(jsonEncode(fields))),
    'application/json',
  );
}

class AiImageResponse {
  const AiImageResponse({this.bytes, this.url});
  final Uint8List? bytes;
  final Uri? url;
}

AiImageResponse decodeAiImageResponse(
  Object? raw,
  AiImageProtocol protocol, {
  int maximumImageBytes = aiImageMaximumBytes,
}) {
  String? encoded;
  Object? url;
  if (raw is Map && protocol == AiImageProtocol.gemini) {
    final candidates = raw['candidates'];
    final first = candidates is List ? candidates.firstOrNull : null;
    if (first is Map &&
        (first['finishReason'] == null || first['finishReason'] == 'STOP')) {
      final content = first['content'];
      final parts = content is Map ? content['parts'] : null;
      if (parts is List) {
        for (final part in parts) {
          if (part is! Map || part['thought'] == true) continue;
          final inline = part['inlineData'];
          if (inline is Map &&
              inline['mimeType'] is String &&
              (inline['mimeType'] as String).startsWith('image/') &&
              inline['data'] is String) {
            encoded = inline['data'] as String;
            break;
          }
        }
      }
    }
  } else if (raw is Map) {
    final data = raw['data'];
    final first = data is List ? data.firstOrNull : null;
    if (first is Map) {
      encoded = first['b64_json'] is String
          ? first['b64_json'] as String
          : null;
      url = first['url'];
    }
  }
  if (encoded != null) {
    if (encoded.length > ((maximumImageBytes + 2) ~/ 3) * 4) {
      throw const AiNetworkException('RESPONSE_TOO_LARGE', '生成图片超过允许的文件大小');
    }
    try {
      final bytes = base64Decode(encoded);
      if (bytes.isEmpty || bytes.length > maximumImageBytes) {
        throw const FormatException();
      }
      aiImageMimeType(bytes);
      return AiImageResponse(bytes: bytes);
    } catch (_) {
      throw const AiNetworkException(
        'INVALID_IMAGE_RESPONSE',
        '图片 Base64 数据无效或不是支持的图片格式',
      );
    }
  }
  final uri = url is String ? Uri.tryParse(url) : null;
  if (uri != null &&
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment) {
    return AiImageResponse(url: uri);
  }
  throw const AiNetworkException(
    'NO_IMAGE',
    '提供商未返回有效的 PNG/JPEG/WebP 图片，或生成被服务端中止',
  );
}

String aiImageMimeType(Uint8List bytes) {
  if (bytes.length > 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47) {
    return 'image/png';
  }
  if (bytes.length > 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff) {
    return 'image/jpeg';
  }
  if (bytes.length > 12 &&
      ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
      ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
    return 'image/webp';
  }
  throw const AiNetworkException(
    'INVALID_IMAGE_RESPONSE',
    '图片须为支持的 PNG/JPEG/WebP 格式',
  );
}
