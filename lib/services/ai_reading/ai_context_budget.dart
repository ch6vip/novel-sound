import 'dart:convert';
import 'dart:math' as math;

/// NG's weighted estimate is a planning aid. A provider's tokenizer may differ.
int estimateAiTextTokens(String text) {
  var units = 0.0;
  for (final rune in text.runes) {
    final cjk =
        rune >= 0x3400 && rune <= 0x9fff ||
        rune >= 0xf900 && rune <= 0xfaff ||
        rune >= 0x3040 && rune <= 0x30ff ||
        rune >= 0xac00 && rune <= 0xd7af ||
        rune >= 0x20000 && rune <= 0x323af;
    units += cjk
        ? 1
        : String.fromCharCode(rune).trim().isEmpty
        ? .15
        : .25;
  }
  return math.max(1, units.ceil());
}

int estimateAiMessagesTokens(List<Map<String, String>> messages) =>
    messages.fold(
      0,
      (sum, message) => sum + estimateAiTextTokens(jsonEncode(message)) + 12,
    );

/// Return a UTF-16 boundary with a token estimate within [maximumTokens].
int aiTextPrefixEnd(String text, int start, int maximumTokens) {
  if (maximumTokens < 1) return start;
  var low = start, high = text.length;
  while (low < high) {
    final mid = (low + high + 1) ~/ 2;
    if (estimateAiTextTokens(text.substring(start, mid)) <= maximumTokens) {
      low = mid;
    } else {
      high = mid - 1;
    }
  }
  if (low < text.length &&
      low > start &&
      (text.codeUnitAt(low) & 0xfc00) == 0xdc00) {
    low--;
  }
  return low;
}

class AiContextBudget {
  const AiContextBudget({this.contextWindow = 32000, this.outputLimit = 16384});
  final int contextWindow, outputLimit;
  int output(int requested) =>
      math.min(requested, math.min(outputLimit, contextWindow ~/ 2));
  int input(int outputTokens) => contextWindow - outputTokens - 512;

  bool fits(String instruction, String source, int outputTokens) =>
      estimateAiMessagesTokens([
        {'role': 'system', 'content': instruction},
        {'role': 'user', 'content': source},
      ]) <=
      input(outputTokens);

  void requireFits(String instruction, String source, int outputTokens) {
    if (!fits(instruction, source, outputTokens)) {
      throw const FormatException('资料超过配置的模型上下文窗口，请提高正确的窗口设置或缩短资料');
    }
  }
}
