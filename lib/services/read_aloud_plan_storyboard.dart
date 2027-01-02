import 'dart:async';
import 'dart:convert';

import 'ai_reading/ai_client.dart' show AiNetworkException;
import 'ai_reading/ai_settings.dart';
import 'ai_reading/ai_credentials.dart';
import 'narration_roles.dart';
import 'read_aloud_board_recovery.dart';
import 'app_log.dart';
import 'read_aloud_storyboard.dart';
import 'reader_ai_features.dart';

typedef ConfirmStoryboardWindows =
    Future<bool> Function(
      String chapterTitle,
      int requests,
      int maximumRequests,
    );

/// Holds only the current export's approval. Neither this object nor its
/// provider configuration is serialized into the Android playback plan.
class ReadAloudPlanStoryboard {
  ReadAloudPlanStoryboard(
    this.bookId,
    this.destination,
    this.confirmWindows, {
    this.recoverable = false,
  }) {
    _route = _routeSnapshot;
    _credential = _credentialSnapshot;
    _credentialRevision = _credentials.revision(_credential);
    _credentials.addListener(_checkConsent);
    _settings.addListener(_checkConsent);
    _service.addListener(_checkConsent);
    _checkConsent();
  }

  final String bookId;
  final PortraitDestination destination;
  final ConfirmStoryboardWindows? confirmWindows;
  final bool recoverable;
  final _recovery = ReadAloudBoardRecovery();
  String? _owner;
  final _credentials = AiCredentialStore.instance;
  late final int _credentialRevision;
  late final String? _credential;
  String? get _credentialSnapshot =>
      _settings.provider(destination.providerId)?.credentialRef;
  late final String _scope = ReadAloudBoardRecovery.fingerprint([
    bookId,
    destination.providerId,
    destination.baseUrl,
    destination.modelId,
    _route,
    _credential,
  ]);
  static String _id(String chapter) =>
      ReadAloudBoardRecovery.fingerprint(chapter);

  Future<void> enableRecovery(String owner) async {
    if (!recoverable || cancelled || _approved.isEmpty) return;
    _owner = owner;
    await _recovery.enable(
      owner,
      _scope,
      {
        for (final e in _approved.entries)
          e.key: [e.value.signature, e.value.count],
      },
      bookId: bookId,
      providerId: destination.providerId,
      credentialRef: _credential,
    );
    if (cancelled) await _recovery.forget(owner);
  }

  static Future<ReadAloudPlanStoryboard?> recover(
    String bookId,
    String owner,
  ) async {
    final destination = await available(bookId);
    if (destination == null) {
      await ReadAloudBoardRecovery().forget(owner);
      return null;
    }
    final approval = ReadAloudPlanStoryboard(
      bookId,
      destination,
      null,
      recoverable: true,
    );
    try {
      final record = await approval._recovery.read(owner, approval._scope);
      if (record == null || approval.cancelled) return null;
      final chapters = record['chapters'] as Map;
      for (final e in chapters.entries) {
        final row = e.value as List;
        approval._approved[e.key as String] = (
          signature: row[0] as String,
          count: row[1] as int,
        );
      }
      if (approval._approved.isEmpty) return null;
      approval._owner = owner;
      return approval;
    } finally {
      if (approval._owner == null) approval.dispose();
    }
  }

  final _settings = AiSettingsStore.instance;
  final _service = ReaderAiFeaturesStore.instance;
  var _token = ReaderAiRequestCancellation();
  late final String _route;
  String _previousTail = '';
  final _approved = <String, ({String signature, int count})>{};
  final _spent = <String, int>{};

  // The UI is present only during export. Check the same source and route
  // again when playback reaches a long chapter. Never retain a UI callback.
  Future<void> confirmDeferred({
    required NarrationRoles roles,
    required String title,
    required Set<String> performanceFields,
    required ConfirmStoryboardWindows? confirm,
    required bool Function() current,
  }) async {
    if (confirm == null && !recoverable) return;
    void verify() {
      _checkConsent();
      if (cancelled || !current() || roles.bookId != bookId) {
        throw const AiNetworkException('STALE_POSITION', '分镜准备已取消或授权已变化');
      }
    }

    verify();
    await NarrationRoles.prepareNames();
    verify();
    final source = roles.generationSource;
    if (source.units.isEmpty) return;
    final int count;
    try {
      count = _service.storyboardWindows(source, performanceFields).length;
    } on FormatException {
      // An indivisible turn cannot fit. Keep this chapter's playable fallback.
      return;
    }
    if (count <= 1) {
      if (recoverable) {
        _approved[_id(roles.chapterId)] = (
          signature: source.signature,
          count: 1,
        );
      }
      return;
    }
    if (confirm == null) return;
    final accepted = await confirm(title, count, 2 * count);
    verify();
    if (!accepted) {
      throw const AiNetworkException(
        'WINDOW_CONSENT_REQUIRED',
        '未确认长章节分段请求，已中止准备',
      );
    }
    _approved[_id(roles.chapterId)] = (
      signature: source.signature,
      count: count,
    );
  }

  static PortraitDestination? _allowed(String bookId) {
    final settings = AiSettingsStore.instance;
    if (settings.device.deviceDisabled ||
        !settings.device.hasCloudConsent ||
        !settings.resolve(bookId).enabled) {
      return null;
    }
    return ReaderAiFeaturesStore.instance.portraitDestination(
      ReaderAiFeature.characters,
    );
  }

  static Future<PortraitDestination?> available(String bookId) async {
    await ReaderAiFeaturesStore.instance.load();
    return _allowed(bookId);
  }

  String get _routeSnapshot =>
      jsonEncode(_service.route(ReaderAiFeature.characters).toJson());

  void _checkConsent() {
    if (_allowed(bookId) != destination ||
        _routeSnapshot != _route ||
        _credentialSnapshot != _credential ||
        _credentials.revision(_credential) != _credentialRevision) {
      cancel();
    }
  }

  void cancel() {
    _token.cancel();
    final owner = _owner;
    _owner = null;
    if (owner != null) {
      unawaited(
        _recovery.forget(owner).catchError((Object e) {
          AppLog.w('read-aloud', '清除分镜恢复授权失败（${e.runtimeType}）');
        }),
      );
    }
  }

  bool get cancelled => _token.isCancelled;

  // A pause retires just the in-flight chapter. Revocation retires the
  // entire session even if the same model is authorized again later.
  void interrupt() {
    if (_token.isCancelled) return;
    _token.cancel();
    _token = ReaderAiRequestCancellation();
  }

  void dispose() {
    _credentials.removeListener(_checkConsent);
    _settings.removeListener(_checkConsent);
    _service.removeListener(_checkConsent);
    cancel();
  }

  Future<bool> prepare({
    required NarrationRoles roles,
    required String title,
    required Iterable<String> paragraphs,
    required Set<String> performanceFields,
    required bool Function() current,
    required void Function() onRequest,
    bool deferred = false,
    void Function()? onSend,
    String? previousTail,
  }) async {
    final token = _token;
    final previous = previousTail ?? _previousTail;
    _previousTail = StoryboardSource.previousTail(paragraphs);
    // Empty parts can be a complete narrator-only storyboard.
    if (!roles.enabled || roles.storyboard != null) return false;
    bool valid() =>
        !token.isCancelled &&
        current() &&
        roles.bookId == bookId &&
        _allowed(bookId) == destination &&
        _credentialSnapshot == _credential &&
        _routeSnapshot == _route;
    void verify() {
      if (!valid()) {
        throw const AiNetworkException('STALE_POSITION', '分镜准备已取消或授权已变化，未继续发送');
      }
    }

    verify();
    await NarrationRoles.prepareNames();
    verify();
    final source = roles.generationSource;
    if (source.units.isEmpty) return false;
    final id = _id(roles.chapterId);
    if (deferred &&
        recoverable &&
        (_owner == null || _approved[id]?.signature != source.signature)) {
      throw const AiNetworkException('STALE_POSITION', '章节已变化，请重新确认分镜');
    }
    onRequest();
    final confirm = confirmWindows;
    var limit = 2;
    final result = await _service.generateStoryboardResult(
      bookId: bookId,
      chapterId: roles.chapterId,
      chapter: source,
      previousTail: source.needsPreviousChapter(title) ? previous : '',
      performanceFields: performanceFields,
      automatic: true,
      allowStructuralRepair: true,
      confirmedDestination: destination,
      position: roles.position,
      hints: roles.speakerHints,
      canSend: valid,
      cancellation: token,
      beforeStoryboardRequest: deferred
          ? () async {
              verify();
              final sent = _spent[roles.chapterId] ?? 0;
              if (sent >= limit ||
                  (_owner != null &&
                      !await _recovery.reserve(_owner!, _scope, id, limit))) {
                throw const AiNetworkException(
                  'STORYBOARD_REQUEST_LIMIT',
                  '本章已达到确认的分镜请求上限',
                );
              }
              verify();
              _spent[roles.chapterId] = sent + 1;
              onSend?.call();
            }
          : null,
      confirmWindowedRequests: (requests, maximum) async {
        verify();
        if (deferred) {
          final grant = _approved[id];
          if (grant == null ||
              grant.signature != source.signature ||
              grant.count != requests ||
              maximum > grant.count * 2) {
            return false;
          }
          limit = maximum;
          return true;
        }
        if (confirm == null) return false;
        final approved = await confirm(title, requests, maximum);
        verify();
        return approved;
      },
    );
    verify();
    await roles.storyboardCache.save(
      result.source ?? source,
      result.parts,
      title: title,
      scenes: result.scenes,
      stageEvidence: result.stageEvidence,
      performances: result.performances,
      speakerProfiles: result.speakerProfiles,
      aliasHints: result.aliasHints,
      beforeInsert: verify,
    );
    verify();
    return true;
  }
}
