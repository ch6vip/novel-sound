import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/storyboard_dialogue.dart';

StoryboardSource generate(String text) =>
    StoryboardSource(text, storyboardDialogues(text)).forGeneration;

List<(String, String)> marked(String text, {String silentGap = ''}) {
  final source = generate(text);
  expect(source.forGeneration, same(source));
  final body = jsonDecode(source.prompt({}));
  var previous = 0;
  final gaps = StringBuffer();
  for (final (i, u) in source.units.indexed) {
    expect(u.start, greaterThanOrEqualTo(previous));
    gaps.write(text.substring(previous, u.start).trim());
    expect(body['片段'][i][1], text.substring(u.start, u.end));
    expect(body['候选类型']?['${i + 1}'], source.candidateKinds[i]);
    previous = u.end;
  }
  gaps.write(text.substring(previous).trim());
  expect(gaps.toString(), silentGap);
  return [
    for (final (i, u) in source.units.indexed)
      if (source.candidateKinds[i] case final kind?)
        (text.substring(u.start, u.end).trim(), kind),
  ];
}

void main() {
  test('previous text is limited to an actual opening candidate', () {
    bool needed(String text) =>
        StoryboardSource(text, []).needsPreviousChapter('标题');
    expect(needed('标题\n——作者按\n墙上挂着一幅画。'), isFalse);
    expect(needed('标题\n随后，他高喊救命！'), isTrue);
    expect(needed('标题\n一\n二\n三\n四\n他高喊救命！'), isFalse);
  });
  test('recovered quotes cannot absorb a new speaker or a scene break', () {
    expect(marked('周远道：“谁到了？何玲道：“是我，刚到门口。”'), [
      ('“谁到了？', 'quote'),
      ('“是我，刚到门口。”', 'quote'),
    ]);
    expect(marked('“你听见了吗？\n“我过去看看。”\n“等等我！\n……\n进门时雨停了。”', silentGap: '……'), [
      ('“你听见了吗？', 'quote'),
      ('“我过去看看。”', 'quote'),
      ('“等等我！', 'quote'),
    ]);
    expect(marked('青禾說道：這是第一件事。第二件事是把門關好。你可記住了？」石頭答道：「記住了。」'), [
      ('這是第一件事。', 'dialogue_colon'),
      ('第二件事是把門關好。', 'dialogue_colon'),
      ('你可記住了？」', 'dialogue_colon'),
      ('「記住了。」', 'quote'),
    ]);
  });
  test(
    'classical continuation requires repeated evidence and excludes a written source',
    () {
      const lead = '柳生曰：「天下有此事。」季生曰：「是。」柳生曰：「願往。」';
      const body = '舟人曰：潮水將至，未可出門。若不回舟，吾等必困。柳生知其故，笑而不答。書曰：舊時有碑。季生曰：今可還家。';
      expect(marked(body), isEmpty);
      expect(marked(lead + body).skip(3), [
        ('潮水將至，未可出門。', 'unquoted_report_clause'),
        ('若不回舟，吾等必困。', 'unquoted_report_clause'),
        ('今可還家。', 'unquoted_report_clause'),
      ]);
    },
  );
  test('a spoken title and elided English words stay within their turn', () {
    expect(
      marked(
        '"Have you ever read a book called "Lantern Light"? It was my favourite."',
      ),
      [
        ('"Have you ever read a book called "Lantern Light"?', 'quote'),
        ('It was my favourite."', 'quote'),
      ],
    );
    expect(
      marked(
        '‘It was your ‘mazingly loud bell,’ said Nora.\n‘’Pologies, sir,’ said Nora.',
      ),
      [
        ('‘It was your ‘mazingly loud bell,’', 'quote'),
        ('‘’Pologies, sir,’', 'quote'),
      ],
    );
  });
  test('a self-directed question stops at the action', () {
    expect(marked('她心想，难道我错了吗？于是她转身走了。'), [('难道我错了吗？', 'thought_colon')]);
  });
  test('spoken colons, aside and translation keep original offsets', () {
    expect(marked('🌙林默说：我们走吧。她点头。\r\n他说：Bonjour（意为你好）。'), [
      ('我们走吧。', 'dialogue_colon'),
      ('Bonjour', 'dialogue_colon'),
    ]);
    expect(marked('我和她停了下来。他高喊救命！于是众人赶到。'), [('救命', 'unquoted_report_clause')]);
  });
  test('prayers, private speech and resumed narration', () {
    expect(marked('大家在心中默祷：愿他平安。\n默念我该去哪里？于是她转身走了。'), [
      ('愿他平安。', 'thought_colon'),
      ('我该去哪里？', 'thought_colon'),
    ]);
    expect(marked('林默心想：“走吧。”'), [('“走吧。”', 'thought_colon')]);
  });
  test('recitation requires an introduction and matched meter', () {
    const verse = '床前明月光，疑是地上霜。\n举头望明月，低头思故乡。';
    expect(marked('林默低声吟道：\n$verse'), [
      ('床前明月光，疑是地上霜。', 'unmarked_dialogue'),
      ('举头望明月，低头思故乡。', 'unmarked_dialogue'),
    ]);
    expect(marked('书中有诗：\n$verse'), isEmpty);
    expect(marked('吟道：\n床前明月光，疑是地上霜。\n雨停了。'), isEmpty);
  });
  test('group and broadcast evidence is local', () {
    expect(marked('大家都笑了。\n哈哈哈！\n耳机里传来声音（向左转）'), [
      ('哈哈哈！', 'unquoted_group_voice'),
      ('（向左转）', 'spoken_bracket'),
    ]);
    for (final text in [
      '他知道：天气很好。',
      '编辑（此处有误）',
      '猫叫了两声。\n喵喵！',
      '时间为12:30。',
      '书上说：此地多雨。',
      '作者按：这一章没有广播。',
    ]) {
      expect(marked(text), isEmpty, reason: text);
    }
  });
  test('reported turns within an account stay separate from its narrator', () {
    const text = '林雨说：“她问道：‘你好吗？’我点了点头。”';
    expect(marked(text), [('“她问道：', 'quote'), ('‘你好吗？’', 'quote')]);
    expect(marked('她说：“书上写着‘静夜思’。”'), [('“书上写着‘静夜思’。”', 'quote')]);
  });
  test('elision cannot steal the next turn', () {
    expect(marked("They told 'em to wait. 'Stay!' he said."), [
      ("'Stay!'", 'quote'),
    ]);
    expect(marked("‘Tis a fine day.\n‘Hello!’ she said."), [
      ('‘Hello!’', 'quote'),
    ]);
  });
}
