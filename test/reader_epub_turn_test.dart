import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:fqapp/widgets/reader/reader_page_curl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/widgets/reader/reader_epub_surface.dart';

class _Controller extends ReaderEpubController {
  final calls = <String>[];

  @override
  Future<void> nextPage() async => calls.add('next');

  @override
  Future<void> previousPage() async => calls.add('previous');
}

class _InterruptedTurn extends ReaderEpubController {
  _InterruptedTurn(this.code);
  final String code;

  @override
  Future<void> nextPage() async => throw PlatformException(code: code);
}

void main() {
  testWidgets(
    'native fold continues into both bars and restores controls after rollback',
    (tester) async {
      final fold = ValueNotifier<ReaderEpubFoldFrame?>(null);
      final key = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              for (final header in [true, false])
                ReaderEpubChrome(
                  fold: fold,
                  header: header,
                  paper: const Color(0xffeeeeee),
                  copy: (target) => Text(
                    target == null ? 'current' : 'page ${target.pageIndex + 1}',
                  ),
                  child: SizedBox(
                    key: header ? key : null,
                    width: 320,
                    height: 36,
                  ),
                ),
            ],
          ),
        ),
      );
      final original = key.currentContext;
      expect(find.byType(ReaderPageCurl), findsNothing);
      fold.value = (
        forward: true,
        top: .75,
        bottom: .5,
        slope: -.2,
        destination: (pageIndex: 1, pageCount: 5, offset: 20),
      );
      await tester.pump();
      final curls = tester.widgetList<ReaderPageCurl>(
        find.byType(ReaderPageCurl),
      );
      expect(curls.map((item) => item.progress), [.5, .5]);
      expect(find.text('page 2'), findsNWidgets(2));
      for (final curl in curls) {
        final geo = ReaderPageCurlGeometry(
          size: const Size(320, 36),
          progress: curl.progress,
          forward: curl.forward,
          continuation: curl.continuation,
        );
        expect((geo.foldBottom.dx - geo.foldTop.dx) / 36, closeTo(-.2, .0001));
        if (curl.continuation!.header) {
          expect(geo.foldBottom.dx, 240);
        } else {
          expect(geo.foldTop.dx, 160);
        }
      }
      expect(key.currentContext, same(original));
      fold.value = (
        forward: false,
        top: .375,
        bottom: .375,
        slope: 0,
        destination: null,
      );
      await tester.pump();
      for (final curl in tester.widgetList<ReaderPageCurl>(
        find.byType(ReaderPageCurl),
      )) {
        expect(curl.forward, isFalse);
        expect(find.text('page 2'), findsNothing);
        expect(curl.progress, .375);
      }
      fold.value = null;
      await tester.pump();
      expect(find.byType(ReaderPageCurl), findsNothing);
      expect(key.currentContext, same(original));
    },
  );

  test(
    'changing or closing a document cancels only its obsolete turn',
    () async {
      Future<void> turn(String code) => _InterruptedTurn(code).turnPage(
        1,
        position: null,
        paged: true,
        automatic: false,
        onBoundary: () async =>
            fail('Cancelled turn retried at the chapter edge'),
      );
      for (final code in ['SUPERSEDED', 'STALE_DOCUMENT', 'CLOSED']) {
        await expectLater(turn(code), completes);
      }
      await expectLater(
        turn('NAVIGATION_TIMEOUT'),
        throwsA(isA<PlatformException>()),
      );
    },
  );

  for (final direction in [-1, 1]) {
    final edge = ReaderEpubPosition.fromJson({
      'pageIndex': direction < 0 ? 0 : 4,
      'pageCount': 5,
      'scroll': direction < 0 ? 0 : 800,
      'maxScroll': 800,
    });

    test(
      'manual paged turn $direction requests a native boundary snapshot',
      () async {
        final controller = _Controller();
        await controller.turnPage(
          direction,
          position: edge,
          paged: true,
          automatic: false,
          onBoundary: () async => fail('Skipped the outgoing page snapshot'),
        );
        expect(controller.calls, [direction < 0 ? 'previous' : 'next']);
      },
    );

    test(
      'scroll and automatic turn $direction wait for chapter loading',
      () async {
        for (final paged in [false, true]) {
          final controller = _Controller();
          final chapter = Completer<void>();
          var finished = false;
          final turn = controller
              .turnPage(
                direction,
                position: edge,
                paged: paged,
                automatic: paged,
                onBoundary: () => chapter.future,
              )
              .then((_) => finished = true);
          await Future<void>.delayed(Duration.zero);
          expect(finished, isFalse);
          expect(controller.calls, isEmpty);
          chapter.complete();
          await turn;
          expect(finished, isTrue);
        }
      },
    );
  }
}
