import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/audio_time_track.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/text_replacement_engine.dart';

void main() {
  const title = '第一章';
  ChapterContent content(List<ChapterBlock> blocks) =>
      ChapterContent(blocks: blocks);
  TextReplacementResult identity(ChapterContent source) =>
      TextReplacementResult(
        source: source,
        content: source,
        snapshotRevision: 0,
      );
  AudioSyncPoint point({
    int para = 2,
    int offset = 0,
    String chapterId = 'novel-1',
    int time = 15000,
    int? element,
    int? elementOffset,
  }) => AudioSyncPoint(
    startTime: time,
    startPara: para,
    startParaOff: offset,
    endPara: para,
    endParaOff: 7,
    novelItemId: chapterId,
    startElementIndex: element,
    startElementOffset: elementOffset,
  );

  test(
    'marked paragraphs skip the duplicate title and preserve punctuation',
    () {
      final source = content([
        const ChapterParagraph(title),
        const ChapterParagraph('山风吹过窗边。', paraIndex: 1),
        const ChapterParagraph('桌上的纸页轻轻翻动。', paraIndex: 2),
      ]);
      expect(
        audioReadAloudStartOffset(
          display: identity(source),
          chapterTitle: title,
          point: point(offset: 3),
        ),
        title.length + 1 + '山风吹过窗边。'.length + 1 + 3,
      );
    },
  );

  test('replacement maps source offsets into the actual speech text', () {
    final source = content([
      const ChapterParagraph('甲乙丙丁', paraIndex: 1),
      const ChapterParagraph('山风吹过窗边。', paraIndex: 2),
    ]);
    final display = TextReplacementResult(
      source: source,
      content: content([
        const ChapterParagraph('甲很长的替换丙丁', paraIndex: 1),
        source.blocks[1],
      ]),
      snapshotRevision: 1,
      paragraphMaps: {
        0: TextOffsetMap.fromSegments(4, 8, [
          (start: 1, end: 2, outputStart: 1, outputEnd: 6),
        ]),
      },
    );
    expect(
      audioReadAloudStartOffset(
        display: display,
        chapterTitle: title,
        point: point(para: 1, offset: 2),
      ),
      title.length + 1 + 6,
    );
    expect(
      audioReadAloudStartOffset(
        display: display,
        chapterTitle: title,
        point: point(),
      ),
      title.length + 1 + '甲很长的替换丙丁'.length + 1,
    );
  });

  test('inline element coordinates use the same convention as the reader', () {
    final source = content([
      const ChapterParagraph(
        '前面文字目标句子',
        paraIndex: 2,
        blkSpans: [
          ChapterBlkSpan(
            elementIndex: 5,
            start: 4,
            length: 4,
            startOffsetInPara: 4,
          ),
        ],
      ),
    ]);
    expect(
      audioReadAloudStartOffset(
        display: identity(source),
        chapterTitle: title,
        point: point(element: 5, elementOffset: 2),
      ),
      title.length + 1 + 6,
    );
  });

  test('missing paragraph ids and stale offsets never fabricate a match', () {
    final source = content([const ChapterParagraph('山风吹过窗边。', paraIndex: 1)]);
    expect(
      audioReadAloudStartOffset(
        display: identity(source),
        chapterTitle: title,
        point: point(),
      ),
      isNull,
    );
    expect(
      audioReadAloudStartOffset(
        display: identity(source),
        chapterTitle: title,
        point: point(para: 1, offset: 90),
      ),
      isNull,
    );
  });

  test(
    'reverse mapping isolates overlapping paragraph ids across chapters',
    () {
      final source = content([
        const ChapterParagraph('山风吹过窗边。', paraIndex: 1),
        const ChapterParagraph('桌上的纸页轻轻翻动。', paraIndex: 2),
      ]);
      final track = AudioTimeTrack([
        point(chapterId: 'novel-1', time: 15000),
        point(chapterId: 'novel-2', time: 45000),
      ]);
      final offset = title.length + 1 + '山风吹过窗边。'.length + 1;
      expect(
        audioReadAloudPositionForSource(
          content: source,
          chapterTitle: title,
          sourceOffset: offset,
          novelChapterId: 'novel-2',
          track: track,
        ),
        const Duration(seconds: 45),
      );
      expect(
        audioReadAloudPositionForSource(
          content: source,
          chapterTitle: title,
          sourceOffset: offset,
          novelChapterId: 'novel-3',
          track: track,
        ),
        isNull,
      );
    },
  );

  test('unmarked text uses zero-based body ordinal and omits the heading', () {
    final source = content([
      const ChapterParagraph(title),
      const ChapterParagraph('甲乙'),
      const ChapterParagraph('丙丁'),
    ]);
    expect(
      audioReadAloudStartOffset(
        display: identity(source),
        chapterTitle: title,
        point: point(para: 1, offset: 1),
      ),
      title.length + 1 + 2 + 1 + 1,
    );
  });
}
