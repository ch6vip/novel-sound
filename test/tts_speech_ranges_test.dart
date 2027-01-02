import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/narration_sentence.dart';

final _word = RegExp(r'[\p{L}\p{N}]', unicode: true);

String _letters(String text) =>
    _word.allMatches(text).map((m) => m.group(0)!).join();

List<String> _pieces(String text, {int limit = 300, int offset = 0}) {
  final result = <String>[];
  var cursor = offset;
  while (cursor < text.length) {
    final range = nextSentenceRange(text, cursor, maxLength: limit);
    if (range == null) break;
    expect(range.start, greaterThanOrEqualTo(cursor));
    expect(range.end, greaterThan(range.start));
    final piece = text.substring(range.start, range.end);
    expect(piece.length, lessThanOrEqualTo(limit));
    expect(piece, matches(_word));
    // Encoding an unpaired UTF-16 surrogate would insert U+FFFD.
    expect(utf8.decode(utf8.encode(piece)), piece);
    result.add(piece);
    cursor = range.end;
  }
  expect(_letters(result.join()), _letters(text.substring(offset)));
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('legacy role indices do not truncate trailing punctuation', () {
    const text = '“停！！！”后文。';
    final roles = NarrationRoles('book', 'c', text, null)..enabled = true;
    final cue = nextNarrationCue(text, 0, maxLength: 300, roles: roles)!;
    expect(text.substring(cue.start, cue.end), '“停！！！”');
    expect(cue.line, 0);
  });
  test('closing punctuation remains highlighted with its sentence', () {
    const text = '“停下！！！”后文。';
    for (final offset in [2, 4, 6]) {
      expect(sentenceRangeAt(text, offset, lower: 0, upper: text.length), (
        start: 0,
        end: 7,
      ));
    }
  });

  test('连续标点、闭引号和括号跟随正文，后续对白保持独立', () {
    expect(_pieces('“什么？！”他问。停下！！！他喊道。'), ['“什么？！”', '他问。', '停下！！！', '他喊道。']);
    expect(_pieces('「等等！？」（好吧。）下一句。'), ['「等等！？」', '（好吧。）', '下一句。']);
    expect(_pieces('第一段\n\n第二段'), ['第一段\n', '第二段']);
  });

  test('忽略装饰行、不可见字符、孤立附加符与 emoji，保留生僻字和数字', () {
    const silent = '……\n——\n“？？？”\n***\n\u200B\uFEFF\n\u0301\n🙂\uFE0F\n';
    expect(_pieces(silent), isEmpty);
    expect(_pieces('$silent𠀀。42！A？$silent'), ['𠀀。', '42！', 'A？']);
    expect(_pieces('他沉默了……随后转身。'), ['他沉默了……随后转身。']);
  });

  test('从句末恢复时跳过无声尾段，使用原文 UTF-16 偏移', () {
    const text = '𠀀说：“停下！！！”\n……\n继续。\n——';
    final cursor = text.indexOf('！');
    final cue = nextNarrationCue(text, cursor, maxLength: 300, voice: 'v');
    expect(cue, (
      start: text.indexOf('继续'),
      end: text.indexOf('。') + 1,
      line: null,
      voice: 'v',
    ));
    expect(nextNarrationCue(text, cue!.end, maxLength: 300), isNull);
  });

  test('清洗控制符保持 UTF-16 坐标，跨段保留英文开引号', () {
    const text = '甲\u200B𠀀\u2060乙\n"你好！"';
    final spoken = speechInput(text);
    expect(spoken, '甲 𠀀 乙\n"你好！"');
    expect(spoken.indexOf('乙'), text.indexOf('乙'));
    expect(_pieces(spoken), ['甲 𠀀 乙\n', '"你好！"']);
    expect(lastSpeechOffset('....𠀀？！🙂'), 4);
    expect(lastSpeechOffset('……\u200B🙂'), -1);
    expect(nextSentenceRange('甲𠀀。', 2, maxLength: 2), (start: 1, end: 3));
  });

  test('长句优先在后半段自然停顿处切开', () {
    expect(_pieces('甲乙丙丁戊，己庚辛壬癸。', limit: 8), ['甲乙丙丁戊，', '己庚辛壬癸。']);
  });

  test('极短引擎上限、超长闭引号与代理对相邻时不超限、不漏字', () {
    final text = '甲𠀀乙。！？』”丙𠀀丁，${'字' * 300}${'！' * 12}”\n🙂123。尾';
    for (final limit in [2, 3, 4, 7, 299, 300]) {
      _pieces(text, limit: limit);
    }
  });

  test('角色划分后再次跳过无声旁白与无声对白，保留旁白原文位置', () {
    const text = '——“你好！”“……”接下来。';
    final roles = NarrationRoles('book', 'c', text, null)..enabled = true;
    roles.voices[NarrationRoles.narrator] = 'n';
    roles.voices[NarrationRoles.fallback] = 'd';
    final first = nextNarrationCue(text, 0, maxLength: 300, roles: roles)!;
    expect(first, (start: 2, end: text.indexOf('”') + 1, line: 0, voice: 'd'));
    final second = nextNarrationCue(
      text,
      first.end,
      maxLength: 300,
      roles: roles,
    );
    expect(second, (
      start: text.indexOf('接'),
      end: text.length,
      line: null,
      voice: 'n',
    ));
  });

  test('从无声单引号对白内恢复时仍从下一个旁白字开始', () {
    for (final silence in ["'…'", '‘……’', '「……」', '“🙂”']) {
      final text = '“走！”$silence𠀀继续。';
      final roles = NarrationRoles('book', 'c', text, null)..enabled = true;
      roles.voices[NarrationRoles.narrator] = 'n';
      for (final offset in [text.indexOf(silence), text.indexOf(silence) + 1]) {
        final cue = nextNarrationCue(
          text,
          offset,
          maxLength: 300,
          roles: roles,
        );
        expect(cue, (
          start: text.indexOf('𠀀'),
          end: text.length,
          line: null,
          voice: 'n',
        ));
      }
    }
  });

  test('旧整章手动和推断角色按旧行号继承到 EPUB 子章节', () async {
    const prefix = '序言𠀀。\n';
    const body = '“停！！！”\n“……”\n“继续。”\n“走吧。”';
    const original = '$prefix$body';
    final hash = sha256.convert(
      utf8.encode(jsonEncode(['book', 'file', original])),
    );
    // 1.0.209 stored “停！, ！, ！” and “……” in slots 0 through 3.
    SharedPreferences.setMockInitialValues({
      'tts_roles_v1_book': true,
      'tts_lines_v1_$hash': jsonEncode({
        'manual': {'4': '甲'},
        'inferred': {'5': '乙'},
      }),
    });
    final roles = NarrationRoles('book', 'file@sub', body, 'engine');
    await roles.load(
      originalId: 'file',
      originalText: original,
      originalOffset: prefix.length,
    );
    roles.voices.addAll({'甲': 'v1', '乙': 'v2'});
    final first = nextNarrationCue(
      body,
      body.indexOf('！'),
      maxLength: 300,
      roles: roles,
    )!;
    expect(first.voice, 'v1');
    expect(body.substring(first.start, first.end), '“继续。”');
    final second = nextNarrationCue(
      body,
      first.end,
      maxLength: 300,
      roles: roles,
    )!;
    expect(second.voice, 'v2');
    expect(body.substring(second.start, second.end), '“走吧。”');
  });
}
