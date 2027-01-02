// Adapted from Legado NG BasicStoryboardSource and StoryboardUnquotedVoiceEvidence.
// These rules identify candidates for the model. They never select a speaker,
// rewrite the source, or override the user's corrections.
import 'dart:math' as math;
import 'package:unorm_dart/unorm_dart.dart' as unicode;
import 'narration_sentence.dart';

part 'storyboard_candidate_patterns.dart';
part 'storyboard_inner_speech.dart';

typedef StoryCandidate = ({int start, int end, String kind});
typedef _Range = (int, int);
const _thought = 'thought_colon';
const _voice = 'unmarked_dialogue';
const _group = 'unquoted_group_voice';
final _quote = RegExp(r'[“”‘’「」『』"]');
final _paragraphs = RegExp(r'[^\r\n]+');
final _speech = RegExp(r'[。！？!?]');
final _utterance = RegExp(r'[我你您]');
final _speaking = RegExp(r'[说說问問答道叫喊嚷呼]');
final _order = RegExp(r'[。！？.!?]$');
final _speakingAside = RegExp(r'^[我你您咱请請别別]');
final _trimAside = RegExp(r'^[ \t，,：:]+');
final _firstPerson = RegExp(r'[你您]');
final _colon = RegExp(r'[：:]\s*');
final _classicalIntro = RegExp(r'[曰云雲][：:]\s*[「『“]');
final _classicalSpoken = RegExp(
  r'^[\p{Script=Han}·]{0,16}[曰云雲]$',
  unicode: true,
);
final _classicalWritten = RegExp(
  r'(?:[題题添批榜铭銘名注署書书詩诗經经篇卷序傳传碑史諺谚俗]|古[语語]|文中|信中|某[書书]|所謂|所谓|舊說|旧说)[中亦又]?[曰云雲]$',
);
final _classicalEpilogue = RegExp(
  r'^[\p{Script=Han}·]{2,13}(?:[敘叙述撰]而?[歎嘆叹]|[撰著]後[記记]|[评評]曰)曰?[：:](?=[^“「『])',
  unicode: true,
);
final _classicalContinuation = RegExp(r'^[若苟今吾予汝尔爾君卿况況且但]');
final _survivingClose = RegExp(r'^[^“”‘’「」『』"\r\n]{2,359}[。！？!?…][」』”]');
final _clauseStart = RegExp(r'[。！？!?，,；;：:]');
final _written = RegExp(
  r'^(?:[書书]|信上|信中|文中|字幕|[標标]題|标题|[條条]例|公告|[說说]明|[编編]者|[译譯]者)',
);
final _direct = RegExp(
  r'(?:[说說问問讲講喊叫](?:道)?|(?<![知味街道车車铁鐵隧])道|开口|吐槽|坦言|回答|回复|[说說]了句|喊上一句|补了一句|^系[统統]|^(?:我[们們]|咱[们們]|我[两兩二三四]人)(?:便|遂|就|又|一起|一同)?(?:告[诉訴]|[转轉]告|告知)[他她你您][们們]?)$',
);
final _quotedStart = RegExp(r'^[“「『"]');
final _quotedEnd = RegExp(r'[”」』"]$');
final _terminal = RegExp(r'[。！？!?…]$');
final _latinLetter = RegExp(r'[A-Za-z]');
final _thoughtIntro = RegExp(
  r'(?:心[里裏裡中](?:(?:默默|暗暗|暗自|独自|獨自|静静|靜靜)(?:地)?)?(?:想|暗道|默念|嘀咕)|心想|心说|心說|心道|暗道|暗想|默想|想道)[：:][^\S\r\n]*',
);
final _formulas = [
  _formula1,
  _formula2,
  _formula3,
  _formula4,
  _formula5,
  _formula6,
  _formula7,
  _formula8,
];

extension _Scan on RegExp {
  Match? after(String text, int start) => allMatches(text, start).firstOrNull;
  Match? entire(String text) {
    final match = matchAsPrefix(text);
    return match?.end == text.length ? match : null;
  }
}

extension _Window on String {
  String before(int end, int width) => substring(math.max(0, end - width), end);
  String from(int start, int width) =>
      substring(start, math.min(length, start + width));
}

class _Paragraph {
  _Paragraph(this.offset, this.text);
  final int offset;
  final String text;
  final quotes = <_Range>[];
  final found = <StoryCandidate>[];
  late final content = text.trim();
  late final left = text.length - text.trimLeft().length;
  late final right = text.trimRight().length;
  bool get fullyQuoted =>
      quotes.length == 1 &&
      quotes.first.$1 <= left &&
      quotes.first.$2 >= right &&
      _quotedStart.hasMatch(content) &&
      _quotedEnd.hasMatch(content);

  bool clashes(int start, int end) =>
      quotes.any((q) => q.$1 < end && start < q.$2) ||
      found.any((r) => r.start < end && start < r.end);
  void add(int start, int end, [String kind = _thought]) {
    if (start < 0 || end > text.length || end <= start || clashes(start, end)) {
      return;
    }
    if (!hasSpeech(text.substring(start, end)) && kind != _group) return;
    found.add((start: start, end: end, kind: kind));
  }

  void whole([String kind = _voice]) => add(left, right, kind);
  void capture(Match m, [String kind = _thought]) {
    final value = m[1]!;
    final start = m.start + m[0]!.lastIndexOf(value);
    add(start, start + value.length, kind);
  }

  int _classicalEnd(int start, int stop) {
    for (var i = 0; i < 3 && stop < right; i++) {
      final next = _speech.after(text, stop)?.end ?? right;
      if (next - start > 220) break;
      final sentence = text.substring(stop, next).trimLeft();
      if (!_classicalContinuation.hasMatch(sentence) ||
          _colon.hasMatch(sentence)) {
        break;
      }
      stop = next;
    }
    return stop;
  }

  void _colonSpeech(bool classical) {
    for (final m in _colon.allMatches(text)) {
      if (m.end >= right || clashes(m.start, m.end + 1)) continue;
      final lead = text
          .before(m.start, 80)
          .split(_clauseStart)
          .last
          .split(_quotedEndAnywhere)
          .last
          .trim();
      if (lead.isEmpty || lead.length > 40 || _written.hasMatch(lead)) continue;
      final thought =
          _thoughtIntro.hasMatch('$lead：') ||
          lead.endsWith('暗忖') ||
          _collectiveSilentPrayerCue.hasMatch(lead) ||
          _firstPersonThoughtIntro.hasMatch(lead);
      final historic =
          classical &&
          _classicalSpoken.hasMatch(lead) &&
          !_classicalWritten.hasMatch(lead);
      if (!thought && !historic && !_direct.hasMatch(lead)) continue;
      final start = m.end;
      final kind = thought
          ? _thought
          : historic
          ? 'unquoted_report_clause'
          : 'dialogue_colon';
      final surviving = !thought
          ? _survivingClose.firstMatch(text.from(start, 361))
          : null;
      if (surviving != null) {
        add(start, start + surviving.end, kind);
        continue;
      }
      final stop = _speech.after(text, start)?.end ?? right;
      final end =
          translationBoundary(text, start, stop) ??
          (historic ? _classicalEnd(start, stop) : stop);
      if (!_quote.hasMatch(text.substring(start, end))) add(start, end, kind);
    }
  }

  void _reports() {
    if (!_speaking.hasMatch(text)) return;
    void offer(int start, int end, [int minimum = 3]) {
      if (end - start < minimum ||
          end - start > 148 ||
          end < text.length && '”’」』'.contains(text[end])) {
        return;
      }
      final phrase = text.substring(start, end);
      if (_quote.hasMatch(phrase) || _newReportInsideClause.hasMatch(phrase)) {
        return;
      }
      add(start, end, 'unquoted_report_clause');
    }

    for (final regex in [..._formulas, _inflectedDirectQuestion]) {
      for (final m in regex.allMatches(text)) {
        final value = m[1]!;
        final start = m.start + m[0]!.lastIndexOf(value);
        offer(
          start,
          start + value.length,
          regex == _inflectedDirectQuestion ? 3 : 2,
        );
      }
    }
    for (final m in _introducesUnquotedWords.allMatches(text)) {
      final end = _speech.after(text, m.end)?.end;
      if (end != null &&
          text.startsWith('我', m.end) &&
          _firstPerson.hasMatch(text.substring(m.end, end))) {
        offer(m.end, end);
      }
    }
    var boundary = 0;
    for (final m in _unquotedSpeechAside.allMatches(text)) {
      if (clashes(m.start, m.start + 1)) continue;
      final after = text.from(m.end, 150).replaceFirst(_trimAside, '');
      if (after.isEmpty &&
              '：:'.contains(text.trimRight().substring(right - 1)) ||
          after.isNotEmpty && _quote.hasMatch(after[0])) {
        continue;
      }
      while (true) {
        final stop = _speech.after(text, boundary);
        if (stop == null || stop.end > m.start) break;
        boundary = stop.end;
      }
      final front = text.substring(boundary, m.start);
      final personal = _utterance.hasMatch(front);
      if (personal || _independentJudgment.entire(front.trim()) != null) {
        offer(boundary, m.start + 1);
      }
      if (m.end == text.length || !',，:：'.contains(text[m.end])) continue;
      final start = m.end + 1;
      final end = _speech.after(text, start)?.end;
      if (end == null) continue;
      final reply = text.substring(start, end);
      if (_speakingAside.hasMatch(reply) ||
          front.length >= 3 &&
              front.length <= 40 &&
              (reply.startsWith('就是') ||
                  front.length >= 4 &&
                      personal &&
                      reply.startsWith(front.substring(0, 2)))) {
        offer(start, end);
      }
    }
  }
}

void _verse(List<_Paragraph> ps, int i) {
  if (i + 1 >= ps.length) return;
  final lead = ps[i].text.trimRight();
  final first = ps[i + 1];
  final meter = _performedVerseLine.entire(first.content);
  if (meter != null &&
      _countedCoupletIntro.hasMatch(lead) &&
      meter[1]!.length == meter[2]!.length) {
    first.whole();
  }
  final report = lead.before(lead.length, 95);
  final lament = _lamentIntro.hasMatch(report);
  final actor = _quotedTurnBeforeVerse.firstMatch(report)?[1];
  if (meter != null &&
      (lament || actor != null && _citedVerseSource.entire(actor) == null) &&
      i + 2 < ps.length &&
      _performedVerseLine.entire(ps[i + 2].content) != null) {
    var j = i + 1;
    while (j < ps.length && _stanzaLine.entire(ps[j].content) != null) {
      j++;
    }
    if (j >= i + 3 &&
        j < ps.length &&
        (lament ? _lamentEnded : _reportedVerseReply).hasMatch(
          ps[j].text.trimLeft(),
        )) {
      final block = ps.getRange(i + 1, j);
      if (block.every((p) => !p.clashes(p.left, p.right))) {
        for (final p in block) {
          p.whole();
        }
      }
    }
  }
  if (!_performedVerseIntro.hasMatch(lead) || i + 2 >= ps.length) return;
  if (meter == null) {
    final left = _verseFirstLine.entire(first.content)?[1];
    final right = _verseLastLine.entire(ps[i + 2].content)?[1];
    if (left != null &&
        right != null &&
        (left.length - right.length).abs() <= 2) {
      first.whole();
      ps[i + 2].whole();
    }
    return;
  }
  var j = i + 2;
  for (; j < math.min(i + 17, ps.length); j++) {
    final other = _performedVerseLine.entire(ps[j].content);
    if (other == null ||
        other[1]!.length != meter[1]!.length ||
        other[2]!.length != meter[2]!.length) {
      break;
    }
  }
  if (j >= i + 3) {
    for (final p in ps.getRange(i + 1, j)) {
      p.whole();
    }
  }
}

bool _silentListener(List<_Paragraph> ps, int i) {
  if (i == 0 || _standaloneInnerQuestion.entire(ps[i].content) == null) {
    return false;
  }
  final listener = _namedSilentLine.entire(unicode.nfkc(ps[i - 1].content))?[1];
  if (listener == null) return false;
  for (final p in ps.getRange(i + 1, math.min(i + 5, ps.length))) {
    final reply = unicode.nfkc(p.text);
    final name = reply.lastIndexOf(listener);
    if (name < 0) continue;
    final lead = reply
        .from(name + listener.length, 35)
        .split(_quotedStartAnywhere)
        .first;
    if (_transmittedReply.hasMatch(lead)) return true;
  }
  return false;
}

final _quotedStartAnywhere = RegExp('[“「]');
final _quotedEndAnywhere = RegExp('[”」』]');

List<StoryCandidate> storyboardCandidates(
  String text,
  Iterable<(int, int)> quoted,
) {
  final ps = [
    for (final match in _paragraphs.allMatches(text))
      if (match[0]!.trim().isNotEmpty) _Paragraph(match.start, match[0]!),
  ];
  final result = <StoryCandidate>[];
  final classical = _classicalIntro.allMatches(text).take(3).length == 3;
  var ix = 0;
  for (final (a, b) in quoted) {
    while (ix < ps.length && ps[ix].offset + ps[ix].text.length <= a) {
      ix++;
    }
    var kind = 'quote';
    if (ix < ps.length) {
      final prefix = text.before(a, 60).trimRight();
      if (_collectiveSilentPrayerCue.hasMatch(prefix) ||
          _firstPersonThoughtIntro.hasMatch(prefix) ||
          _thoughtIntro.hasMatch(prefix) &&
              _thoughtIntro.allMatches(prefix).last.end == prefix.length) {
        kind = _thought;
      }
    }
    result.add((start: a, end: b, kind: kind));
    for (var j = ix; j < ps.length && ps[j].offset < b; j++) {
      final p = ps[j];
      p.quotes.add((
        math.max(a - p.offset, 0),
        math.min(b - p.offset, p.text.length),
      ));
    }
  }
  for (final (i, p) in ps.indexed) {
    final line = p.text;
    final content = p.content;
    final before = i == 0 ? '' : ps[i - 1].text.trimRight();
    final after = i + 1 == ps.length ? '' : ps[i + 1].text.trimLeft();
    if (content.length >= 15 &&
        content.length <= 700 &&
        _order.hasMatch(content) &&
        !_quote.hasMatch(content) &&
        _rulerFirstPerson.hasMatch(content) &&
        _decreeHeardByAudience.hasMatch(after.from(0, 75)) &&
        _publiclyAnnouncesOrder.entire(
              before.substring(before.lastIndexOf('。') + 1).trimLeft(),
            ) !=
            null) {
      p.whole();
    }
    if (_fullWidthThought.entire(content) != null &&
        _parentheticalThoughtAttribution.hasMatch(after)) {
      p.whole(_thought);
    }
    _verse(ps, i);
    p._mental();
    if (content.length <= 90 &&
        _standaloneLaugh.entire(content) != null &&
        (i >= 3 &&
                ps[i - 1].fullyQuoted &&
                ps[i - 2].fullyQuoted &&
                ps
                    .getRange(math.max(0, i - 5), i - 2)
                    .any(
                      (q) => _announcedSpeaking.hasMatch(q.text.trimRight()),
                    ) ||
            _peopleLaughingTogether.hasMatch(
              before.before(before.length, 100),
            ) ||
            _peopleLaughingTogether.hasMatch(after.from(0, 85)))) {
      p.whole(_group);
    }
    if (_latinLetter.hasMatch(line)) {
      for (final m in _groupPhoneticRecital.allMatches(line)) {
        p.capture(m, _group);
      }
    }
    final call = _repeatedAnimalImitation.firstMatch(content);
    if (call != null &&
        _actuallyCalledByPeople.hasMatch(content.substring(call.end))) {
      p.add(p.left, p.left + call.end, _group);
    }
    for (final bracket in _spokenBracket.allMatches(line)) {
      final context =
          before.before(before.length, 80) +
          line.before(bracket.start, 65) +
          line.from(bracket.end, 60);
      if (_mediumCue.hasMatch(context) && _vocalCue.hasMatch(context)) {
        p.add(bracket.start, bracket.end, 'spoken_bracket');
      }
    }
    if (_leadCue.hasMatch(before) || _tailCue.hasMatch(after)) {
      final turn = _dashTurn.firstMatch(content);
      if (turn != null) p.add(p.left + turn.end, p.right, _voice);
    }
    final laughter = _repeatedLaughterSpoken.firstMatch(line);
    if (laughter != null) p.capture(laughter, _voice);
    for (final m in _shortReactionMadeAloud.allMatches(line)) {
      p.capture(m, _voice);
    }
    p._reflection(laughter?.start);
    if (!classical ||
        i + 1 < ps.length ||
        !_classicalEpilogue.hasMatch(content)) {
      p._colonSpeech(classical);
    }
    p._reports();
    if (_silentListener(ps, i)) p.whole(_thought);
    for (final r in p.found) {
      result.add((
        start: p.offset + r.start,
        end: p.offset + r.end,
        kind: r.kind,
      ));
    }
  }
  return result..sort((a, b) => a.start.compareTo(b.start));
}

// A quotation embedded in an oral account is a separate turn only when
// the nearby verb introduces speech. Book citations stay with the reader.
final _elidedWord = RegExp(
  r"['‘’](?:m|em|tis|twas|twere|twill|cause|cos|bout|round|til|neath)\b(?!['’])",
  caseSensitive: false,
);
final _nestedMark = RegExp('[“”‘’「」『』]');
final _foreignPhrase = RegExp(
  r'^(?:[\p{Script=Latin}\p{M}\p{P} ]+|[\p{Script=Cyrillic}\p{M}\p{P} ]+|[\p{Script=Greek}\p{M}\p{P} ]+|[\p{Script=Arabic}\p{M}\p{P} ]+|[\p{Script=Hangul}\p{M}\p{P} ]+|[\p{Script=Hiragana}\p{Script=Katakana}\p{M}\p{P} ]+|[\p{Script=Devanagari}\p{M}\p{P} ]+)$',
  unicode: true,
);
final _letter = RegExp(r'\p{L}', unicode: true);
final _asideSpace = RegExp(r'[ 　,，]+$');

int? translationBoundary(String text, int start, int end) {
  final prefix = text.substring(start, end);
  final aside = _translatorAside.firstMatch(prefix);
  if (aside == null) return null;
  final original = prefix
      .substring(0, aside.start)
      .replaceFirst(_asideSpace, '');
  return _foreignPhrase.hasMatch(original) &&
          _letter.allMatches(original).take(2).length == 2
      ? start + original.length
      : null;
}

bool isElidedWord(String text, int index) {
  if (_elidedWord.matchAsPrefix(text, index) == null) return false;
  final lead = text.before(index, 48).trimRight();
  if (lead.isEmpty ||
      '：:，。！？'.contains(lead[lead.length - 1]) ||
      _leadCue.hasMatch(lead)) {
    final close = text[index] == "'" ? "'" : '’';
    final next = text.from(index + 1, 300);
    if (next.contains(close) &&
        !next.substring(0, next.indexOf(close)).contains('\n')) {
      return false;
    }
  }
  return true;
}

({int end, List<(int, int)> turns})? oralAccount(String text, int start) {
  final mark = text[start];
  if (mark != '「' && mark != '“') return null;
  final cue = text.before(start, 34);
  final announced = _retellsStoryOutLoud.hasMatch(cue);
  if (!announced && !_resumesOralAccount.hasMatch(text.before(start, 170))) {
    return null;
  }
  final close = mark == '「' ? '」' : '”';
  final inner = mark == '「' ? '『' : '‘';
  final innerClose = mark == '「' ? '』' : '’';
  final line = text.from(start, 12000).split('\n').first;
  final turns = <_Range>[];
  bool reported(int i, int width) {
    final before = line.before(i, width);
    return _spokenTurnWithinAccount.hasMatch(before) &&
        !_citesWrittenWords.hasMatch(before);
  }

  final marks = _nestedMark.allMatches(line, 1).toList();
  if (marks.isEmpty || marks.first[0] == close) return null;
  int? pending;
  for (final m in marks) {
    if (m[0] == mark) break;
    if (m[0] == close) {
      if (pending == null && turns.isNotEmpty) {
        return (end: start + m.end, turns: turns);
      }
      break;
    }
    if (m[0] == inner) {
      if (pending != null) break;
      pending = m.start;
    } else if (m[0] == innerClose && pending != null) {
      if (m.start <= pending + 1) break;
      if (reported(pending, 42) &&
          hasSpeech(line.substring(pending + 1, m.start))) {
        turns.add((start + pending, start + m.end));
      }
      pending = null;
    }
  }
  if (!announced) return null;
  if (mark == '「' &&
      marks.length >= 5 &&
      marks.take(5).map((e) => e[0]).join() == '『」『』」') {
    final a = marks[0], b = marks[1], c = marks[2], d = marks[3], e = marks[4];
    final first = line.before(a.start, 38),
        second = line.substring(b.end, c.start);
    if (a.start >= 5 &&
        a.start <= 460 &&
        b.start - a.start >= 2 &&
        b.start - a.start <= 200 &&
        c.start - b.start >= 3 &&
        c.start - b.start <= 45 &&
        d.start - c.start >= 2 &&
        d.start - c.start <= 220 &&
        e.start - d.start >= 2 &&
        e.start - d.start <= 220 &&
        [first, second].every(
          (s) =>
              _nestedSpokenReport.hasMatch(s) &&
              !_citesWrittenWords.hasMatch(s),
        )) {
      return (
        end: start + e.end,
        turns: [
          (start + a.start, start + b.end),
          (start + c.start, start + d.end),
        ],
      );
    }
  }
  if (marks.length < 3 || marks[0][0] != mark) return null;
  final a = marks[0], b = marks[1], c = marks[2];
  if (a.start >= 8 &&
      a.start <= 460 &&
      reported(a.start, 42) &&
      b.start - a.start >= 3 &&
      b.start - a.start <= 220 &&
      b[0] != mark &&
      _terminal.hasMatch(line[b.start - 1]) &&
      c.start - b.end >= 4 &&
      c.start - b.end <= 120 &&
      c[0] == close &&
      _storytellerReflectsAfterQuote.matchAsPrefix(line, b.end) != null) {
    return (end: start + c.end, turns: [(start + a.start, start + b.end)]);
  }
  if (mark != '“' || _oralStoryOpening.matchAsPrefix(line, 1) == null) {
    return null;
  }
  turns.clear();
  pending = null;
  for (final m in marks) {
    if (m[0] == mark) {
      if (pending != null || !reported(m.start, 20)) return null;
      pending = m.start;
    } else if (m[0] == close) {
      if (pending == null) {
        return turns.length >= 2 ? (end: start + m.end, turns: turns) : null;
      }
      if (m.start <= pending + 1) return null;
      turns.add((start + pending, start + m.end));
      pending = null;
    }
  }
  return null;
}
