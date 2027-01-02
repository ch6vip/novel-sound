import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ai_reading/ai_client.dart' show AiNetworkException;
import 'ai_reading/ai_request_foreground.dart';
import 'native_narration.dart';
import 'read_aloud_plan_storyboard.dart';
import 'read_aloud_storyboard.dart';

typedef LiveChapterBuilder =
    Future<Map<String, dynamic>> Function(
      int chapter,
      Map<String, dynamic> saved,
      String previousTail,
      bool Function() current,
    );

/// The native queue requests only the chapter about to play or its immediate
/// successor. No AI settings or grants are serialized with the queue.
class ReadAloudLiveBoards {
  ReadAloudLiveBoards({
    required this.owner,
    required this.plan,
    required this.count,
    required this.approval,
    required this.build,
    required this.cancelCasting,
  });

  final String owner;
  final Directory plan;
  final int count;
  final ReadAloudPlanStoryboard approval;
  final LiveChapterBuilder build;
  final void Function() cancelCasting;
  int _last = 0;
  int? _active;
  bool _closed = false;
  bool _stopping = false;
  AiRequestLease? _lease;

  // Android cannot start a data-sync service after the activity has gone
  // into the background. Hold the book's ordinary batch lease while the
  // approved queue is active. Individual calls still reserve their budget.
  Future<void> attach(String bookId) async {
    final lease = await AiRequestForeground.acquire(
      title: '朗读分镜',
      bookId: bookId,
      batch: true,
    );
    if (_closed) {
      await lease.release();
      return;
    }
    _lease = lease;
    lease.update('已开启按播放进度生成分镜');
    unawaited(
      lease.abortTrigger?.then((_) {
        if (!_closed) {
          approval.cancel();
          cancelCasting();
        }
      }),
    );
  }

  void sync(Map<String, dynamic> state) {
    if (_closed) return;
    if (state['boardComplete'] == true || state['ended'] == true) {
      close();
      return;
    }
    if (approval.cancelled && state['owner'] == owner) {
      if (!_stopping) unawaited(_stopDeferred());
      return;
    }
    final index = state['boardChapter'];
    final token = state['boardToken'];
    final chapter = state['chapter'];
    if (state['owner'] != owner ||
        state['wantPlay'] != true ||
        token is! int ||
        index is! int ||
        chapter is! int ||
        index < 0 ||
        index >= count ||
        (index != chapter && index != chapter + 1)) {
      interrupt();
      return;
    }
    if (token <= _last) return;
    interrupt();
    _active = _last = token;
    _lease?.update('正在生成第 ${index + 1} 章分镜');
    unawaited(_handle(index, token));
  }

  Future<void> _stopDeferred() async {
    _stopping = true;
    interrupt();
    try {
      await NativeNarration.command(owner, 'boardStop');
      close();
    } on Exception {
      // Retry on the next matching service snapshot after a channel detach.
    } finally {
      _stopping = false;
    }
  }

  void interrupt() {
    if (_active == null) return;
    _active = null;
    approval.interrupt();
    cancelCasting();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    interrupt();
    approval.dispose();
    final lease = _lease;
    _lease = null;
    if (lease != null) {
      lease.finish('本次后台分镜已结束');
      unawaited(lease.release());
    }
  }

  Future<Map<String, dynamic>> _read(int index) async {
    final file = File('${plan.path}/$index.json');
    if (await file.length() > 8 * 1024 * 1024) throw const FormatException();
    return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  }

  Future<void> _handle(int index, int token) async {
    bool current() => !_closed && _active == token;
    final file = File('${plan.path}/$index.$token.board');
    var action = 'boardFallback';
    try {
      try {
        final saved = await _read(index);
        if (saved['needsStoryboard'] != true) throw const FormatException();
        var previous = '';
        if (index > 0) {
          final prior = await _read(index - 1);
          final text = prior['text'] as String;
          previous = StoryboardSource.previousTail(
            text.substring(prior['titleEnd'] as int? ?? 0).split('\n'),
          );
        }
        if (!current()) return;
        final data = await build(index, saved, previous, current);
        if (!current()) return;
        final bytes = utf8.encode(jsonEncode(data));
        if (bytes.length > 8 * 1024 * 1024) throw const FormatException();
        await file.writeAsBytes(bytes, flush: true);
        action = 'boardReady';
      } on AiNetworkException catch (error) {
        if (error.code == 'WINDOW_CONSENT_REQUIRED') action = 'boardWindows';
      } catch (_) {
        // A model or file failure must never disable the exported fallback.
        action = 'boardFallback';
      }
      if (current()) {
        await NativeNarration.command(
          owner,
          action,
          chapter: index,
          clip: token,
        );
      }
    } on Exception {
      // The service has its own timeout if the platform channel goes away.
    } finally {
      if (current()) {
        _active = null;
        _lease?.update('等待下一章');
      }
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // The service atomically renames accepted plans and removes retired plans.
      }
    }
  }
}
