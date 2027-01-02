import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:charset/charset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/legado_source_io.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> book(
  String id, {
  String? name,
  String script = 'script',
}) => {
  'bookSourceUrl': 'https://$id.test',
  'bookSourceName': name ?? id,
  'jsLib': script,
  'lastUpdateTime': 456,
  'bookSourceType': 2,
  'unknown': {
    'nested': [
      1,
      {'brackets': '],{'},
    ],
  },
};

void main() {
  late Directory root;
  late LegadoImportSession session;
  setUp(() {
    root = Directory.systemTemp.createTempSync('test-legado-');
    session = LegadoImportSession(temporaryParent: root);
  });
  tearDown(() async {
    await session.close();
    expect(root.listSync(), isEmpty);
    root.deleteSync();
  });
  test('large pasted arrays preserve emoji across UTF-16 slices', () async {
    const prefix = '[{"bookSourceName":"a","bookSourceUrl":"u","jsLib":"';
    final script = '${'a' * (65535 - prefix.length)}😀${'x' * 200000}';
    final preview = await session.preview('$prefix$script"}]');
    expect(preview.sources.single.jsLib, isEmpty);
    expect((await session.resolve(preview.sources)).single.jsLib, script);
  });
  test(
    'chunked array keeps summaries, resolves only selected rows and preserves duplicates policy',
    () async {
      final script = '${'书😀' * 50000} " \\ ], { \n';
      final json = jsonEncode([
        book('a'),
        null,
        book('b'),
        book('a', name: '新版', script: script),
      ]);
      final bytes = utf8.encode('\uFEFF  $json');
      final result = await session.preview(
        '',
        file: Stream.fromIterable([
          bytes.sublist(0, 1),
          bytes.sublist(1, 2),
          bytes.sublist(2, 65537),
          bytes.sublist(65537),
        ]),
      );
      expect(result.sources.map((s) => s.bookSourceName), ['新版', 'b']);
      expect(result.skippedReasons, {'地址重复，使用最后一条': 1, '书源格式无效': 1});
      final summary = result.sources.first;
      expect(summary.jsLib, isEmpty);
      expect(summary.extraFields, isEmpty);
      expect(summary.lastUpdateTime, 456);
      expect(summary.bookSourceType, 2);
      expect(root.listSync(recursive: true).whereType<File>(), hasLength(1));
      final selected = (await session.resolve([summary])).single;
      expect(selected.jsLib, script);
      expect(selected.extraFields['unknown'], book('a')['unknown']);
      await session.close();
      expect(root.listSync(), isEmpty);
    },
  );
  test('GBK file can be retried without replaying the input stream', () async {
    final raw = gbk.encode(jsonEncode([book('a', name: '中文书源')]));
    final result = await session.preview(
      '',
      file: Stream.fromIterable(raw.map((b) => [b])),
    );
    expect(result.sources.single.bookSourceName, '中文书源');
    expect((await session.resolve(result.sources)).single.jsLib, 'script');
  });
  test(
    'reject truncated, malformed, or trailing input even after a valid row',
    () async {
      final row = jsonEncode(book('a'));
      for (final raw in [
        '[$row,]',
        '[$row',
        '[$row]{}',
        '[,$row]',
        '[$row,,null]',
        '[$row,{"a":]}]',
      ]) {
        await expectLater(
          session.preview('', file: Stream.value(utf8.encode(raw))),
          throwsFormatException,
        );
      }
    },
  );
  test(
    'nested downloads discard broken children and use the last complete definition',
    () async {
      final client = MockClient((req) async {
        final name = req.url.path.substring(1);
        final json = jsonEncode([book('a', script: name)]);
        return http.Response(name == 'bad' ? '$json trailing' : json, 200);
      });
      addTearDown(client.close);
      final result = await session.preview(
        jsonEncode({
          'sourceUrls': [
            'https://s.test/first',
            'https://s.test/second',
            'https://s.test/bad',
          ],
        }),
        client: client,
      );
      expect(result.skippedReasons, {'地址重复，使用最后一条': 1, '链接内容无效': 1});
      expect((await session.resolve(result.sources)).single.jsLib, 'second');
    },
  );
  test(
    'close interrupts a stalled input, removes files and prevents further reads',
    () async {
      final started = Completer<void>();
      var cancelled = false;
      final source = StreamController<List<int>>(
        onListen: started.complete,
        onCancel: () {
          cancelled = true;
        },
      );
      final pending = session.preview('', file: source.stream);
      final failed = expectLater(pending, throwsA(isA<Exception>()));
      await started.future;
      await session.close();
      await failed;
      expect(cancelled, isTrue);
      expect(root.listSync(), isEmpty);
      await expectLater(session.preview('[]'), throwsA(isA<Exception>()));
      await source.close();
    },
  );
  test(
    'missing staged rules cannot be silently imported as summaries',
    () async {
      final result = await session.preview(
        '',
        file: Stream.value(utf8.encode(jsonEncode(book('a')))),
      );
      root.listSync(recursive: true).whereType<File>().single.deleteSync();
      await expectLater(
        session.resolve(result.sources),
        throwsA(isA<FileSystemException>()),
      );
    },
  );
  test('untrusted stream is stopped at the shared byte budget', () async {
    final block = List.filled(1024 * 1024, 32);
    var reads = 0;
    Stream<List<int>> input() async* {
      for (var i = 0; i < 40; i++) {
        reads++;
        yield block;
      }
    }

    await expectLater(
      session.preview('', file: input()),
      throwsFormatException,
    );
    expect(reads, 33);
  });
  test(
    'file links preserve root errors and remote text is not followed as a URL',
    () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        return http.Response('https://second.test', 200);
      });
      addTearDown(client.close);
      await expectLater(
        session.preview(
          '',
          file: Stream.value(utf8.encode('https://first.test')),
          client: client,
        ),
        throwsFormatException,
      );
      expect(calls, 1);
    },
  );

  test(
    'plain subscription wrapper and single object retain full metadata',
    () async {
      final client = MockClient(
        (request) async => http.Response.bytes(
          utf8.encode(jsonEncode(book('one', name: '单本'))),
          200,
        ),
      );
      addTearDown(client.close);
      final preview = await session.preview(
        '',
        file: Stream.value(
          utf8.encode('legado://import/bookSource?src=https://one.test'),
        ),
        client: client,
      );
      expect(preview.sources.single.bookSourceName, '单本');
      expect(preview.sources.single.jsLib, isEmpty);
      expect((await session.resolve(preview.sources)).single.jsLib, 'script');
    },
  );

  test(
    'escaped quote split at the read buffer boundary never ends the string',
    () async {
      const prefix = '[{"bookSourceUrl":"u","bookSourceName":"x","jsLib":"';
      final padded = 'a' * (65535 - prefix.length);
      final input =
          '$prefix$padded'
          r'\",]"},'
          '${jsonEncode(book('end'))}]';
      final preview = await session.preview(
        '',
        file: Stream.value(utf8.encode(input)),
      );
      expect(preview.sources, hasLength(2));
      expect(
        (await session.resolve(preview.sources)).first.jsLib,
        '$padded",]',
      );
    },
  );
}
