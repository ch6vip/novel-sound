import 'package:material_ui/material_ui.dart';

import '../services/reader_ai_features.dart' show PortraitDestination;
import 'read_aloud_surface.dart';

class ReadAloudNativeBackgroundSelection {
  const ReadAloudNativeBackgroundSelection({this.castDestination});

  final PortraitDestination? castDestination;
}

/// The optional selection belongs only to this invocation. Dismissing the
/// dialog never grants permission to send a casting request.
Future<ReadAloudNativeBackgroundSelection?>
showReadAloudNativeBackgroundConfirmation(
  BuildContext context, {
  required int chapterCount,
  PortraitDestination? castDestination,
}) {
  var cast = false;
  return showDialog<ReadAloudNativeBackgroundSelection>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, update) => ReadAloudDialog(
        title: const Text('启用独立后台朗读？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '将暂停当前朗读并读取全书文本，在线书籍可能消耗流量。支持的音源可边合成边播放。\n\n'
              '默认使用已保存的角色音色。背景音乐与音效暂停，切回普通朗读后可继续使用。',
            ),
            if (castDestination case final destination?) ...[
              const SizedBox(height: 16),
              const Divider(),
              const SizedBox(height: 8),
              Text(
                '服务商 ${destination.providerId}\n'
                '模型 ${destination.modelId}\n'
                '服务地址 ${destination.baseUrl}',
                key: const ValueKey('read-aloud-native-cast-destination'),
              ),
              const SizedBox(height: 12),
              Text(
                '本次最多处理 $chapterCount 章，每章最多请求一次。'
                '会发送角色资料、少量短对白和候选音色，可能按章收费，请先检查预算。\n\n'
                '仅补齐未绑定的音色，已有绑定保持不变。'
                '取消准备会保留已经保存的选音结果。',
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                key: const ValueKey('read-aloud-native-cast-once'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('仅本次为全书补齐缺失音色'),
                value: cast,
                onChanged: (value) => update(() => cast = value == true),
              ),
            ] else ...[
              const SizedBox(height: 12),
              const Text('此次准备不会请求 AI 选音。'),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey('read-aloud-native-confirm'),
            onPressed: () => Navigator.pop(
              dialog,
              ReadAloudNativeBackgroundSelection(
                castDestination: cast ? castDestination : null,
              ),
            ),
            child: Text(cast ? '准备并单次选音' : '准备全书'),
          ),
        ],
      ),
    ),
  );
}
