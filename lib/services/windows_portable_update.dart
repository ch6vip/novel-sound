import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'desktop_platform.dart';
import 'windows_portable_profile.dart';
import 'windows_update_check.dart';

/// The fixed launcher verifies the active slot and signed feed. Only the exact
/// target it accepted during this check can be staged after user confirmation.
class WindowsPortableUpdate {
  WindowsPortableUpdate({this.startHelper = _startHelper});

  static bool get enabled =>
      WindowsPortableProfile.enabled &&
      Platform.isWindows &&
      Platform.environment.containsKey('FQ_PORTABLE_ROOT');

  static String get _root => WindowsPortableProfile.current.root;

  static Future<Process> _startHelper(List<String> arguments) => Process.start(
    p.join(_root, 'fqapp.exe'),
    arguments,
    workingDirectory: _root,
  );

  final Future<Process> Function(List<String>) startHelper;

  bool get recovered =>
      File(p.join(_root, 'state', 'rollback.txt')).existsSync();

  Process? _helper;
  WindowsPortableCandidate? _checked;
  bool _busy = false;
  bool _cancelled = false;
  String? _prepared;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _checked = null;
    _helper?.stdin.writeln('cancel');
  }

  Future<void> check(WindowsPortableCandidate candidate) async {
    if (_busy) throw const UpdateFailure('BUSY');
    _prepared = null;
    _checked = null;
    await _run(candidate, null);
    if (_cancelled) throw const UpdateFailure('CANCELLED');
    _checked = candidate;
  }

  Future<void> stage(void Function(double? progress) onProgress) async {
    if (_busy) throw const UpdateFailure('BUSY');
    final candidate = _checked;
    if (candidate == null) throw const UpdateFailure('VERIFY');
    _checked = null;
    await _run(candidate, onProgress);
    if (_cancelled) throw const UpdateFailure('CANCELLED');
    _prepared = candidate.manifestDigest;
  }

  Future<void> _run(
    WindowsPortableCandidate candidate,
    void Function(double?)? progress,
  ) async {
    _busy = true;
    _cancelled = false;
    try {
      final process = await startHelper([
        progress == null ? '--check' : '--stage',
        candidate.channel,
        candidate.source,
        candidate.revision,
        candidate.version,
        candidate.windowsDigest,
        candidate.zipDigest,
        '${candidate.bytes}',
        candidate.manifestDigest,
      ]);
      _helper = process;
      process.stdin.done.ignore();
      final errors = process.stderr.drain<void>();
      if (_cancelled) process.stdin.writeln('cancel');
      var available = false;
      var verifying = false;
      var transferred = 0;
      var staged = false;
      String? failure;
      await for (final line
          in process.stdout
              .transform(const Utf8Decoder(allowMalformed: true))
              .transform(const LineSplitter())) {
        switch (line.split(' ')) {
          case ['AVAILABLE', final length] when !available:
            available = int.tryParse(length) == candidate.bytes;
            if (!available) failure = 'VERIFY';
          case ['RESUMED', final start, final length]
              when progress != null &&
                  available &&
                  !verifying &&
                  transferred == 0:
            final offset = int.tryParse(start);
            if (offset == null ||
                offset <= 0 ||
                offset >= candidate.bytes ||
                int.tryParse(length) != candidate.bytes) {
              failure = 'VERIFY';
            } else {
              transferred = offset;
              progress(offset / candidate.bytes);
            }
          case ['PROGRESS', final done, final length]
              when progress != null && available && !verifying:
            final bytes = int.tryParse(done);
            if (bytes != null &&
                bytes >= transferred &&
                bytes <= candidate.bytes &&
                int.tryParse(length) == candidate.bytes) {
              transferred = bytes;
              progress(bytes / candidate.bytes);
            } else {
              failure = 'VERIFY';
            }
          case ['VERIFY'] when progress != null && available && !verifying:
            verifying = true;
            progress(null);
          case ['STAGED'] when verifying && !staged:
            staged = true;
          case ['ERROR', final reason]:
            failure = reason;
          default:
            failure = 'VERIFY';
        }
      }
      final code = await process.exitCode;
      await errors;
      if (_cancelled || code == 20) throw const UpdateFailure('CANCELLED');
      if (failure != null) throw UpdateFailure(failure);
      if (code != 0 || !available || (progress != null && !staged)) {
        throw const UpdateFailure('VERIFY');
      }
    } finally {
      _helper?.stdin.close().ignore();
      _helper = null;
      _busy = false;
    }
  }

  Future<void> restart() async {
    final digest = _prepared;
    final desktop = DesktopPlatform.instance;
    final flush = desktop.beforeClose;
    if (digest == null || _cancelled || flush == null) {
      throw const UpdateFailure('VERIFY');
    }
    _prepared = null;
    desktop.beforeClose = await WindowsPortableProfile.current.prepareRestart(
      digest,
      flush,
    );
    desktop.onWindowClose();
  }
}

class UpdateFailure implements Exception {
  const UpdateFailure(this.code);
  final String code;

  String get message => switch (code) {
    'NETWORK' => '无法获取更新文件，请检查网络后重试。',
    'ACCESS' => '没有写入权限，请将便携版放在可写目录。',
    'BUSY' => '另一次更新正在进行，请稍后重试。',
    'VERIFY' => '签名、文件或兼容性校验未通过，已停止更新。',
    'CANCELLED' => '已取消更新，当前版本可继续使用。',
    _ => '无法读写更新文件，请检查文件占用、剩余空间及便携版是否完整。',
  };
}
