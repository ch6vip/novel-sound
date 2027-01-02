import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_context_budget.dart';
import 'package:fqapp/services/reader_ai_features.dart';

void main() {
  test('NG weighted estimate includes CJK whitespace and message overhead', () {
    expect(estimateAiTextTokens('中文かな한글'), 6);
    expect(estimateAiTextTokens('abcd'), 1);
    expect(estimateAiTextTokens('    '), 1);
    expect(
      estimateAiMessagesTokens([
        {'role': 'user', 'content': '中文'},
      ]),
      greaterThan(14),
    );
  });
  test(
    'prefix boundaries preserve supplementary characters and full coverage',
    () {
      const source = '中🌙文𠀀abcd';
      var cursor = 0;
      final parts = <String>[];
      while (cursor < source.length) {
        final end = aiTextPrefixEnd(source, cursor, 2);
        expect(end, greaterThan(cursor));
        final part = source.substring(cursor, end);
        expect(estimateAiTextTokens(part), lessThanOrEqualTo(2));
        expect(part.runes, isNot(contains(0xfffd)));
        parts.add(part);
        cursor = end;
      }
      expect(parts.join(), source);
    },
  );
  test('route budget is bounded and survives serialization', () {
    final route = ReaderAiFeatureRoute.fromJson({
      'contextWindow': 64000,
      'outputTokenLimit': 4096,
    });
    final reopened = ReaderAiFeatureRoute.fromJson(route.toJson());
    expect(reopened.contextWindow, 64000);
    expect(reopened.contextBudget.output(16384), 4096);
    expect(reopened.contextBudget.input(4096), 59392);
    expect(ReaderAiFeatureRoute.fromJson({}).contextWindow, 32000);
    expect(
      ReaderAiFeatureRoute.fromJson({'contextWindow': -1}).contextWindow,
      2048,
    );
  });
}
