/// Sentence-level 句高亮 ranges for the system TTS reader wash.
///
/// The reader used to paint a whole utterance piece (up to 300 characters, so
/// three to six paragraphs) because that was the only range the player could
/// report. Engines that implement `onRangeStart` advance the offset word by
/// word, so the wash can follow the single sentence under the voice instead —
/// these helpers find that sentence and stay inside the piece.
// Note: .agents/notes/implemented/feature/2026-10-15-system-tts.md
library;

/// Characters that end a Chinese sentence. Deliberately the same set the
/// player uses when it backs a piece off to a sentence boundary, so a
/// sentence-level highlight can never straddle two pieces.
const String _sentenceEnders = '。！？!?；;\n';

/// Closing marks that belong to the sentence they follow (`。」`、`！”`).
const String _sentenceTrailers = '」』”’"\'）)》〉】';

/// The range the reader paints for the 句高亮.
///
/// [precise] says the engine reports word-level ranges, which is what lets the
/// wash follow the voice. Silent engines keep the whole piece: a frozen offset
/// would pin the highlight to the piece's first sentence until it ended.
///
/// Returns null before the first piece, when there is nothing to paint.
({int start, int end})? sentenceHighlightRange(
  String text, {
  required int offset,
  required int pieceStart,
  required int pieceEnd,
  required bool precise,
}) {
  if (pieceEnd <= pieceStart) return null;
  final piece = (start: pieceStart, end: pieceEnd);
  if (!precise) return piece;
  return sentenceRangeAt(text, offset, lower: pieceStart, upper: pieceEnd) ??
      piece;
}

// Historical dialogue IDs are indexed by the 1.0.209 slices. Even a
// punctuation-only slice counts here. Never use this for speech scheduling.
({int start, int end})? legacyDialogueRange(
  String text,
  int cursor, {
  required int maxLength,
}) {
  var start = cursor.clamp(0, text.length).toInt();
  // The previous slice already spoke its trailing break; a lone '\n' would
  // otherwise become an utterance of its own.
  while (start < text.length && text[start].trim().isEmpty) {
    start++;
  }
  if (start >= text.length) return null;
  final limit = start + maxLength;
  var end = start;
  while (end < text.length &&
      end < limit &&
      !_sentenceEnders.contains(text[end])) {
    end++;
  }
  if (end < text.length && _sentenceEnders.contains(text[end])) {
    end++;
    // Closing marks belong to the sentence they end, so `」` is never the first
    // character of the next utterance.
    while (end < text.length && _sentenceTrailers.contains(text[end])) {
      end++;
    }
  }
  if (end > start && end < text.length) {
    final unit = text.codeUnitAt(end);
    if (unit >= 0xdc00 && unit <= 0xdfff) end--;
  }
  if (end <= start) return null;
  return (start: start, end: end);
}

final _spokenUnit = RegExp(r'[\p{L}\p{N}]', unicode: true);
final _silentControls = RegExp(
  r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x9F\u200B\u200E\u200F\u202A-\u202E\u2060\u2066-\u2069\uFEFF]',
);

bool hasSpeech(String text) => _spokenUnit.hasMatch(text);

/// Preserve engine range offsets by replacing each BMP control in place.
String speechInput(String text) => text.replaceAll(_silentControls, ' ');

int lastSpeechOffset(String text) {
  for (int i = text.length - 1; i >= 0; i--) {
    if (_low(text.codeUnitAt(i)) && i > 0) i--;
    if (_spokenUnit.matchAsPrefix(text, i) != null) return i;
  }
  return -1;
}

bool _low(int u) => u >= 0xdc00 && u <= 0xdfff;

/// Select an audible slice in original UTF-16 coordinates. Do not consume
/// the next line's opening quote as the previous line's closing quote.
({int start, int end})? nextSentenceRange(
  String text,
  int cursor, {
  required int maxLength,
  int trailerAllowance = 0,
}) {
  if (maxLength < 2) throw ArgumentError.value(maxLength, 'maxLength');
  var start = cursor.clamp(0, text.length);
  if (start > 0 && start < text.length && _low(text.codeUnitAt(start))) start--;
  while (start < text.length) {
    while (start < text.length && text[start].trim().isEmpty) {
      start++;
    }
    if (start == text.length) return null;
    final limit = (start + maxLength).clamp(start, text.length);
    var end = start;
    var soft = start;
    while (end < limit && !_sentenceEnders.contains(text[end])) {
      if ('，,、：: '.contains(text[end])) soft = end + 1;
      end++;
    }
    // File synthesis uses a soft sentence target below its native cap.
    // Direct engines keep their strict advertised length.
    if (end < limit ||
        (end < text.length &&
            trailerAllowance > 0 &&
            _sentenceEnders.contains(text[end]))) {
      end = _afterTerminator(
        text,
        end,
        (limit + trailerAllowance).clamp(limit, text.length),
      );
    } else if (end < text.length) {
      if (soft - start > maxLength ~/ 2) end = soft;
      if (_low(text.codeUnitAt(end))) end--;
    }
    if (hasSpeech(text.substring(start, end))) return (start: start, end: end);
    start = end;
  }
  return null;
}

/// The sentence around [offset], clamped to `[lower, upper)`.
///
/// [offset] is a character index into the piece being spoken. Returns null
/// when `[lower, upper)` holds no text.
({int start, int end})? sentenceRangeAt(
  String text,
  int offset, {
  required int lower,
  required int upper,
}) {
  final from = lower.clamp(0, text.length).toInt();
  final to = upper.clamp(from, text.length).toInt();
  if (to <= from) return null;
  final at = offset.clamp(from, to - 1).toInt();
  // Scan only the current utterance. A range callback on a closing quote
  // or repeated punctuation still belongs to the preceding words.
  var start = from;
  while (start < to) {
    var end = start;
    while (end < to && !_sentenceEnders.contains(text[end])) {
      end++;
    }
    end = _afterTerminator(text, end, to);
    if (at < end) return (start: start, end: end);
    start = end;
    while (start < at && text[start].trim().isEmpty) {
      start++;
    }
  }
  return null;
}

int _afterTerminator(String text, int end, int limit) {
  if (end == limit) return end;
  if (text[end] == '\n') return end + 1;
  while (end < limit &&
      text[end] != '\n' &&
      (_sentenceEnders.contains(text[end]) ||
          _sentenceTrailers.contains(text[end]))) {
    end++;
  }
  return end;
}

bool isSpeechTrailer(String text) => text
    .split('')
    .every((c) => _sentenceEnders.contains(c) || _sentenceTrailers.contains(c));
