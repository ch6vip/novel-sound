import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/reader_video_match.dart';
import 'package:fqapp/services/book_adaptations.dart';

const _book = '7491705400958405694';
const _live = '7599595550698114073';
const _comic = '7662772548861430846';

Map<String, dynamic> _candidate(String id, {int type = 1, Object? disabled}) =>
    {'series_id': id, 'content_type': type, 'disable_play': ?disabled};

Map<String, dynamic> _related(
  List<Map<String, dynamic>> candidates, {
  List<Map<String, dynamic>> later = const [],
}) => {
  'code': 0,
  'data': {
    'cell_data': [
      {'show_type': 376, 'video_data': candidates},
      ...later,
    ],
  },
};

Map<String, dynamic> _series(
  String id, {
  String book = _book,
  int type = 1,
  String title = '剧集',
  int count = 80,
  String cover = 'https://example.test/cover.jpg',
  Object? disabled,
}) => {
  'code': 0,
  'data': {
    'video_data': {
      'series_id': id,
      'series_id_str': id,
      'series_title': title,
      'content_type': type,
      'episode_cnt': count,
      'series_cover': cover,
      'disable_play': ?disabled,
    },
    'video_relate_book': {
      'book_info': {'book_id': book, 'book_name': '原著'},
    },
  },
};

void main() {
  test('补核关联列表遗漏的默认剧，保留同章每个版本的首集', () async {
    const defaultId = '7591404123484867609';
    final match = ReaderVideoMatch.fromPayload({
      'data': {
        'match_video_id': defaultId,
        'NovelToVideoMap': {
          '10': [
            {'series_id': _comic, 'video_id': '701'},
            {'series_id': _comic, 'video_id': '702'},
            {'series_id': _live, 'video_id': '101'},
          ],
        },
      },
    });
    final requests = <String>[];
    final service = BookAdaptationsService(
      loadRelated: (_) async => _related([_candidate(_comic, type: 1004)]),
      loadMatch: (_) async => match,
      loadSeries: (id) async {
        requests.add(id);
        return _series(id, type: id == _comic ? 1004 : 1);
      },
    );
    final result = await service.load(_book);
    expect(requests, [_comic, defaultId, _live]);
    expect(result.items.map((item) => item.id), requests);
    expect(match.chapters['10']!.seriesId, _comic);
    expect(match.chapterFor('10', _comic)!.videoId, '701');
    expect(match.chapterFor('10', _live)!.videoId, '101');
    expect(match.chapterFor('10', defaultId), isNull);
  });

  test('公共接口样本可核对同一原著的真人剧和漫剧', () async {
    // Read through the packaged core on 2027-01-02. Only public work IDs,
    // titles, types and episode counts are retained. Covers are fictional.
    final details = {
      _live: _series(_live, title: '黄毛穿书，学霸也是霸', count: 60),
      _comic: _series(
        _comic,
        title: '学霸穿书学渣，我靠满分颠覆人生第一季',
        type: 1004,
        count: 80,
      ),
    };
    // The real detail carries both an exact int64 and a string series ID.
    ((details[_live]!['data'] as Map)['video_data'] as Map)['series_id'] =
        int.parse(_live);
    final service = BookAdaptationsService(
      loadRelated: (_) async =>
          _related([_candidate(_live), _candidate(_comic, type: 1004)]),
      loadSeries: (id) async => details[id]!,
    );
    final result = await service.load(_book);
    expect(result.items.map((item) => item.id), [_live, _comic]);
    expect(result.items.map((item) => item.kind), ['video', 'manju']);
    expect(result.items.map((item) => item.episodeCount), [60, 80]);
    expect(result.failedCount, 0);
    expect(result.truncated, isFalse);
    expect(() => result.items.clear(), throwsUnsupportedError);
  });

  test('相似书名或关联列表本身不能证明原著一致', () async {
    final service = BookAdaptationsService(
      loadRelated: (_) async => _related([_candidate(_live)]),
      loadSeries: (id) async => _series(id, book: _book),
    );
    // This different book actually returned the same candidate group in the
    // live probe. Its ID must never inherit the verified original's versions.
    expect((await service.load('7521039556003499070')).items, isEmpty);
  });

  test('仅检查首个 376 关联区块，后续推荐不发详情请求', () async {
    final requests = <String>[];
    final service = BookAdaptationsService(
      loadRelated: (_) async => _related(
        [_candidate(_live), _candidate(_live)],
        later: [
          {
            'show_type': 376,
            'video_data': [_candidate(_comic, type: 1004)],
          },
        ],
      ),
      loadSeries: (id) async {
        requests.add(id);
        return _series(id);
      },
    );
    expect((await service.load(_book)).items.single.id, _live);
    expect(requests, [_live]);
  });

  test('首区块不是关联作品时不将推荐结果当成改编', () async {
    var requests = 0;
    final service = BookAdaptationsService(
      loadRelated: (_) async => {
        'code': 0,
        'data': {
          'cell_data': [
            {
              'show_type': 385,
              'video_data': [_candidate(_live)],
            },
            {
              'show_type': 376,
              'video_data': [_candidate(_comic, type: 1004)],
            },
          ],
        },
      },
      loadSeries: (id) async {
        requests++;
        return _series(id);
      },
    );
    expect((await service.load(_book)).items, isEmpty);
    expect(requests, 0);
  });

  test('详情必须有当前剧集及直接原著关联，不用嵌套记录兜底', () async {
    final service = BookAdaptationsService(
      loadRelated: (_) async => _related([
        _candidate('1'),
        _candidate('2'),
        _candidate('3'),
        _candidate('4'),
      ]),
      loadSeries: (id) async {
        if (id == '1') return _series('99');
        if (id == '2') {
          return {
            'code': 0,
            'data': {'other': (_series(id)['data'] as Map)},
          };
        }
        final raw = _series(id);
        final data = raw['data'] as Map;
        if (id == '3') data.remove('video_relate_book');
        if (id == '4') {
          (data['video_data'] as Map)['series_id_str'] = '99';
        }
        return raw;
      },
    );
    expect((await service.load(_book)).items, isEmpty);
  });

  test('过滤无效 ID、非视频类型及重复候选', () async {
    final calls = <String>[];
    final service = BookAdaptationsService(
      loadRelated: (_) async => _related([
        _candidate('bad'),
        _candidate('0'),
        _candidate('1', type: 2),
        _candidate('2'),
        _candidate('2'),
        {'series_id': '5'},
        {..._candidate('3'), 'series_id_str': '4'},
      ]),
      loadSeries: (id) async {
        calls.add(id);
        return _series(id);
      },
    );
    expect((await service.load(_book)).items.single.id, '2');
    expect(calls, ['2']);
    await expectLater(service.load('not-a-book'), throwsFormatException);
  });

  test('当前详情类型决定真人或漫剧，预告和禁播不能点播', () async {
    final service = BookAdaptationsService(
      loadRelated: (_) async => _related([
        _candidate('1'),
        _candidate('2', type: 1007),
        _candidate('3', disabled: true),
        _candidate('4'),
        _candidate('5'),
      ]),
      loadSeries: (id) async => _series(
        id,
        type: id == '1'
            ? 1004
            : id == '2'
            ? 1007
            : id == '4'
            ? 9
            : 1,
        disabled: id == '5' ? 1 : null,
      ),
    );
    final items = (await service.load(_book)).items;
    expect(items.map((item) => item.id), ['1', '2', '3', '5']);
    expect(items.first.kind, 'manju');
    expect(items.map((item) => item.unavailable), [false, true, true, true]);
  });

  test('标题和封面使用核验详情，空标题不展示，非法封面安全回退', () async {
    final service = BookAdaptationsService(
      loadRelated: (_) async => _related([
        {..._candidate('1'), 'title': '未核验标题'},
        _candidate('2'),
      ]),
      loadSeries: (id) async => _series(
        id,
        title: id == '1' ? '已核验标题' : '',
        cover: 'file:///private/image',
        count: -2,
      ),
    );
    final item = (await service.load(_book)).items.single;
    expect(item.title, '已核验标题');
    expect(item.cover, isEmpty);
    expect(item.episodeCount, 0);
  });

  test('候选数量和并发受限，详情乱序完成仍保留官方顺序', () async {
    var active = 0;
    var peak = 0;
    final started = <String>[];
    final gates = {
      for (final id in ['1', '2', '3']) id: Completer<Map<String, dynamic>>(),
    };
    final service = BookAdaptationsService(
      maxCandidates: 3,
      concurrency: 2,
      loadRelated: (_) async => _related([
        for (final id in ['1', '2', '3', '4', '5']) _candidate(id),
      ]),
      loadSeries: (id) async {
        started.add(id);
        active++;
        if (active > peak) peak = active;
        final result = await gates[id]!.future;
        active--;
        return result;
      },
    );
    final future = service.load(_book);
    await Future<void>.delayed(Duration.zero);
    expect(started, ['1', '2']);
    gates['2']!.complete(_series('2'));
    await Future<void>.delayed(Duration.zero);
    expect(started, ['1', '2', '3']);
    gates['3']!.complete(_series('3'));
    gates['1']!.complete(_series('1'));
    final result = await future;
    expect(result.items.map((item) => item.id), ['1', '2', '3']);
    expect(peak, 2);
    expect(result.truncated, isTrue);
  });

  test('同一本书去重在途请求，缓存命中，主动刷新重新核验', () async {
    var loads = 0;
    final ready = Completer<Map<String, dynamic>>();
    final service = BookAdaptationsService(
      loadRelated: (_) async {
        loads++;
        return loads == 1 ? ready.future : _related([]);
      },
      loadSeries: (id) async => _series(id),
    );
    final first = service.load(_book);
    final second = service.load(_book, forceRefresh: true);
    expect(identical(first, second), isTrue);
    ready.complete(_related([_candidate(_live)]));
    await first;
    expect((await service.load(_book)).items.single.id, _live);
    expect(loads, 1);
    expect((await service.load(_book, forceRefresh: true)).items, isEmpty);
    expect(loads, 2);
  });

  test('缓存到期或超过数量后会重新加载', () async {
    var now = DateTime(2027);
    var loads = 0;
    final service = BookAdaptationsService(
      maxCacheEntries: 1,
      cacheTtl: const Duration(minutes: 1),
      clock: () => now,
      loadRelated: (_) async {
        loads++;
        return _related([]);
      },
      loadSeries: (id) async => _series(id),
    );
    await service.load('1');
    await service.load('1');
    expect(loads, 1);
    now = now.add(const Duration(minutes: 1));
    await service.load('1');
    expect(loads, 2);
    await service.load('2');
    await service.load('1');
    expect(loads, 4);
  });

  test('部分失败保留已核验作品，不缓存不完整结果', () async {
    var first = true;
    var loads = 0;
    final service = BookAdaptationsService(
      loadRelated: (_) async {
        loads++;
        return _related([_candidate('1'), _candidate('2')]);
      },
      loadSeries: (id) async {
        if (id == '2' && first) throw Exception('network');
        return _series(id);
      },
    );
    final partial = await service.load(_book);
    expect(partial.items.single.id, '1');
    expect(partial.failedCount, 1);
    expect(partial.failedSeriesIds, {'2'});
    first = false;
    final full = await service.load(_book);
    expect(full.items.map((item) => item.id), ['1', '2']);
    expect(full.failedCount, 0);
    expect(full.failedSeriesIds, isEmpty);
    expect(loads, 2);
  });

  test('补充默认与章节剧集仍严格核验原著，仅取两个去重后的 ID', () async {
    final requests = <String>[];
    var enabled = true;
    final service = BookAdaptationsService(
      canLoad: () => enabled,
      loadRelated: (_) async => throw StateError('不应查询关联列表'),
      loadSeries: (id) async {
        requests.add(id);
        return _series(id, type: 1004, book: id == '2' ? '99' : _book);
      },
    );
    final items = await service.verifyAdditional(_book, [
      'bad',
      '1',
      '1',
      '2',
      '3',
    ]);
    expect(requests, ['1', '2']);
    expect(items.single.id, '1');
    expect(items.single.kind, 'manju');
    enabled = false;
    expect(await service.verifyAdditional(_book, ['3']), isEmpty);
    expect(requests, ['1', '2']);
  });

  test('接口失败不会伪装成功空列表，重试可以恢复', () async {
    var attempts = 0;
    final service = BookAdaptationsService(
      loadRelated: (_) async {
        attempts++;
        if (attempts == 1) return {'code': 500, 'data': {}};
        if (attempts == 2) return {'code': 0, 'data': null};
        return _related([]);
      },
      loadSeries: (id) async => _series(id),
    );
    await expectLater(service.load(_book), throwsFormatException);
    await expectLater(service.load(_book), throwsFormatException);
    expect((await service.load(_book)).items, isEmpty);
    expect(attempts, 3);
  });

  test('关闭短剧后不发请求，关闭发生在核验途中时不继续排队', () async {
    var enabled = false;
    var loads = 0;
    final started = <String>[];
    final gate = Completer<Map<String, dynamic>>();
    final service = BookAdaptationsService(
      canLoad: () => enabled,
      concurrency: 1,
      loadRelated: (_) async {
        loads++;
        return _related([_candidate('1'), _candidate('2')]);
      },
      loadSeries: (id) async {
        started.add(id);
        if (loads == 1) return gate.future;
        return _series(id);
      },
    );
    expect((await service.load(_book)).items, isEmpty);
    expect(loads, 0);
    enabled = true;
    final inFlight = service.load(_book);
    await Future<void>.delayed(Duration.zero);
    expect(started, ['1']);
    enabled = false;
    gate.complete(_series('1'));
    expect((await inFlight).items, isEmpty);
    expect(started, ['1']);
    enabled = true;
    expect((await service.load(_book)).items.length, 2);
    expect(loads, 2);
  });
}
