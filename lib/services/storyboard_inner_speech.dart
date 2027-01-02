// Port of BasicStoryboardSource's mental speech rules. Keep the strict
// evidence requirements separate from the model's final interpretation.
part of 'storyboard_candidates.dart';

final _privateQuestion = RegExp(
  r'(?:心想|暗想|暗自想)[，,]\s*((?:[难難]道|莫非|怎[么麼]|[为為]什[么麼])[^“”「」！？!?。]{1,80}[？?])',
);

extension _Interior on _Paragraph {
  void _mental() {
    for (final m in _privateQuestion.allMatches(text)) {
      capture(m);
    }
    void offer(int a, int b, int min, int max, [String kind = _thought]) {
      if (b - a >= min &&
          b - a <= max &&
          !_quote.hasMatch(text.substring(a, b))) {
        add(a, b, kind);
      }
    }

    void sentences(RegExp marker, int min, int max) {
      for (final m in marker.allMatches(text)) {
        final end = _sentenceEnd.after(text, m.end)?.end ?? text.length;
        offer(m.end, end, min, max);
      }
    }

    for (final m in _silentDirectQuestion.allMatches(text)) {
      if (_interrogativeInSilentQuestion.hasMatch(m[1]!)) capture(m);
    }
    for (final m in _briefThoughtBeforeSpeaking.allMatches(text)) {
      capture(m);
    }
    _connected();
    final report = _indirectThoughtLead.firstMatch(text);
    if (report != null) {
      final change = _turnsIntoOwnComplaint.after(text, report.end);
      if (change != null &&
          change.start - report.end >= 5 &&
          change.start - report.end <= 84) {
        final stop = RegExp(
          '(?<=[。！？!?…])(?:有[时時]|偶[尔爾])${RegExp.escape(report[1]!)}',
        ).after(text, change.end);
        if (stop != null &&
            _interiorFirstPerson
                    .allMatches(text.substring(change.start, stop.start))
                    .take(2)
                    .length ==
                2) {
          offer(change.start, stop.start, 20, 180);
        }
      }
    }
    for (final m in _silentJudgmentLead.allMatches(text)) {
      final start = m.end;
      var end = _thoughtSentenceStop.after(text, start)?.end ?? text.length;
      if (end - start < 8 || end - start > 170) continue;
      final first = text.substring(start, end);
      if (!_directJudgment.hasMatch(first)) continue;
      if (m[1]!.isEmpty) {
        end =
            _returnsToSpokenReport
                .after(text, start)
                ?.start
                .clamp(start, end) ??
            end;
      } else {
        if (!_presentMomentObligation.hasMatch(text.from(end, 55))) continue;
        end = _thoughtSentenceStop.after(text, end)?.end ?? text.length;
      }
      offer(start, end, 8, 220);
    }
    final qs = _finalQuestions.firstMatch(text);
    if (qs != null &&
        _explicitQuestionWord.hasMatch(qs[1]!) &&
        _explicitQuestionWord.hasMatch(qs[2]!) &&
        _privateReflection.hasMatch(text.before(qs.start, 195))) {
      add(qs.start, qs.start + qs[1]!.length + qs[2]!.length);
    }
    for (final m in _privateReflectiveLead.allMatches(text)) {
      final end = math.min(
        _thoughtSentenceStop.after(text, m.end)?.end ?? text.length,
        _returnsToPhysicalAction.after(text, m.end)?.start ?? text.length,
      );
      offer(m.end, end, 10, 160);
    }
    final explicit = _explicitInnerVoice.allMatches(text).toSet();
    final leads = [..._sustainedMentalLead.allMatches(text), ...explicit]
      ..sort((a, b) => a.start.compareTo(b.start));
    final time = _seesTimeBeforeThinking.firstMatch(text);
    if (time != null &&
        leads.any((e) => e.end <= time.start) &&
        _interiorFirstPerson.hasMatch(text.from(time.end, 35))) {
      leads.insert(0, time);
    }
    for (final lead in leads) {
      final start = lead.end;
      final tail = text.from(start, 80);
      if (_startsIndirectThought.hasMatch(tail) ||
          _hasUpcomingThought.hasMatch(tail)) {
        continue;
      }
      final action = explicit.contains(lead)
          ? _nextPhysicalAction.after(text, start)?.start
          : null;
      var end = math.min(
        _returnsFromMentalSpeech.after(text, start)?.start ?? text.length,
        _quote.after(text, start)?.start ?? text.length,
      );
      final resumes = action != null && action <= end;
      if (resumes) {
        end = action;
        if (end > start && '：:'.contains(text[end - 1])) end--;
      }
      if (end - start < 8 || end - start > 240) continue;
      final body = text.substring(start, end);
      if (!resumes && !_terminal.hasMatch(body)) continue;
      if (end == text.length &&
          _speech.allMatches(body).take(2).length == 2 &&
          !_interiorFirstPerson.hasMatch(body) &&
          !_interiorQuestion.hasMatch(body)) {
        continue;
      }
      add(start, end, 'framed_thought');
    }
    for (final m in _recalledFirstPersonDoubt.allMatches(text)) {
      final end = _finishesThinking.after(text, m.end)?.start;
      if (end != null &&
          _interiorFirstPerson.hasMatch(text.substring(m.end, end))) {
        offer(m.end, end, 10, 200);
      }
    }
    for (final m in _reflectiveCue.allMatches(text)) {
      final intro = text.before(m.end, 95);
      if (!_reflectiveAction.hasMatch(intro) &&
          _recalledFirstPersonDoubt.allMatches(intro).lastOrNull?.end !=
              intro.length) {
        continue;
      }
      offer(
        m.end,
        _reflectiveResumption.after(text, m.end)?.end ?? text.length,
        10,
        200,
      );
    }
    sentences(_affectiveThought, 4, 90);
    sentences(_firstPersonInnerSpeech, 7, 150);
    for (final m in _aloudToSelf.allMatches(text)) {
      final end = _aloudMention.after(text, m.end)?.start;
      if (end != null &&
          (_sentenceEnd.after(text, m.end)?.start ?? text.length) >= end) {
        offer(m.end, end, 3, 90, _voice);
      }
    }
    for (final r in [_unmarkedReflectiveEnding, _deliberateThought]) {
      for (final m in r.allMatches(text)) {
        capture(m);
      }
    }
    for (final m in _explicitlyPosedThought.allMatches(text)) {
      final firstEnd = _sentenceEnd.after(text, m.end)?.end;
      if (firstEnd == null) continue;
      var end = firstEnd;
      if ('！？!?'.contains(text[end - 1])) {
        while (_seriesOfPersonalQuestions.hasMatch(
          text.from(end, 40).trimLeft(),
        )) {
          final next = _sentenceEnd.after(text, end)?.end;
          if (next == null) break;
          end = next;
        }
      }
      if (_resumesAfterDirectThought.hasMatch(text.from(end, 40).trimLeft())) {
        offer(m.end, end, 7, 130, 'reported_thought');
      }
    }
    for (final m in _repeatedThoughtOrder.allMatches(text)) {
      final tail = text.from(m.end, 120);
      if ((_precedingMentalImage.hasMatch(text.before(m.start, 105)) ||
              tail.trimLeft().startsWith('他幻想') ||
              tail.trimLeft().startsWith('她幻想')) &&
          _resumesFromMentalImage.hasMatch(tail)) {
        add(m.start, m.end, 'reported_thought');
      }
    }
    sentences(_thoughtIntro, 1, 300);
    sentences(_supplementalThought, 1, 300);
    _implicit();
  }

  void _connected() {
    final start = _explicitPrivateReflection.firstMatch(text)?.end;
    if (start == null) return;
    var end = text.length;
    for (final stop in [
      _quote,
      _nextPhysicalAction,
      _returnsFromMentalSpeech,
      _endsPrivateReflection,
    ]) {
      end = math.min(end, stop.after(text, start)?.start ?? end);
    }
    if (end - start < 20 || end - start > 400) return;
    final source = text.substring(start, end).trimRight();
    if (!_terminal.hasMatch(source) ||
        _startsIndirectThought.hasMatch(source) ||
        !_thoughtTransition.hasMatch(source)) {
      return;
    }
    final steps = [
      ..._thoughtTransition.allMatches(source),
      ..._recalledJudgmentInThought.allMatches(source),
    ]..sort((a, b) => a.start.compareTo(b.start));
    final spans = <_Range>[];
    var cursor = 0;
    for (final step in steps) {
      spans.add((cursor, step.start));
      cursor = step.end;
    }
    spans.add((cursor, source.length));
    if (spans.any((s) => s.$2 - s.$1 < 5 || s.$2 - s.$1 > 220)) return;
    for (final (a, b) in spans) {
      add(start + a, start + b, 'framed_thought');
    }
  }

  void _implicit() {
    final alternative = _innerAlternativeFrame.hasMatch(text);
    if (!alternative &&
        !_hasInwardFrame.hasMatch(text) &&
        !_inwardSpeechIntroducer.hasMatch(text)) {
      return;
    }
    var cursor = 0;
    for (final q in [...quotes, (text.length, text.length)]) {
      final offset = cursor;
      cursor = math.max(cursor, q.$2);
      if (q.$1 - offset < 8) continue;
      final part = text.substring(offset, q.$1);
      if (_quote.hasMatch(part)) continue;
      void propose(int start, bool framed) {
        final close = _narrativeResumption.after(part, start);
        final end = close?.start ?? part.trimRight().length;
        if (end - start < 8 || end - start > 240) return;
        final body = part.substring(start, end);
        if (!_terminal.hasMatch(body) ||
            _indirectReport.hasMatch(body) ||
            _thoughtSpeakerChange.hasMatch(body)) {
          return;
        }
        if (!_interiorFirstPerson.hasMatch(body) &&
            (!framed ||
                _interiorQuestion.allMatches(body).take(2).length <
                    (close == null ? 2 : 1))) {
          return;
        }
        add(offset + start, offset + end);
      }

      if (alternative) {
        for (final m in _innerAlternativeAtSentenceStart.allMatches(part)) {
          final recent = part.before(m.start, 150);
          if (!_innerAlternativeFrame.hasMatch(recent)) continue;
          final self = _interiorFirstPerson.after(part, m.end);
          if (self == null || self.start - m.start > 30) continue;
          final resume = _summarizedInThirdPerson
              .allMatches(part, self.end)
              .where((r) => recent.contains(r[1]!))
              .firstOrNull;
          final end = resume?.start ?? part.trimRight().length;
          if (end - m.start < 15 || end - m.start > 220) continue;
          final words = part.substring(m.start, end);
          if (!_speech.hasMatch(words[words.length - 1]) ||
              _thoughtSpeakerChange.hasMatch(words)) {
            continue;
          }
          if (resume != null ||
              _interiorFirstPerson.allMatches(words).take(2).length >= 2) {
            add(offset + m.start, offset + end);
          }
        }
      }
      for (final m in _inwardSpeechIntroducer.allMatches(part)) {
        propose(m.end, true);
      }
      for (final m in _proseSentenceBreak.allMatches(part)) {
        if (!_hasInwardFrame.hasMatch(part.before(m.end, 175))) continue;
        final stop = _proseSentenceBreak.after(part, m.end);
        if (stop == null || stop.end - m.end > 85) continue;
        final first = part.substring(m.end, stop.end);
        if (_interiorFirstPerson.hasMatch(first) &&
            (_interiorQuestion.hasMatch(first) ||
                _interiorConnective.hasMatch(first) &&
                    _interiorFirstPerson.allMatches(first).take(2).length >=
                        2)) {
          propose(m.end, false);
        }
      }
      for (final m in _inwardSelfNaming.allMatches(part)) {
        final front = part.before(m.start, 125);
        if (_hasInwardFrame.hasMatch(front) &&
            front.contains(m[1]!.substring(m[1]!.length - 2))) {
          add(offset + m.start, offset + m.end);
        }
      }
    }
  }

  void _reflection(int? laughter) {
    for (final m in _directReflectionLead.allMatches(text)) {
      final start = m.end;
      final end = math.min(
        laughter != null && laughter > start ? laughter : right,
        _narrativeResumption.after(text, start)?.start ?? right,
      );
      if (end - start < 9 || end - start > 245) continue;
      final words = text.substring(start, end);
      if (_quote.hasMatch(words)) continue;
      final intro = m[0]!.trimRight();
      if ('：:'.contains(intro[intro.length - 1]) ||
          _interiorFirstPerson.allMatches(words).take(2).length == 2 &&
              (_interiorQuestion.hasMatch(words) ||
                  words.contains('？') ||
                  words.contains('?'))) {
        add(start, end, 'framed_thought');
      }
    }
  }
}
