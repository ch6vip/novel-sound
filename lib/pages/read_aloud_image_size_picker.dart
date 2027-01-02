import 'package:material_ui/material_ui.dart';

import '../services/ai_image_generation.dart';
import '../services/ai_image_output_sizes.dart';

class ReadAloudImageSizePicker extends StatefulWidget {
  const ReadAloudImageSizePicker({
    super.key,
    required this.controller,
    required this.baseUrl,
    required this.model,
    required this.protocol,
  });

  final TextEditingController controller;
  final String baseUrl, model;
  final AiImageProtocol protocol;

  @override
  State<ReadAloudImageSizePicker> createState() =>
      _ReadAloudImageSizePickerState();
}

class _ReadAloudImageSizePickerState extends State<ReadAloudImageSizePicker> {
  bool _manual = false;

  void _select(AiImageOutputSize? size) {
    final text = size == null ? '' : size.selectionKey;
    widget.controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    setState(() => _manual = false);
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: widget.controller,
        builder: (context, value, _) {
          final table = aiImageOutputSizes(
            baseUrl: widget.baseUrl,
            model: widget.model,
            protocol: widget.protocol,
          );
          final current = table.matching(value.text);
          final automatic =
              value.text.trim().isEmpty ||
              {'auto', 'auto/auto'}.contains(value.text.trim());
          final ratio = _manual
              ? 'manual'
              : automatic
              ? 'auto'
              : current?.ratio ?? 'manual';
          final dimensions = table.entries
              .where((entry) => entry.ratio == ratio)
              .toList(growable: false);
          final api = resolveAiImageProtocol(widget.baseUrl, widget.protocol);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                key: const ValueKey('read-aloud-portrait-size-ratio'),
                initialValue: ratio,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '图片比例'),
                items: [
                  const DropdownMenuItem(value: 'auto', child: Text('跟随模型')),
                  const DropdownMenuItem(
                    value: 'manual',
                    child: Text('手工尺寸（保留原值）'),
                  ),
                  for (final ratio in table.ratios)
                    DropdownMenuItem(value: ratio, child: Text(ratio)),
                ],
                onChanged: (ratio) {
                  if (ratio == null) return;
                  if (ratio == 'auto') return _select(null);
                  if (ratio == 'manual') {
                    setState(() => _manual = true);
                    return;
                  }
                  final choices = table.entries.where(
                    (entry) => entry.ratio == ratio,
                  );
                  _select(
                    choices
                            .where((entry) => entry.size == current?.size)
                            .firstOrNull ??
                        choices.first,
                  );
                },
              ),
              if (dimensions.isNotEmpty && ratio != 'auto') ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: const ValueKey('read-aloud-portrait-size-resolution'),
                  initialValue: current?.selectionKey,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: table.sizeTiers.isEmpty ? '输出尺寸' : '分辨率档位',
                  ),
                  items: [
                    for (final entry in dimensions)
                      DropdownMenuItem(
                        value: entry.selectionKey,
                        child: Text(
                          table.sizeTiers.isEmpty
                              ? entry.dimensions
                              : '${entry.size} · ${entry.dimensions}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (key) {
                    final selected = table.matching(key ?? '');
                    if (selected != null) _select(selected);
                  },
                ),
                if (table.examplesOnly)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text(
                      '标示尺寸为 NG 提供的示例，以模型实际返回的像素为准。',
                      key: ValueKey('read-aloud-portrait-size-examples'),
                    ),
                  ),
              ],
              if (table.ratios.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text('此模型没有已知尺寸预设。可跟随模型，或保留服务商支持的手工尺寸。'),
                ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('read-aloud-portrait-size'),
                controller: widget.controller,
                maxLength: 64,
                decoration: const InputDecoration(
                  labelText: '本书立绘尺寸（可手工填写）',
                  hintText: '例如 3:4/4K 或 2592x3456，留空跟随模型',
                  helperText:
                      '选择预设会填入实际请求尺寸。切换模型不会覆盖原值。按书保存，完整像素保留，预览长边最多 2048。',
                  helperMaxLines: 5,
                ),
                onChanged: (_) => setState(() => _manual = true),
              ),
              if (!aiImageSupportsReference(api, widget.model))
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    '当前模型不支持参考图。生成前请明确取消参考图或切换模型。',
                    key: ValueKey('read-aloud-portrait-reference-unsupported'),
                  ),
                ),
            ],
          );
        },
      );
}
