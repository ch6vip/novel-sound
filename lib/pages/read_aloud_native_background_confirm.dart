import 'package:material_ui/material_ui.dart';

import '../services/reader_ai_features.dart' show PortraitDestination;
import 'read_aloud_surface.dart';

class ReadAloudNativeBackgroundSelection {
  const ReadAloudNativeBackgroundSelection({
    this.castDestination,
    this.storyboardDestination,
    this.storyboardOnDemand = false,
    this.resumeStoryboard = false,
  });

  final PortraitDestination? castDestination;
  final PortraitDestination? storyboardDestination;
  final bool storyboardOnDemand;
  final bool resumeStoryboard;
}

/// Optional selections belong only to this invocation. Dismissing the dialog
/// never grants permission to send storyboard or casting requests.
Future<ReadAloudNativeBackgroundSelection?>
showReadAloudNativeBackgroundConfirmation(
  BuildContext context, {
  required int chapterCount,
  PortraitDestination? castDestination,
  PortraitDestination? storyboardDestination,
}) {
  var cast = false;
  var storyboard = false;
  var onDemand = false;
  var resume = false;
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
              '默认使用已保存的角色音色。内置配乐、本地音乐和环境声随朗读播放。在线歌曲需切回普通朗读。',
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
            if (storyboardDestination case final destination?) ...[
              const SizedBox(height: 16),
              const Divider(),
              const SizedBox(height: 8),
              const Text('生成缺失分镜'),
              const SizedBox(height: 8),
              if (destination != castDestination)
                Text(
                  '服务商 ${destination.providerId}\n'
                  '模型 ${destination.modelId}\n'
                  '服务地址 ${destination.baseUrl}',
                  key: const ValueKey(
                    'read-aloud-native-storyboard-destination',
                  ),
                )
              else
                const Text('分镜与选音使用上方同一服务商及模型。'),
              const SizedBox(height: 12),
              Text(
                '本次最多检查 $chapterCount 章。仅为缺失分镜的章节发送正文、前章末尾、'
                '已有人物与声音阶段信息。普通章节含重试最多请求 2 次，逐次可能收费，请先检查预算。\n\n'
                '准备全书时，长章会逐章展示分段数和请求上限，再次确认后才发送。'
                '保留已有分镜和手动修改，成功结果立即缓存。'
                '取消准备或拒绝后续确认会中止本次准备，已成功缓存的分镜保留。',
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                key: const ValueKey('read-aloud-native-storyboard-once'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('仅本次为全书生成缺失分镜'),
                value: storyboard,
                onChanged: (value) => update(() {
                  storyboard = value == true;
                  if (!storyboard) onDemand = resume = false;
                }),
              ),
              if (storyboard)
                CheckboxListTile(
                  key: const ValueKey('read-aloud-native-board-live'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('改为播放时生成，预取下一章'),
                  subtitle: const Text(
                    '本次播放允许在后台发送当前章和下一章，包括熄屏期间。暂停会中止请求。'
                    '恢复播放会在已确认的次数内重试，已发送的请求可能收费。'
                    '长章在准备时确认分段数，播放时才发送。失败时沿用原配音。默认仅本次有效。',
                  ),
                  value: onDemand,
                  onChanged: (value) => update(() {
                    onDemand = value == true;
                    if (!onDemand) resume = false;
                  }),
                ),
              if (storyboard && onDemand)
                CheckboxListTile(
                  key: const ValueKey('read-aloud-native-board-resume'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('系统中断后，续播时继续分镜'),
                  subtitle: const Text(
                    '在本机保留此计划的分镜授权 24 小时。重新打开后，点播放才会继续发送，仍可能收费。'
                    '沿用原请求上限，不恢复 AI 选音。切回普通朗读或关闭本书 AI 即撤销。',
                  ),
                  value: resume,
                  onChanged: (value) => update(() => resume = value == true),
                ),
            ] else ...[
              const SizedBox(height: 12),
              const Text('此次准备不会生成缺失分镜。'),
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
                storyboardOnDemand: storyboard && onDemand,
                resumeStoryboard: storyboard && onDemand && resume,
                storyboardDestination: storyboard
                    ? storyboardDestination
                    : null,
              ),
            ),
            child: Text(
              onDemand
                  ? '按播放进度生成'
                  : storyboard
                  ? cast
                        ? '准备并生成分镜及选音'
                        : '准备并生成分镜'
                  : cast
                  ? '准备并单次选音'
                  : '准备全书',
            ),
          ),
        ],
      ),
    ),
  );
}

/// Each long chapter needs its own confirmation before any of its requests.
/// Back, barrier dismissal and a retired caller all decline the request.
Future<bool> showReadAloudNativeStoryboardWindowsConfirmation(
  BuildContext context, {
  required String chapterTitle,
  required int requests,
  required int maximumRequests,
  bool Function()? current,
}) async {
  if (!context.mounted || current?.call() == false) return false;
  final accepted = await showDialog<bool>(
    context: context,
    builder: (dialog) => ReadAloudDialog(
      title: const Text('确认长章节分镜请求？'),
      content: Text(
        '章节 $chapterTitle\n\n'
        '本章将分成 $requests 段依次发送，含重试最多 $maximumRequests 次。'
        '每次会发送对应正文、前章末尾、人物与声音阶段信息，逐次可能收费。\n\n'
        '仅生成缺失分镜，已有分镜和手动修改保持不变。'
        '成功结果会缓存。取消或关闭此确认会中止本次准备，已成功缓存的分镜保留。',
      ),
      actions: [
        TextButton(
          key: const ValueKey('read-aloud-native-storyboard-windows-cancel'),
          onPressed: () => Navigator.pop(dialog, false),
          child: const Text('取消准备'),
        ),
        TextButton(
          key: const ValueKey('read-aloud-native-storyboard-windows-confirm'),
          onPressed: () => Navigator.pop(dialog, true),
          child: const Text('仅确认本章并继续'),
        ),
      ],
    ),
  );
  return accepted == true && context.mounted && current?.call() != false;
}
