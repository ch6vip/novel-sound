import 'dart:async';
import 'dart:convert';

import 'ai_reading/ai_client.dart';
import 'legado_http_tts_catalog.dart' show HttpTtsOption;
import 'narration_roles.dart';
import 'read_aloud_casting.dart';
import 'read_aloud_storyboard.dart' show SpeechKind;

/// The model field includes provider, endpoint and model identity, without secrets.
typedef ReadAloudAutoCastScope = ({
  String bookId,
  String? engine,
  String model,
});

enum ReadAloudAutoCastStatus { disabled, unchanged, stale, blocked, applied }

class ReadAloudAutoCastResult {
  const ReadAloudAutoCastResult(
    this.status, {
    this.roles,
    this.assigned = 0,
    this.blocked = const {},
    this.retryAfter,
    this.httpStatus,
  });

  final ReadAloudAutoCastStatus status;
  final NarrationRoles? roles;
  final int assigned;
  final Set<ReadAloudCastKey> blocked;

  /// A later demand may retry after this delay. No timer sends a request.
  final Duration? retryAfter;
  final int? httpStatus;
}

/// Captured synchronously when the user explicitly asks to retry.
class ReadAloudAutoCastRetry {
  const ReadAloudAutoCastRetry._(this._owner, this._revision);
  final ReadAloudAutoCast _owner;
  final int _revision;
}

typedef _FailureTarget = ({ReadAloudCastKey role, String? guestChapter});

typedef _FailureKey = ({ReadAloudAutoCastScope scope, _FailureTarget? target});

class _Failure {
  const _Failure(this.revision, this.retryAt, this.status);
  final int revision;
  final Duration? retryAt;
  final int? status;
}

/// Playback and prefetch share [instance]. Calls are disabled by default.
///
/// This coordinator sends only through the supplied request callback.
/// That callback must use the existing automatic-task budget, cloud consent,
/// destination checks and cancellation. [assignMissing]'s `canSend` must check
/// their live state, including the user's automatic-casting switch.
///
/// A book has separate assignment and persistence locks. Network requests never
/// hold its persistence lock. Manual changes must use [withBookLock] too, and
/// reload inside that lock before applying a change, because NarrationRoles
/// persists whole maps. Locks are shared with ordinary NarrationRoles.save()
/// and remain isolate-local.
class ReadAloudAutoCast {
  ReadAloudAutoCast({Duration Function()? now}) : _now = now ?? _clock();

  static final instance = ReadAloudAutoCast();
  final Duration Function() _now;
  final _assignments = <String, Future<void>>{};
  final _failures = <_FailureKey, _Failure>{};
  var _revision = 0;

  static Duration Function() _clock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  ReadAloudAutoCastRetry retryTicket() =>
      ReadAloudAutoCastRetry._(this, _revision);

  Future<T> withBookLock<T>(String bookId, FutureOr<T> Function() action) =>
      NarrationRoles.withBookLock(bookId, action);

  static Future<T> _serial<T>(
    Map<String, Future<void>> queue,
    String key,
    FutureOr<T> Function() action,
  ) async {
    final previous = queue[key] ?? Future<void>.value();
    final release = Completer<void>();
    final tail = release.future;
    queue[key] = tail;
    try {
      await previous;
      return await action();
    } finally {
      release.complete();
      if (identical(queue[key], tail)) queue.remove(key);
    }
  }

  /// [reload] constructs and loads a fresh instance for this chapter every time.
  /// [save] persists that fresh, merged instance, and defaults to its `save()`.
  /// The caller can consume the returned [ReadAloudAutoCastResult.roles].
  ///
  /// A retry ticket bypasses only failures recorded before the user's click.
  /// It never bypasses `enabled`, `canSend`, or the request callback's gates.
  Future<ReadAloudAutoCastResult> assignMissing({
    required ReadAloudAutoCastScope scope,
    bool enabled = false,
    required bool Function() canSend,
    required Future<NarrationRoles> Function() reload,
    required Map<String, String> Function() voices,
    Map<String, HttpTtsOption> speakers = const {},
    required Future<Map<ReadAloudCastKey, ReadAloudVoiceChoice>> Function(
      ReadAloudCastingRequest request,
    )
    request,
    Future<void> Function(NarrationRoles roles)? save,
    ReadAloudAutoCastRetry? retry,
  }) async {
    if (!enabled || !canSend()) {
      return const ReadAloudAutoCastResult(ReadAloudAutoCastStatus.disabled);
    }
    if (retry != null && !identical(retry._owner, this)) {
      throw ArgumentError('重试票据来自另一个选音协调器');
    }
    if (scope.bookId.isEmpty || scope.model.trim().isEmpty) {
      throw ArgumentError('自动选音需要书籍与模型标识');
    }
    bool matches(NarrationRoles roles) =>
        roles.bookId == scope.bookId && roles.engine == scope.engine;
    Future<NarrationRoles> load() => withBookLock(scope.bookId, reload);

    // A completely bound chapter need not wait for another chapter's network.
    final initial = await load();
    if (!canSend() || !matches(initial)) {
      return const ReadAloudAutoCastResult(ReadAloudAutoCastStatus.stale);
    }
    if (!initial.enabled) {
      return ReadAloudAutoCastResult(
        ReadAloudAutoCastStatus.disabled,
        roles: initial,
      );
    }
    if (initial.castingTargets.isEmpty) {
      return ReadAloudAutoCastResult(
        ReadAloudAutoCastStatus.unchanged,
        roles: initial,
      );
    }

    return _serial(_assignments, scope.bookId, () async {
      if (!canSend()) {
        return const ReadAloudAutoCastResult(ReadAloudAutoCastStatus.stale);
      }
      final before = await load();
      if (!canSend() || !matches(before) || !before.enabled) {
        return const ReadAloudAutoCastResult(ReadAloudAutoCastStatus.stale);
      }
      final pending = {
        for (final target in before.castingTargets) target.key: target,
      };
      if (pending.isEmpty) {
        return ReadAloudAutoCastResult(
          ReadAloudAutoCastStatus.unchanged,
          roles: before,
        );
      }
      // Repeat the failure check inside the same-book assignment lock.
      final scopeFailure = _blocked(scope, null, retry);
      final failureTargets = _failureTargets(before, pending.keys);
      final blocked = <ReadAloudCastKey, _Failure>{};
      final allowed = <ReadAloudCastKey, ReadAloudCastTarget>{};
      for (final entry in pending.entries) {
        final failure =
            scopeFailure ?? _blocked(scope, failureTargets[entry.key], retry);
        if (failure == null) {
          allowed[entry.key] = entry.value;
        } else {
          blocked[entry.key] = failure;
        }
      }
      if (allowed.isEmpty) {
        return _blockedResult(before, blocked);
      }
      final catalogue = Map<String, String>.unmodifiable(voices());
      final casting = ReadAloudCastingRequest.build(
        targets: allowed.values.toList(),
        voices: catalogue,
        speakers: speakers,
        occupied: before.allVoices.toSet(),
      );
      if (!canSend() || !_sameCatalogue(catalogue, voices())) {
        return const ReadAloudAutoCastResult(ReadAloudAutoCastStatus.stale);
      }
      final Map<ReadAloudCastKey, ReadAloudVoiceChoice> choices;
      try {
        choices = Map.unmodifiable(await request(casting));
      } catch (error) {
        if (canSend() && !_admissionOrCancellation(error)) {
          _record(
            scope,
            {for (final key in allowed.keys) failureTargets[key]!},
            retry,
            error,
          );
        }
        rethrow;
      }

      return withBookLock(scope.bookId, () async {
        if (!canSend() || !_sameCatalogue(catalogue, voices())) {
          return const ReadAloudAutoCastResult(ReadAloudAutoCastStatus.stale);
        }
        final current = await reload();
        if (!canSend() ||
            !matches(current) ||
            !current.enabled ||
            current.chapterId != before.chapterId ||
            current.source.signature != before.source.signature ||
            !_sameCatalogue(catalogue, voices())) {
          return const ReadAloudAutoCastResult(ReadAloudAutoCastStatus.stale);
        }
        final missing = {
          for (final target in current.castingTargets) target.key: target,
        };
        final currentFailures = _failureTargets(current, missing.keys);
        final eligible = {
          for (final entry in allowed.entries)
            if (missing[entry.key] case final target?)
              if (currentFailures[entry.key] == failureTargets[entry.key] &&
                  _targetSignature(target) == _targetSignature(entry.value))
                entry.key,
        };
        final selected = {
          for (final entry in choices.entries)
            if (eligible.contains(entry.key) &&
                catalogue.containsKey(entry.value.voice) &&
                entry.value.confidence.isFinite &&
                entry.value.confidence >= 0 &&
                entry.value.confidence <= 1)
              entry.key: entry.value,
        };
        final assigned = current.applyCastingChoices(selected);
        if (assigned > 0) {
          if (save == null) {
            await current.save();
          } else {
            await save(current);
          }
        }
        _clear(scope, {for (final key in selected.keys) failureTargets[key]!});
        // Declined, omitted, invalid and duplicate-number rows need a user
        // retry. Other valid rows have already been independently preserved.
        _record(
          scope,
          {
            for (final key in eligible.difference(selected.keys.toSet()))
              failureTargets[key]!,
          },
          retry,
          null,
        );
        return ReadAloudAutoCastResult(
          assigned > 0
              ? ReadAloudAutoCastStatus.applied
              : ReadAloudAutoCastStatus.unchanged,
          roles: current,
          assigned: assigned,
          blocked: Set.unmodifiable(blocked.keys),
        );
      });
    });
  }

  static bool _sameCatalogue(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length &&
      a.entries.every((entry) => b[entry.key] == entry.value);

  static String _targetSignature(ReadAloudCastTarget target) => jsonEncode([
    target.key.name,
    target.key.stage,
    target.gender,
    target.voiceGenderHint,
    target.ageBand,
    target.profile,
    target.samples,
    target.context,
  ]);

  static Map<ReadAloudCastKey, _FailureTarget> _failureTargets(
    NarrationRoles roles,
    Iterable<ReadAloudCastKey> keys,
  ) {
    final guests = <String>{};
    final stable = <String>{};
    for (var i = 0; i < roles.lines.length; i++) {
      final name = roles.speaker(i);
      (roles.kindAt(i) == SpeechKind.temporary ? guests : stable).add(name);
    }
    guests.removeAll(stable);
    final chapter = jsonEncode([
      roles.chapterId,
      roles.source.signature,
      roles.storyboardRevision,
    ]);
    return {
      for (final key in keys)
        key: (
          role: key,
          guestChapter: guests.contains(key.name) ? chapter : null,
        ),
    };
  }

  _Failure? _blocked(
    ReadAloudAutoCastScope scope,
    _FailureTarget? target,
    ReadAloudAutoCastRetry? ticket,
  ) {
    final failure = _failures[(scope: scope, target: target)];
    if (failure == null ||
        ticket != null && ticket._revision >= failure.revision ||
        failure.retryAt != null && _now() >= failure.retryAt!) {
      return null;
    }
    return failure;
  }

  ReadAloudAutoCastResult _blockedResult(
    NarrationRoles roles,
    Map<ReadAloudCastKey, _Failure> blocked,
  ) {
    final now = _now();
    final dates = blocked.values.map((f) => f.retryAt).whereType<Duration>();
    final earliest = dates.fold<Duration?>(
      null,
      (a, b) => a == null || b < a ? b : a,
    );
    return ReadAloudAutoCastResult(
      ReadAloudAutoCastStatus.blocked,
      roles: roles,
      blocked: Set.unmodifiable(blocked.keys),
      retryAfter: earliest == null ? null : earliest - now,
      httpStatus: blocked.values.first.status,
    );
  }

  static bool _admissionOrCancellation(Object error) =>
      error is AiNetworkException &&
      (error.code.startsWith('BUDGET_') ||
          const {
            'REQUEST_ABORTED',
            'STALE_POSITION',
            'PROVIDER_CHANGED',
            'PROVIDER_MISSING',
            'MISSING_KEY',
            'MISSING_MODEL',
            'INVALID_BASE_URL',
            'INSECURE_BASE_URL',
            'DEVICE_DISABLED',
            'DISABLED',
            'NO_CONSENT',
            'CONSENT_REQUIRED',
            'STORE_UNAVAILABLE',
            'STORAGE_UNAVAILABLE',
          }.contains(error.code));

  void _record(
    ReadAloudAutoCastScope scope,
    Set<_FailureTarget> targets,
    ReadAloudAutoCastRetry? ticket,
    Object? error,
  ) {
    if (targets.isEmpty) return;
    final network = error is AiNetworkException ? error : null;
    final status = network?.statusCode;
    final recoverable =
        status == 408 ||
        status == 429 ||
        status != null && status >= 500 && status <= 599 ||
        error is TimeoutException ||
        const {
          'NETWORK_ERROR',
          'TIMEOUT',
          'INTERRUPTED',
        }.contains(network?.code);
    final seconds = (network?.retryAfter?.inSeconds ?? 0)
        .clamp(30, 2147483647)
        .toInt();
    final failure = _Failure(
      ++_revision,
      recoverable ? _now() + Duration(seconds: seconds) : null,
      status,
    );
    if (const {401, 403, 404, 429}.contains(status)) {
      _failures[(scope: scope, target: null)] = failure;
    }
    for (final target in targets) {
      final key = (scope: scope, target: target);
      final automaticRetry = ticket == null && _failures.containsKey(key);
      _failures[key] = automaticRetry
          ? _Failure(failure.revision, null, status)
          : failure;
    }
    while (_failures.length > 512) {
      _failures.remove(_failures.keys.first);
    }
  }

  void _clear(ReadAloudAutoCastScope scope, Iterable<_FailureTarget> targets) {
    _failures.remove((scope: scope, target: null));
    for (final target in targets) {
      _failures.remove((scope: scope, target: target));
    }
  }
}
