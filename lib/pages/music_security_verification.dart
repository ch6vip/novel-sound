import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/music/music_models.dart';
import '../services/music/music_phone_protocol.dart';
import '../widgets/home/home_design.dart';
import 'read_aloud_surface.dart';

/// Opens only the provider's official human-verification page. Closing this
/// view says nothing about its result. The caller must request a new SMS code
/// through the user's existing login session after an explicit user action.
Future<void> showMusicSecurityVerification(
  BuildContext context,
  String url,
) async {
  final checked = MusicPhoneProtocol.safeSecurityUrl(url, MusicPlatform.qq);
  if (checked.isEmpty) throw const FormatException('安全验证地址无效');
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      await const MethodChannel(
        'fqapp/music_security_verification',
      ).invokeMethod<void>('show', {
        'url': checked,
        'dark': Theme.of(context).brightness == Brightness.dark,
        'eink': HomePalette.of(context).eink,
      });
      return;
    } on MissingPluginException {
      // Older installations can still continue in the system browser.
    } on PlatformException catch (error) {
      if (error.code == 'CANCELLED') return;
      if (error.code == 'BUSY') {
        if (!context.mounted) return;
        await showDialog<void>(
          context: context,
          builder: (dialog) => ReadAloudDialog(
            title: const Text('安全验证页已打开'),
            content: const Text('请先关闭正在打开的验证页，再重试。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('关闭'),
              ),
            ],
          ),
        );
        return;
      }
    }
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _MusicSecurityBrowserFallback(url: checked),
  );
}

class _MusicSecurityBrowserFallback extends StatefulWidget {
  const _MusicSecurityBrowserFallback({required this.url});
  final String url;

  @override
  State<_MusicSecurityBrowserFallback> createState() =>
      _MusicSecurityBrowserFallbackState();
}

class _MusicSecurityBrowserFallbackState
    extends State<_MusicSecurityBrowserFallback> {
  bool _opening = false;
  String? _error;

  Future<void> _open() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _error = null;
    });
    try {
      final checked = MusicPhoneProtocol.safeSecurityUrl(
        widget.url,
        MusicPlatform.qq,
      );
      if (checked.isEmpty ||
          !await launchUrl(
            Uri.parse(checked),
            mode: LaunchMode.externalApplication,
          )) {
        throw StateError('browser unavailable');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = '系统浏览器无法打开，请关闭后重试或切换登录方式。');
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) => ReadAloudDialog(
    title: const Text('QQ 音乐安全验证'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('当前环境无法打开应用内验证页，可在系统浏览器中继续。'),
        const SizedBox(height: 12),
        Text('官方页面 · ${Uri.parse(widget.url).host}'),
        const SizedBox(height: 12),
        const Text('请自行完成官方验证。返回后关闭此页，再主动重新获取验证码。应用不会读取验证答案或自动判定验证成功。'),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    ),
    actions: [
      TextButton(
        key: const ValueKey('music-security-close'),
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      TextButton(
        key: const ValueKey('music-security-system-browser'),
        onPressed: _opening ? null : _open,
        child: Text(_opening ? '正在打开…' : '在系统浏览器继续'),
      ),
    ],
  );
}
