// Output dimensions follow Legado NG 18f1160b AiImageOutputSizes.kt.
import 'ai_image_generation.dart';

class AiImageOutputSize {
  const AiImageOutputSize(this.ratio, this.size, this.width, this.height);
  final String ratio, size;
  final int width, height;
  bool get isModelDefault => ratio == 'auto';
  String get selectionKey => '$ratio/$size';
  String get dimensions => '$width × $height';
}

class AiImageOutputSizeTable {
  AiImageOutputSizeTable(
    List<AiImageOutputSize> entries, {
    List<String> sizeTiers = const [],
    this.examplesOnly = false,
  }) : entries = List.unmodifiable(entries),
       sizeTiers = List.unmodifiable(sizeTiers);

  final List<AiImageOutputSize> entries;
  final List<String> sizeTiers;
  final bool examplesOnly;

  List<String> get ratios => entries
      .where((entry) => !entry.isModelDefault)
      .map((entry) => entry.ratio)
      .toSet()
      .toList(growable: false);

  /// Legacy pixel values and tier-only values remain unchanged until the user
  /// explicitly picks a preset. Matching only drives the displayed selection.
  AiImageOutputSize? matching(String key) {
    final value = key.trim();
    return entries
        .where(
          (entry) =>
              entry.selectionKey == value ||
              (sizeTiers.isEmpty && entry.size == value) ||
              (sizeTiers.isNotEmpty &&
                  entry.ratio == '1:1' &&
                  entry.size == value),
        )
        .firstOrNull;
  }
}

const _defaultSize = AiImageOutputSize('auto', 'auto', 0, 0);
final _defaultSizes = AiImageOutputSizeTable(const [_defaultSize]);
AiImageOutputSize _pixels(String ratio, int width, int height) =>
    AiImageOutputSize(ratio, '${width}x$height', width, height);

List<AiImageOutputSize> _common(
  int square,
  (int, int) portrait23,
  (int, int) portrait34,
  (int, int) portrait916,
) => [
  _pixels('1:1', square, square),
  _pixels('2:3', portrait23.$1, portrait23.$2),
  _pixels('3:2', portrait23.$2, portrait23.$1),
  _pixels('3:4', portrait34.$1, portrait34.$2),
  _pixels('4:3', portrait34.$2, portrait34.$1),
  _pixels('9:16', portrait916.$1, portrait916.$2),
  _pixels('16:9', portrait916.$2, portrait916.$1),
];

final _openAiStandard = AiImageOutputSizeTable([
  _pixels('1:1', 1024, 1024),
  _pixels('3:2', 1536, 1024),
  _pixels('2:3', 1024, 1536),
]);
final _openAiImage2 = AiImageOutputSizeTable([
  ..._openAiStandard.entries,
  _pixels('1:1', 2048, 2048),
  _pixels('16:9', 2048, 1152),
  _pixels('16:9', 3840, 2160),
  _pixels('9:16', 2160, 3840),
], examplesOnly: true);
final _agnesPixel = AiImageOutputSizeTable([
  _pixels('1:1', 1024, 1024),
  _pixels('4:3', 1024, 768),
  _pixels('3:4', 768, 1024),
]);
const _agnesTiers = ['1K', '2K', '3K', '4K'];
final _agnesTiered = AiImageOutputSizeTable([
  for (final entry in <String, List<(int, int)>>{
    '1:1': [(1024, 1024), (2048, 2048), (3072, 3072), (4096, 4096)],
    '3:4': [(864, 1152), (1728, 2304), (2592, 3456), (3456, 4608)],
    '4:3': [(1152, 864), (2304, 1728), (3456, 2592), (4608, 3456)],
    '16:9': [(1312, 736), (2624, 1472), (3936, 2208), (5248, 2944)],
    '9:16': [(736, 1312), (1472, 2624), (2208, 3936), (2944, 5248)],
    '2:3': [(832, 1248), (1664, 2496), (2496, 3744), (3328, 4992)],
    '3:2': [(1248, 832), (2496, 1664), (3744, 2496), (4992, 3328)],
    '21:9': [(1568, 672), (3136, 1344), (4704, 2016), (6272, 2688)],
  }.entries)
    for (final (index, dimensions) in entry.value.indexed)
      AiImageOutputSize(
        entry.key,
        _agnesTiers[index],
        dimensions.$1,
        dimensions.$2,
      ),
], sizeTiers: _agnesTiers);

final _gemini25 = AiImageOutputSizeTable([
  ..._common(1024, (832, 1248), (864, 1184), (768, 1344)),
  _pixels('4:5', 896, 1152),
  _pixels('5:4', 1152, 896),
  _pixels('21:9', 1536, 672),
]);
final _gemini1k = [
  ..._common(1024, (848, 1264), (896, 1200), (768, 1376)),
  _pixels('4:5', 928, 1152),
  _pixels('5:4', 1152, 928),
  _pixels('21:9', 1584, 672),
];
AiImageOutputSizeTable _geminiTiers(List<AiImageOutputSize> base) =>
    AiImageOutputSizeTable(
      [
        for (final entry in base)
          for (final scale in [1, 2, 4])
            AiImageOutputSize(
              entry.ratio,
              '${scale}K',
              entry.width * scale,
              entry.height * scale,
            ),
      ],
      sizeTiers: const ['1K', '2K', '4K'],
      examplesOnly: true,
    );
final _geminiPro = _geminiTiers(_gemini1k);
final _geminiWide = _geminiTiers([
  ..._gemini1k,
  _pixels('1:4', 512, 2048),
  _pixels('4:1', 2048, 512),
  _pixels('1:8', 384, 3072),
  _pixels('8:1', 3072, 384),
]);

final _seedream1k = _common(1024, (832, 1248), (864, 1152), (720, 1280));
final _seedream2k = _common(2048, (1664, 2496), (1728, 2304), (1600, 2848));
final _seedream3k = _common(3072, (2496, 3744), (2592, 3456), (2304, 4096));
final _seedream4k = _common(4096, (3328, 4992), (3520, 4704), (3040, 5504));
final _seedream4 = AiImageOutputSizeTable([
  ..._seedream1k,
  ..._seedream2k,
  ..._seedream4k,
], examplesOnly: true);
final _seedream45 = AiImageOutputSizeTable([
  ..._seedream2k,
  ..._seedream4k,
], examplesOnly: true);
final _seedream5Lite = AiImageOutputSizeTable([
  ..._seedream2k,
  ..._seedream3k,
  ..._seedream4k,
], examplesOnly: true);
final _seedream5 = AiImageOutputSizeTable([
  ..._common(1024, (832, 1248), (864, 1152), (800, 1424)),
  ..._common(1536, (1248, 1872), (1344, 1792), (1152, 2048)),
  ..._common(2048, (1664, 2496), (1776, 2368), (1584, 2816)),
], examplesOnly: true);

AiImageOutputSizeTable aiImageOutputSizes({
  required String baseUrl,
  required String model,
  AiImageProtocol protocol = AiImageProtocol.auto,
}) {
  final api = resolveAiImageProtocol(baseUrl, protocol);
  final id = model.trim().split('/').last;
  switch (api) {
    case AiImageProtocol.gemini:
      if (id.startsWith('gemini-2.5-flash-image')) return _gemini25;
      if (id.startsWith('gemini-3-pro-image') ||
          id == 'nano-banana-pro-preview') {
        return _geminiPro;
      }
      if (id.startsWith('gemini-3.1-flash-image') ||
          id.startsWith('gemini-nano-banana-2.1')) {
        return _geminiWide;
      }
      return _defaultSizes;
    case AiImageProtocol.agnes:
      if (id == 'agnes-image-2.0-flash') return _agnesPixel;
      if (id == 'agnes-image-2.1-flash' || id == 'agnes-image-2.5-flash') {
        return _agnesTiered;
      }
      return _defaultSizes;
    case AiImageProtocol.ark:
      if (id.startsWith('ep-')) return _defaultSizes;
      final version = id.replaceFirst(RegExp(r'^(doubao-|dola-)'), '');
      if (version.startsWith('seedream-4-0')) return _seedream4;
      if (version.startsWith('seedream-4-5')) return _seedream45;
      if (version.startsWith('seedream-5-0-pro') ||
          version.startsWith('seedream-5-0-flash') ||
          version.startsWith('seedream-5-5')) {
        return _seedream5;
      }
      if (version.startsWith('seedream-5-0')) return _seedream5Lite;
      return _defaultSizes;
    case AiImageProtocol.openAi:
    case AiImageProtocol.auto:
      if (RegExp(
        r'^gpt-image-2(?:\.\d+(?:-[a-z][a-z0-9-]*)?)?(?:-\d{4}-\d{2}-\d{2})?$',
      ).hasMatch(id)) {
        return _openAiImage2;
      }
      if (id.startsWith('gpt-image-') ||
          Uri.tryParse(baseUrl)?.host.toLowerCase() == 'api.openai.com') {
        return _openAiStandard;
      }
      return _defaultSizes;
  }
}
