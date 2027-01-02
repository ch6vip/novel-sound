import 'dart:async';
import 'dart:convert';

import 'package:fqapp/models/series_detail.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/drama_contract.dart';
import 'package:fqapp/widgets/player/playlet_danmaku_loader.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final payload in [
    {'Code': 110001, 'Message': '未知异常'},
    {'code': 110001, 'message': '未知异常'},
    {
      'BaseResp': {'StatusCode': 110001, 'StatusMessage': '未知异常'},
    },
    {
      'code': 0,
      'BaseResp': {'StatusCode': 110001, 'StatusMessage': '未知异常'},
    },
  ]) {
    test('弹幕 HTTP 200 业务失败不可作为空页: $payload', () async {
      final client = MockClient(
        (_) async => http.Response.bytes(utf8.encode(jsonEncode(payload)), 200),
      );
      addTearDown(client.close);
      final api = ApiClient(client: client, baseUrl: 'http://localhost:9000');
      await expectLater(
        api.playletDanmaku('456', seriesId: '123'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.upstreamCode, 'upstreamCode', 110001)
              .having((e) => e.message, 'message', '未知异常'),
        ),
      );
    });
  }

  test('弹幕业务失败不结束续页，seek 后仍可补取', () async {
    var count = 0;
    final client = MockClient(
      (_) async => http.Response.bytes(
        utf8.encode(
          jsonEncode(
            ++count == 1
                ? {'Code': 110001, 'Message': '未知异常'}
                : {
                    'code': 0,
                    'data': {
                      'data_list': [],
                      'common_list_info': {'has_more': false},
                    },
                  },
          ),
        ),
        200,
      ),
    );
    addTearDown(client.close);
    final api = ApiClient(client: client, baseUrl: 'http://localhost:9000');
    final failed = Completer<void>();
    final loaded = Completer<void>();
    final loader = DanmakuLoader(
      fetch: (r) async {
        try {
          return await api.playletDanmaku(
            r.vid,
            seriesId: '123',
            startOffsetMs: r.startOffsetMs,
            cursor: r.cursor,
          );
        } catch (_) {
          if (!failed.isCompleted) failed.complete();
          rethrow;
        }
      },
      onLoad: (_) {
        if (!loaded.isCompleted) loaded.complete();
      },
    );
    addTearDown(loader.dispose);
    loader.reset(vid: '456');
    await failed.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(Duration.zero);
    expect(loaded.isCompleted, isFalse);
    loader.onSeek(30000);
    await loaded.future.timeout(const Duration(seconds: 5));
    expect(count, 2);
  });

  test('弹幕首屏时长未知也有请求窗口，续页保留毫秒和原始游标', () async {
    final urls = <Uri>[];
    final client = MockClient((request) async {
      urls.add(request.url);
      return http.Response(
        '{"code":0,"data":{"common_list_info":{"cursor":{"end_offset_time":30000,"token":"a+b="}},"data_list":[]}}',
        200,
      );
    });
    addTearDown(client.close);
    final api = ApiClient(client: client, baseUrl: 'http://localhost:9000');
    final first = await api.playletDanmaku('456', seriesId: '123');
    expect(urls.single.path, '/api/v1/videos/456/danmaku');
    expect(urls.single.queryParameters['playlet_item_duration'], '3600');
    expect(first.hasMore, isTrue);
    final last = await api.playletDanmaku(
      '456',
      seriesId: '123',
      duration: const Duration(seconds: 95),
      startOffsetMs: first.nextQueryMs,
      cursor: first.cursor,
    );
    expect(urls.last.queryParameters['series_id'], '123');
    expect(urls.last.queryParameters['playlet_item_duration'], '95');
    expect(urls.last.queryParameters['start_offset_time'], '30000');
    expect(
      urls.last.queryParameters['cursor'],
      '{"end_offset_time":30000,"token":"a+b="}',
    );
    expect(last.hasMore, isFalse);
  });

  test('详情字段检查不受书籍数据排列顺序影响', () {
    final payload = <String, dynamic>{
      'code': 0,
      'data': {
        'book-id': {
          'book_info': {'book_id': '44', 'book_name': '原著'},
        },
        'another': {
          'series_id_str': '13',
          'series_title': '其他',
          'celebrities': false,
        },
        'video-id': {'series_id_str': '22', 'series_title': '作品'},
      },
    };
    expect(
      SeriesDetail.fromPayload(payload, requestedSeriesId: '22').title,
      '作品',
    );
    expect(
      dramaDrift(DramaEndpoint.detail, payload, requestedSeriesId: '22'),
      isNull,
    );
  });

  test('optional fields and empty lists remain valid', () {
    expect(
      dramaDrift(DramaEndpoint.video, {'main_url': 'https://example.test'}),
      isNull,
    );
    expect(
      dramaDrift(DramaEndpoint.detail, {
        'data': {
          '123': {
            'video_data': {'series_title': '剧'},
          },
        },
      }),
      isNull,
    );
    for (final e in [
      DramaEndpoint.comments,
      DramaEndpoint.danmaku,
      DramaEndpoint.hotComments,
    ]) {
      expect(
        dramaDrift(e, {
          'data': {'data_list': []},
        }),
        isNull,
      );
      expect(
        dramaDrift(e, {
          'data': {
            'data_list': {'private': 'token'},
          },
        }),
        '${e.name} data_list=map',
      );
    }
  });
  test('drift only contains constant keys and types', () {
    expect(
      dramaDrift(DramaEndpoint.video, {
        'main_url': 'private',
        'variants': 'secret',
      }),
      'video variants=string',
    );
    expect(
      dramaDrift(DramaEndpoint.detail, {
        'data': {
          'private': {'series_title': 'title', 'celebrities': 'secret'},
        },
      }),
      'detail celebrities=string',
    );
  });
  test('malformed and HTTP responses have distinct categories', () async {
    for (final (status, failure) in [
      (200, ApiFailure.malformed),
      (429, ApiFailure.limited),
      (403, ApiFailure.denied),
      (404, ApiFailure.missing),
      (503, ApiFailure.server),
    ]) {
      final client = MockClient((_) async => http.Response('private', status));
      addTearDown(client.close);
      final api = ApiClient(client: client, baseUrl: 'http://localhost:9000');
      await expectLater(
        api.content('x', tab: '短剧'),
        throwsA(
          isA<ApiException>().having((e) => e.failure, 'category', failure),
        ),
      );
    }
  });
}
