import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/book_detail.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('漫画详情取 comic_data，目录依照返回顺序跨章，普通书籍不分流', () async {
    final requests = <Uri>[];
    final transport = MockClient((request) async {
      requests.add(request.url);
      final detail = request.url.path.endsWith('/detail');
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'code': 0,
            'data': detail
                ? {
                    'rec_data': {'book_name': '推荐'},
                    'comic_data': {
                      'book_id': '42',
                      'book_name': '测试漫画',
                      'serial_count': '2',
                      'author': '作者',
                    },
                  }
                : {
                    'item_list': null,
                    'book_info': {'book_id': '42'},
                    'item_data_list': [
                      {'item_id': '52', 'title': '第一话'},
                      {'item_id': '51', 'title': '第二话', 'version': 'v2'},
                    ],
                  },
          }),
        ),
        200,
      );
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');
    final detail = BookDetail.fromPayload(await api.detail('42', tab: '漫画'));
    expect(detail.title, '测试漫画');
    expect(detail.bookId, '42');
    expect(detail.author.name, '作者');
    final chapters = (await api.directoryChapters('42', tab: '漫画')).single;
    expect(chapters.map((e) => e.itemId), ['52', '51']);
    expect(chapters.last.version, 'v2');
    await api.directory('42', tab: '漫画');
    expect(requests, hasLength(3));
    for (final url in requests) {
      expect(url.queryParameters, {'api_type': 'manga'});
    }
    await api.detail('42');
    await api.directory('42', tab: '听书');
    expect(requests.skip(3).map((u) => u.query), ['', '']);
  });
}
