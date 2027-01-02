import 'dart:convert';

import 'ai_reading/ai_client.dart' show AiNetworkException;
import 'ai_reading/ai_settings.dart';
import 'narration_roles.dart';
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
  ReadAloudPlanStoryboard(this.bookId, this.destination, this.confirmWindows) {
    _route = _routeSnapshot;
    _settings.addListener(_checkConsent);
    _service.addListener(_checkConsent);
    _checkConsent();
  }

  final String bookId;
  final PortraitDestination destination;
  final ConfirmStoryboardWindows? confirmWindows;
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
    if (confirm == null) return;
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
    if (count <= 1) return;
    final accepted = await confirm(title, count, 2 * count);
    verify();
    if (!accepted) {
      throw const AiNetworkException(
        'WINDOW_CONSENT_REQUIRED',
        '未确认长章节分段请求，已中止准备',
      );
    }
    _approved[roles.chapterId] = (signature: source.signature, count: count);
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
    if (_allowed(bookId) != destination || _routeSnapshot != _route) cancel();
  }

  void cancel() => _token.cancel();

  bool get cancelled => _token.isCancelled;

  // A pause retires just the in-flight chapter. Revocation retires the
  // entire session even if the same model is authorized again later.
  void interrupt() {
    if (_token.isCancelled) return;
    _token.cancel();
    _token = ReaderAiRequestCancellation();
  }

  void dispose() {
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
          ? () {
              verify();
              final sent = _spent[roles.chapterId] ?? 0;
              if (sent >= limit) {
                throw const AiNetworkException(
                  'STORYBOARD_REQUEST_LIMIT',
                  '本章已达到确认的分镜请求上限',
                );
              }
              _spent[roles.chapterId] = sent + 1;
              onSend?.call();
            }
          : null,
      confirmWindowedRequests: (requests, maximum) async {
        verify();
        if (deferred) {
          final grant = _approved[roles.chapterId];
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
