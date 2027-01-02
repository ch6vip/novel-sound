// Adapted from Legado NG TtsSpeechMarks and ReadAloudSpeechTiming.
// SPDX-License-Identifier: GPL-3.0-or-later
// https://github.com/joestar817/legado_NG/tree/18f1160b/app/src/main/java/io/legado/app/help/tts

/// Optional provider timing. Only complete, character-matched metadata is used.
class LegadoTtsSpeechMarks {
  LegadoTtsSpeechMarks._(List<int> starts)
    : startsMs = List<int>.unmodifiable(starts);

  static const maxMarks = 32768;
  static const maxTimeMs = 3600000;
  final List<int> startsMs;
  static final _spoken = RegExp(r'[\p{L}\p{Nd}]', unicode: true);

  static int _codePointAt(String text, int offset) {
    final unit = text.codeUnitAt(offset);
    if (unit >= 0xd800 && unit <= 0xdbff && offset + 1 < text.length) {
      final next = text.codeUnitAt(offset + 1);
      if (next >= 0xdc00 && next <= 0xdfff) {
        return 0x10000 + ((unit - 0xd800) << 10) + next - 0xdc00;
      }
    }
    return unit;
  }

  static List<int> spokenOffsets(String text) => [
    for (final match in _spoken.allMatches(text)) match.start,
  ];

  /// Cached timing has no text or credentials. The caller checks audio identity.
  static LegadoTtsSpeechMarks? fromStoredStarts(Object? value) {
    if (value is! List || value.isEmpty || value.length > maxMarks) return null;
    final starts = <int>[];
    for (final item in value) {
      if (item is! int ||
          item < 0 ||
          item > maxTimeMs ||
          (starts.isNotEmpty && item <= starts.last)) {
        return null;
      }
      starts.add(item);
    }
    return LegadoTtsSpeechMarks._(starts);
  }

  static LegadoTtsSpeechMarks? fromResponse(String text, Object? value) {
    final offsets = spokenOffsets(text);
    if (offsets.isEmpty || offsets.length > maxMarks || value is! Map) {
      return null;
    }
    final starts = <int>[];
    double? number(Object? value) {
      if (value is num) return value.toDouble();
      if (value is String && value.length <= 64) return double.tryParse(value);
      return null;
    }

    void add(
      Object? label,
      Object? startValue,
      Object? endValue,
      double scale,
    ) {
      final startNumber = number(startValue);
      final endNumber = number(endValue);
      if (label is! String ||
          label.length > 4096 ||
          startNumber == null ||
          (endValue != null && endNumber == null)) {
        throw const FormatException('Invalid speech mark');
      }
      final start = startNumber * scale;
      final end = endNumber == null ? null : endNumber * scale;
      if (!start.isFinite ||
          start < 0 ||
          start > maxTimeMs ||
          (end != null && (!end.isFinite || end < start || end > maxTimeMs))) {
        throw const FormatException('Invalid speech mark time');
      }
      final units = spokenOffsets(label);
      if (units.isEmpty) return;
      if (units.length > 1 && (end == null || end <= start)) {
        throw const FormatException('A word requires an end time');
      }
      final step = units.length == 1 ? 0.0 : (end! - start) / units.length;
      for (var i = 0; i < units.length; i++) {
        if (starts.length >= offsets.length ||
            _codePointAt(label, units[i]) !=
                _codePointAt(text, offsets[starts.length])) {
          throw const FormatException('Speech mark text mismatch');
        }
        final ms = (start + i * step).round();
        if (starts.isNotEmpty && ms <= starts.last) {
          throw const FormatException('Speech marks must increase');
        }
        starts.add(ms);
      }
    }

    bool read(Map root) {
      final alignment = root['alignment'] is Map
          ? root['alignment'] as Map
          : root;
      final chars = alignment['characters'] ?? alignment['chars'];
      final seconds = alignment['character_start_times_seconds'];
      final times = seconds ?? alignment['charStartTimesMs'];
      if (chars != null && times != null) {
        if (chars is! List ||
            times is! List ||
            chars.length != times.length ||
            chars.length > maxMarks) {
          throw const FormatException('Invalid alignment');
        }
        for (var i = 0; i < chars.length; i++) {
          final label = chars[i];
          if (label is! String || label.length > 2 || label.runes.length != 1) {
            throw const FormatException('Alignment requires one code point');
          }
          add(label, times[i], null, seconds == null ? 1 : 1000);
        }
        return true;
      }
      final words =
          root['words'] ?? root['word_timestamps'] ?? root['timestamps'];
      if (words is! List) return false;
      if (words.length > maxMarks) {
        throw const FormatException('Too many marks');
      }
      for (final word in words) {
        if (word is! Map) throw const FormatException('Invalid word mark');
        final ms = word['start_ms'] ?? word['startTimeMs'];
        add(
          word['word'] ?? word['text'],
          ms ?? word['start'],
          ms == null ? word['end'] : word['end_ms'] ?? word['endTimeMs'],
          ms == null ? 1000 : 1,
        );
      }
      return true;
    }

    try {
      var found = read(value);
      if (!found) {
        for (final key in const ['data', 'result', 'metadata']) {
          final child = value[key];
          if (child is Map && read(child)) {
            found = true;
            break;
          }
        }
      }
      return found && starts.length == offsets.length
          ? LegadoTtsSpeechMarks._(starts)
          : null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// Media timestamps are already affected by player rate. Never rescale them.
  LegadoTtsSpeechTiming? timing(String text, Duration duration) {
    final offsets = spokenOffsets(text);
    if (offsets.length != startsMs.length ||
        duration.inMilliseconds <= startsMs.last) {
      return null;
    }
    return LegadoTtsSpeechTiming._(offsets, startsMs);
  }
}

class LegadoTtsSpeechTiming {
  LegadoTtsSpeechTiming._(
    this._offsets,
    this._starts, {
    this.measuredDuration = 0,
    this.mediaDuration = 0,
  });
  final List<int> _offsets, _starts;
  final int measuredDuration, mediaDuration;

  /// -1 means the first spoken character has not started yet.
  int offset(Duration position) {
    final time = measuredDuration > 0 && mediaDuration > 0
        ? position.inMilliseconds.clamp(0, mediaDuration) *
              measuredDuration ~/
              mediaDuration
        : position.inMilliseconds;
    var low = 0, high = _starts.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_starts[mid] <= time) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low == 0 ? -1 : _offsets[low - 1];
  }

  /// Punctuation seeks to the next spoken character, or the final character.
  Duration position(int offset) {
    var low = 0, high = _offsets.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_offsets[mid] < offset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    final time = _starts[low.clamp(0, _starts.length - 1)];
    return Duration(
      milliseconds: measuredDuration > 0 && mediaDuration > 0
          ? (time * mediaDuration + measuredDuration - 1) ~/ measuredDuration
          : time,
    );
  }
}

/// Silence windows contain measured audio boundaries, never book text.
class LegadoTtsSpeechWindow {
  LegadoTtsSpeechWindow({
    required this.durationMs,
    required this.firstMs,
    required this.lastMs,
    required List<({int startMs, int endMs})> pauses,
  }) : pauses = List.unmodifiable(pauses);
  final int durationMs, firstMs, lastMs;
  final List<({int startMs, int endMs})> pauses;

  static LegadoTtsSpeechWindow? fromJson(Object? value) {
    if (value is! Map) return null;
    final duration = value['durationMs'],
        first = value['firstMs'],
        last = value['lastMs'];
    final rawPauses = value['pauses'];
    if (duration is! int ||
        duration < 60 ||
        duration > 120000 ||
        first is! int ||
        last is! int ||
        first < 0 ||
        first > last ||
        last > duration ||
        rawPauses is! List ||
        rawPauses.length > 1200) {
      return null;
    }
    final pauses = <({int startMs, int endMs})>[];
    var end = first;
    for (final pause in rawPauses) {
      if (pause is! List ||
          pause.length != 2 ||
          pause[0] is! int ||
          pause[1] is! int) {
        return null;
      }
      final start = pause[0] as int, stop = pause[1] as int;
      if (start < end || stop <= start || stop > last) return null;
      pauses.add((startMs: start, endMs: stop));
      end = stop;
    }
    return LegadoTtsSpeechWindow(
      durationMs: duration,
      firstMs: first,
      lastMs: last,
      pauses: pauses,
    );
  }

  LegadoTtsSpeechTiming? timing(String text, Duration duration) {
    final offsets = LegadoTtsSpeechMarks.spokenOffsets(text);
    final voiced =
        lastMs -
        firstMs -
        pauses.fold<int>(0, (sum, pause) => sum + pause.endMs - pause.startMs);
    if (offsets.isEmpty ||
        voiced < offsets.length ||
        durationMs < offsets.length) {
      return null;
    }
    final boundaries = <int>[];
    final punctuation = RegExp(r'[，。！？、；：…—,.!?;:\n]');
    for (var i = 1; i < offsets.length; i++) {
      final before = offsets[i - 1];
      final after =
          before +
          (text.codeUnitAt(before) >= 0xd800 &&
                  text.codeUnitAt(before) <= 0xdbff
              ? 2
              : 1);
      if (punctuation.hasMatch(text.substring(after, offsets[i]))) {
        boundaries.add(i);
      }
    }
    final starts = List<int>.filled(offsets.length, 0);
    var left = 0, time = 0;
    void fillTo(int right, int end) {
      for (var i = left; i < right; i++) {
        starts[i] = time + (end - time) * (i - left) ~/ (right - left);
      }
      left = right;
      time = end;
    }

    final average = voiced / offsets.length;
    final pauseTimes = <int>[];
    var removed = firstMs;
    for (final pause in pauses) {
      final at = pause.startMs - removed;
      final length = pause.endMs - pause.startMs;
      pauseTimes.add(at);
      removed += length;
      if (length < 130 || boundaries.isEmpty) continue;
      final expected = at * offsets.length / voiced;
      var low = 0, high = boundaries.length;
      while (low < high) {
        final mid = (low + high) ~/ 2;
        if (boundaries[mid] < expected.round()) {
          low = mid + 1;
        } else {
          high = mid;
        }
      }
      int? next;
      for (var j = low - 1; j <= low + 1; j++) {
        if (j < 0 || j >= boundaries.length || boundaries[j] <= left) continue;
        if (next == null ||
            (boundaries[j] - expected).abs() < (next - expected).abs()) {
          next = boundaries[j];
        }
      }
      if (next == null) continue;
      final span = (at - time) / (next - left);
      if ((next - expected).abs() <= 4 &&
          (next - expected).abs() * average <= 750 &&
          span >= average * .55 &&
          span <= average * 1.8 &&
          (voiced - at) >= (offsets.length - next) * average * .5) {
        fillTo(next, at);
      }
    }
    fillTo(offsets.length, voiced);
    var p = 0, shift = firstMs;
    for (var i = 0; i < starts.length; i++) {
      while (p < pauses.length && starts[i] >= pauseTimes[p]) {
        shift += pauses[p].endMs - pauses[p].startMs;
        p++;
      }
      starts[i] += shift;
    }
    return LegadoTtsSpeechTiming._(
      offsets,
      starts,
      measuredDuration: durationMs,
      mediaDuration: duration.inMilliseconds,
    );
  }
}

/// Stream events can contain successive fragments of one utterance's timing.
class LegadoTtsSpeechMarksCollector {
  LegadoTtsSpeechMarksCollector(this.text)
    : _offsets = LegadoTtsSpeechMarks.spokenOffsets(text);
  final String text;
  final List<int> _offsets;
  final _starts = <int>[];
  bool _invalid = false;

  void accept(Object? value) {
    if (_invalid || value is! Map) return;
    Map? payload(Map root) {
      final alignment = root['alignment'] is Map
          ? root['alignment'] as Map
          : root;
      if ((alignment['characters'] ?? alignment['chars']) != null &&
          (alignment['character_start_times_seconds'] ??
                  alignment['charStartTimesMs']) !=
              null) {
        return root;
      }
      if ((root['words'] ?? root['word_timestamps'] ?? root['timestamps'])
          is List) {
        return root;
      }
      return null;
    }

    var candidate = payload(value);
    for (final key in const ['data', 'result', 'metadata']) {
      if (candidate != null) break;
      final child = value[key];
      if (child is Map) candidate = payload(child);
    }
    if (candidate == null) return;
    try {
      final alignment = candidate['alignment'] is Map
          ? candidate['alignment'] as Map
          : candidate;
      final chars = alignment['characters'] ?? alignment['chars'];
      final labels =
          chars ??
          (candidate['words'] ??
                  candidate['word_timestamps'] ??
                  candidate['timestamps'])
              as List;
      if (labels is! List || labels.length > LegadoTtsSpeechMarks.maxMarks) {
        _invalid = true;
        return;
      }
      var count = 0;
      for (final label in labels) {
        final word = chars == null && label is Map
            ? label['word'] ?? label['text']
            : label;
        if (word is! String || word.length > 4096) {
          _invalid = true;
          return;
        }
        count += LegadoTtsSpeechMarks.spokenOffsets(word).length;
      }
      if (count == 0) return;
      if (_starts.length + count > _offsets.length) {
        _invalid = true;
        return;
      }
      final start = _offsets[_starts.length];
      final end = _starts.length + count == _offsets.length
          ? text.length
          : _offsets[_starts.length + count];
      final fragment = LegadoTtsSpeechMarks.fromResponse(
        text.substring(start, end),
        candidate,
      );
      if (fragment == null ||
          (_starts.isNotEmpty && fragment.startsMs.first <= _starts.last)) {
        _invalid = true;
        return;
      }
      _starts.addAll(fragment.startsMs);
    } on TypeError {
      _invalid = true;
    }
  }

  LegadoTtsSpeechMarks? complete() =>
      !_invalid && _starts.length == _offsets.length
      ? LegadoTtsSpeechMarks.fromStoredStarts(_starts)
      : null;
}
