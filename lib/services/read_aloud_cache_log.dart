import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

enum ReadAloudTaskStage {
  queued('等待音频名额'),
  preparingChapter('正在准备章节'),
  synthesizing('正在合成音频'),
  cacheHit('复用缓存音频'),
  ready('音频已就绪'),
  chapterReady('章节已就绪'),
  cancelled('已取消'),
  failed('准备失败'),
  cacheCleared('本书缓存已清理');

  const ReadAloudTaskStage(this.label);
  final String label;
  bool get terminal => switch (this) {
    ready || chapterReady || cancelled || failed || cacheCleared => true,
    _ => false,
  };
}

class ReadAloudTaskEvent {
  const ReadAloudTaskEvent({
    required this.id,
    required this.bookKey,
    required this.chapter,
    required this.prefetch,
    required this.stage,
    required this.time,
    required this.elapsedMs,
  });
  final int id;
  final String bookKey;
  final int chapter;
  final bool prefetch;
  final ReadAloudTaskStage stage;
  final DateTime time;
  final int elapsedMs;
}

/// Bounded in-memory task history, as in Legado NG. The API accepts no text,
/// request parameters or raw exceptions, so they cannot enter the log.
class ReadAloudTaskLog extends ChangeNotifier {
  ReadAloudTaskLog({this.capacity = 100}) {
    RangeError.checkValueInInterval(capacity, 1, 100, 'capacity');
  }
  static final instance = ReadAloudTaskLog();
  final int capacity;
  final _events = <ReadAloudTaskEvent>[];
  int _serial = 0;

  static String bookKey(String bookId) =>
      sha256.convert(utf8.encode(bookId)).toString();

  List<ReadAloudTaskEvent> forBook(String bookId) {
    final key = bookKey(bookId);
    return List.unmodifiable(_events.where((event) => event.bookKey == key));
  }

  void clear(String bookId) {
    final key = bookKey(bookId);
    _events.removeWhere((event) => event.bookKey == key);
    notifyListeners();
  }

  ReadAloudTaskHandle begin({
    required String bookId,
    required int chapter,
    bool prefetch = false,
    ReadAloudTaskStage stage = ReadAloudTaskStage.queued,
  }) {
    final handle = ReadAloudTaskHandle._(
      this,
      ++_serial,
      bookKey(bookId),
      chapter,
      prefetch,
    );
    handle.update(stage);
    return handle;
  }

  void _add(ReadAloudTaskHandle task, ReadAloudTaskStage stage) {
    _events.insert(
      0,
      ReadAloudTaskEvent(
        id: task.id,
        bookKey: task.bookKey,
        chapter: task.chapter,
        prefetch: task.prefetch,
        stage: stage,
        time: DateTime.now(),
        elapsedMs: task._elapsed.elapsedMilliseconds,
      ),
    );
    if (_events.length > capacity) {
      _events.removeRange(capacity, _events.length);
    }
    notifyListeners();
  }
}

class ReadAloudTaskHandle {
  ReadAloudTaskHandle._(
    this._owner,
    this.id,
    this.bookKey,
    this.chapter,
    this.prefetch,
  );
  final ReadAloudTaskLog _owner;
  final int id, chapter;
  final String bookKey;
  final bool prefetch;
  final _elapsed = Stopwatch()..start();
  bool _finished = false;
  void update(ReadAloudTaskStage stage) {
    if (_finished) return;
    _owner._add(this, stage);
    _finished = stage.terminal;
    if (_finished) _elapsed.stop();
  }
}
