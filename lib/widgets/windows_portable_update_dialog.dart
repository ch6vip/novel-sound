import 'package:material_ui/material_ui.dart';

import '../services/app_build_info.dart';
import '../services/windows_portable_update.dart';
import '../services/windows_update_check.dart';

enum _Phase {
  checking,
  manual,
  available,
  downloading,
  verifying,
  restarting,
  failed,
}

/// All Windows builds share the existing channel and release-page checks.
/// Portable installs get an extra confirmation only after launcher verification.
class WindowsUpdateDialog extends StatefulWidget {
  const WindowsUpdateDialog({super.key, required this.check, this.portable});

  final WindowsUpdateCheck check;
  final WindowsPortableUpdate? portable;

  @override
  State<WindowsUpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<WindowsUpdateDialog> {
  late final bool recovered = widget.portable?.recovered == true;
  _Phase phase = _Phase.checking;
  WindowsUpdateResult? result;
  double progress = 0;
  int bytes = 0;
  String error = '';
  bool cancelling = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  void _failed(Object reason) {
    if (!mounted) return;
    final failure = reason is UpdateFailure
        ? reason
        : const UpdateFailure('IO');
    setState(() {
      phase = failure.code == 'VERIFY' ? _Phase.manual : _Phase.failed;
      error = failure.message;
    });
  }

  Future<void> _check() async {
    try {
      final portable = widget.portable;
      if (portable == null) {
        final manual = await widget.check.check();
        if (!mounted) return;
        setState(() {
          result = manual;
          phase = _Phase.manual;
        });
        return;
      }
      final plan = await widget.check.checkPortable();
      if (!mounted) return;
      final candidate = plan.candidate;
      if (plan.result.status != UpdateStatus.available || candidate == null) {
        setState(() {
          result = plan.result;
          phase = _Phase.manual;
        });
        return;
      }
      setState(() => result = plan.result);
      await portable.check(candidate);
      if (!mounted) return;
      setState(() {
        bytes = candidate.bytes;
        phase = _Phase.available;
      });
    } catch (e) {
      _failed(e);
    }
  }

  void _retry() {
    if (phase != _Phase.failed) return;
    setState(() {
      result = null;
      phase = _Phase.checking;
      cancelling = false;
      error = '';
    });
    _check();
  }

  Future<void> _install() async {
    if (phase != _Phase.available) return;
    final portable = widget.portable!;
    setState(() {
      phase = _Phase.downloading;
      progress = 0;
    });
    try {
      await portable.stage((value) {
        if (!mounted) return;
        setState(() {
          if (value == null) {
            phase = _Phase.verifying;
          } else {
            progress = value;
          }
        });
      });
      if (!mounted) return;
      if (cancelling) throw const UpdateFailure('CANCELLED');
      setState(() => phase = _Phase.restarting);
      await portable.restart();
    } catch (e) {
      _failed(e);
    }
  }

  @override
  void dispose() {
    if (phase == _Phase.downloading ||
        phase == _Phase.checking ||
        phase == _Phase.verifying) {
      widget.portable?.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final update = widget.check;
    final channel = AppBuildInfo.channelLabelFor(update.channel);
    final checking = phase == _Phase.checking;
    final transferring =
        phase == _Phase.downloading || phase == _Phase.verifying;
    final busy = transferring || phase == _Phase.restarting;
    final message = switch (result?.status) {
      UpdateStatus.available => '发现新的 Windows $channel',
      UpdateStatus.current => '已是当前 Windows $channel',
      UpdateStatus.behind => '官方$channel比当前版本早，建议保留当前版本。',
      UpdateStatus.unverified => '无法确认 Windows 构建的更新顺序，请查看发布说明。',
      UpdateStatus.unsupported => '无法确认此构建的官方更新频道，可手动查看发布页。',
      UpdateStatus.rateLimited => 'GitHub 请求受限，请稍后重试。',
      UpdateStatus.unavailable => '暂时无法获取发布信息，请检查网络后重试。',
      null => checking ? '正在检查 Windows $channel…' : '暂时无法获取发布信息。',
    };
    final detail = switch (phase) {
      _Phase.checking => result != null ? '正在验证更新清单…' : '',
      _Phase.available =>
        '将下载 ${(bytes / 1048576).toStringAsFixed(1)} MB 的官方便携包。校验通过后，将保存阅读进度、退出并重启。',
      _Phase.downloading =>
        cancelling ? '正在取消…' : '正在下载  ${(progress * 100).floor()}%',
      _Phase.verifying => cancelling ? '正在取消…' : '正在验证签名、解压并检查程序文件…',
      _Phase.restarting => '正在保存数据并重启…',
      _Phase.failed => error,
      _Phase.manual when error.isNotEmpty => error,
      _Phase.manual
          when widget.portable != null &&
              result?.status == UpdateStatus.available =>
        '本次发布缺少可验证的便携版更新信息，请查看发布页。',
      _Phase.manual => '',
    };
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        title: const Text('检查更新'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (recovered) ...[
              const Text('上次更新未完成，已恢复到可用版本。'),
              const SizedBox(height: 12),
            ],
            Text(message),
            if (result?.target case final target?) ...[
              const SizedBox(height: 12),
              Text(
                '当前  ${AppBuildInfo.formatLabel(channel: update.channel, revision: update.revision, version: update.version)}',
              ),
              Text('发布  $target'),
            ],
            if (detail.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(detail),
            ],
            if (busy || checking) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: phase == _Phase.downloading ? progress : null,
              ),
            ],
          ],
        ),
        actions: [
          if (!busy)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          if (!busy && !checking)
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('查看发布页'),
            ),
          if (phase == _Phase.failed)
            TextButton(onPressed: _retry, child: const Text('重试')),
          if (transferring)
            TextButton(
              onPressed: cancelling
                  ? null
                  : () {
                      setState(() => cancelling = true);
                      widget.portable!.cancel();
                    },
              child: const Text('取消更新'),
            ),
          if (phase == _Phase.available)
            FilledButton(onPressed: _install, child: const Text('更新并重启')),
        ],
      ),
    );
  }
}
