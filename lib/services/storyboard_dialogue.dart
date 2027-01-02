import 'narration_sentence.dart';
import 'storyboard_candidates.dart';

typedef DialogueLine = ({int start, int end, String suggested});

final _speaker = RegExp(
  r'(?:^|[。？！\n，：；])\s*([\u4e00-\u9fff]{2,4}?)(?:轻声|低声|笑着|冷冷地|大声)?(?:说道|问道|答道|喊道|笑道|道|说|问|答)[：:，,]?\s*$',
);
final _legacy = RegExp(r'“[^”\n]+”|「[^」\n]+」|『[^』\n]+』|"[^"\n]+"');
final _word = RegExp(r'[\p{Script=Latin}\p{N}]', unicode: true);
final _report = RegExp(
  r'\s+(?:[\p{L}.]+\s+){0,3}(?:said|asked|answered|replied|cried|called|added|whispered|shouted)\b',
  unicode: true,
  caseSensitive: false,
);

// Like StoryboardEnglishQuotes, distinguish a possessive inside a turn from
// a closing mark before a speech verb. Never search beyond this paragraph.
bool _possessive(String text, int i, String close) {
  if (text[i - 1].toLowerCase() != 's' ||
      i + 1 >= text.length ||
      text[i + 1].trim().isNotEmpty ||
      _report.matchAsPrefix(text, i + 1) != null) {
    return false;
  }
  final limit = (i + 12000).clamp(0, text.length);
  for (var j = i + 1; j < limit; j++) {
    final c = text[j];
    if (c == '\n' || c == '\r' || c == '‘') return false;
    if (c != close) continue;
    if (text[j - 1].trim().isEmpty) return false;
    if (j + 1 == text.length || !_word.hasMatch(text[j + 1])) return true;
  }
  return false;
}

const _pairs = {'“': '”', '「': '」', '『': '』', '"': '"', '‘': '’', "'": "'"};
final _bookTitle = RegExp(
  r'"[\p{Lu}][\p{L}\p{M}\p{N} &’:\x27-]{1,58}"',
  unicode: true,
);
final _titleLead = RegExp(
  r'\b(?:called|titled|entitled|named)\s+$',
  caseSensitive: false,
);
final _reportBefore = RegExp(r'(?:[说說问問答喊叫讲講笑]道?|(?<!知)道|曰)[：:]\s*$');
final _sceneBreak = RegExp(r'^(?:[.…*－—–·]{2,}|[◆◇※]+)\s*(?:[\r\n]|$)');
final _englishLower = RegExp('[a-z]');

/// Keep coordinates in the original UTF-16 string. A repeated opening mark at
/// the beginning of a paragraph can continue the previous speaker's turn.
Iterable<(int, int)> _spans(
  String text,
  bool forGeneration, {
  int? maximumSpan = 12000,
}) sync* {
  int? start;
  var opener = '';
  var paragraphStart = true;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (c == '\n' || c == '\r') {
      paragraphStart = true;
      continue;
    }
    if (paragraphStart && c.trim().isEmpty) continue;
    final first = paragraphStart;
    paragraphStart = false;
    if (start != null && maximumSpan != null && i - start > maximumSpan) {
      start = null;
    }
    if (forGeneration && start != null) {
      if (first &&
          _sceneBreak.hasMatch(
            text.substring(i, (i + 64).clamp(i, text.length)),
          )) {
        final end = text.substring(start, i).trimRight().length + start;
        if (end > start + 1) yield (start, end);
        start = null;
        continue;
      }
      if (opener == '"' &&
          c == '"' &&
          _titleLead.hasMatch(text.substring((i - 24).clamp(0, i), i))) {
        final title = _bookTitle.matchAsPrefix(text, i);
        if (title != null) {
          i = title.end - 1;
          continue;
        }
      }
      if (opener == '‘' &&
          i + 1 < text.length &&
          (c == '’' && i == start + 1 && _word.hasMatch(text[i + 1]) ||
              c == '‘' &&
                  text[i - 1].trim().isEmpty &&
                  _englishLower.hasMatch(text[i + 1]))) {
        continue;
      }
      if (c == opener && c != _pairs[opener]) {
        var priorEnd = i;
        while (priorEnd > start && text[priorEnd - 1].trim().isEmpty) {
          priorEnd--;
        }
        if (first && '!?！？'.contains(text[priorEnd - 1])) {
          yield (start, priorEnd);
          start = null;
        } else if (!first &&
            _reportBefore.hasMatch(
              text.substring((priorEnd - 4).clamp(start, priorEnd), priorEnd),
            )) {
          // Only an abandoned turn is searched backwards. These ranges are
          // disjoint, so repeated paragraph openers keep linear scan work.
          var end = priorEnd - 1;
          while (end > start && !'。！？!?…'.contains(text[end])) {
            end--;
          }
          if (end > start) yield (start, end + 1);
          start = null;
        }
      }
    }
    if (forGeneration && start == null && (c == '“' || c == '「')) {
      final account = oralAccount(text, i);
      if (account != null) {
        yield (i, account.turns.first.$1);
        yield* account.turns;
        i = account.end - 1;
        continue;
      }
    }
    if (forGeneration &&
        (c == "'" || c == '’' || c == '‘') &&
        isElidedWord(text, i)) {
      continue;
    }
    if (c == "'" || c == '’') {
      final before = i > 0 && _word.hasMatch(text[i - 1]);
      final after = i + 1 < text.length && _word.hasMatch(text[i + 1]);
      if (before && (after || start == null)) continue;
      if (before && _pairs[opener] == c && _possessive(text, i, c)) continue;
    }
    if (start != null) {
      if (first &&
          c == opener &&
          i + 1 < text.length &&
          text[i + 1].trim().isNotEmpty &&
          !'，。！？,.;:!?'.contains(text[i + 1])) {
        continue;
      }
      if (c == _pairs[opener]) {
        if (i > start + 1) yield (start, i + 1);
        start = null;
        continue;
      }
      if (c != opener || c == _pairs[c]) continue;
      // Unclosed quotation followed by a new opening on the same line.
    }
    if (!_pairs.containsKey(c)) continue;
    if (c == "'" && (i + 1 >= text.length || text[i + 1].trim().isEmpty)) {
      continue;
    }
    opener = c;
    start = i;
  }
  if (forGeneration && start != null && opener != _pairs[opener]) {
    final end = text.trimRight().length;
    if (end > start + 1 &&
        (maximumSpan == null || end - start <= maximumSpan)) {
      yield (start, end);
    }
  }
}

// BasicStoryboardSource.conventionalDashDialogue requires multiple turns and
// attribution nearby, so a single editorial credit cannot trigger speech.
Iterable<(int, int)> _dashTurns(String text) sync* {
  if (!text.contains(RegExp(r'[—–－]{2}'))) return;
  final lead = RegExp(r'^[—–－]{2,}\s*(?=[^—–－……。！？\s])');
  final credit = RegExp(r'^(?:作者|[译譯]者|[编編]者|附[录錄]|摘自|小[说說]完|本文)');
  final intro = RegExp(r'(?:说|說|[问問]|答|[喊叫]|[应應])(?:道|一[声聲])?[：:]\s*$');
  final tag = RegExp(
    r'^(?:[说說][着著]|一[会會][儿兒][，,])?[我他她][^。!?]{0,38}(?:[说說](?:道)?|[问問]道|答道|叫(?:了)?一[声聲]|喊(?:了)?一[声聲])(?:[。！!？?，,：:]|$)',
  );
  final paragraphs = RegExp(r'[^\r\n]+').allMatches(text).toList();
  final turns = <(int, int)>[];
  var last = -2, anchored = 0;
  var adjacent = false;
  for (final (i, paragraph) in paragraphs.indexed) {
    final line = paragraph[0]!.trimRight();
    final marker = lead.firstMatch(line);
    if (marker == null || !'。！？!?….”」'.contains(line[line.length - 1])) {
      continue;
    }
    final words = line.substring(marker.end);
    if (credit.hasMatch(words) || !hasSpeech(words)) continue;
    if ((i > 0 && intro.hasMatch(paragraphs[i - 1][0]!)) ||
        (i + 1 < paragraphs.length &&
            tag.hasMatch(paragraphs[i + 1][0]!.trimLeft()))) {
      anchored++;
    }
    if (last + 1 == i) adjacent = true;
    last = i;
    turns.add((paragraph.start + marker.end, paragraph.start + line.length));
  }
  if (turns.length >= 3 && adjacent && anchored >= 2) yield* turns;
}

/// Generation request windows retain an entire detected turn even when its
/// legacy playback coordinates contain several sentence-sized pieces. The
/// playback scan ceiling must never turn a long dialogue into legal cuts.
List<({int start, int end})> storyboardDialogueSpans(String text) {
  final spans = [..._spans(text, true, maximumSpan: null), ..._dashTurns(text)]
    ..sort((a, b) => a.$1.compareTo(b.$1));
  final result = <({int start, int end})>[];
  for (final (start, end) in spans) {
    if (result.isNotEmpty && start < result.last.end) continue;
    result.add((start: start, end: end));
  }
  return List.unmodifiable(result);
}

List<DialogueLine> storyboardDialogues(
  String text, {
  bool legacy = false,
  bool forGeneration = false,
}) {
  final lines = <DialogueLine>[];
  final spans = legacy
      ? _legacy.allMatches(text).map((m) => (m.start, m.end))
      : ([..._spans(text, forGeneration), ..._dashTurns(text)]
          ..sort((a, b) => a.$1.compareTo(b.$1)));
  for (final (start, stop) in spans) {
    if (lines.isNotEmpty && start < lines.last.end) continue;
    final before = text.substring((start - 32).clamp(0, start), start);
    final name = _speaker.firstMatch(before)?.group(1) ?? '对话';
    var cursor = start;
    while (cursor < stop) {
      final range = legacyDialogueRange(
        text,
        cursor,
        maxLength: (stop - cursor).clamp(2, 300),
      );
      if (range == null || range.start >= stop) break;
      final end = range.end.clamp(range.start + 1, stop);
      // Keep silent turns as boundaries. nextNarrationCue skips them after
      // role segmentation so the following narration starts at its own text.
      lines.add((start: range.start, end: end, suggested: name));
      cursor = end;
    }
  }
  return lines;
}
