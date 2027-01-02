import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_reading/ai_client.dart';
import 'ai_reading/ai_settings.dart';
import 'legado_http_tts_catalog.dart' show HttpTtsOption;
import 'narration_roles.dart';
import 'read_aloud_auto_cast.dart';
import 'reader_ai_features.dart';

/// One active player. No grant is exported into a narration plan or AI backup.
class ReadAloudCastSession {
  ReadAloudCastSession(this.bookId);
  final String bookId;
  static final _grantRevisions = <String, Object>{};

  /// Shared by all sessions for this book. Reconfirming the same destination
  /// still retires the confirmation held by an earlier export or request.
  Object get grantRevision => _grantRevisions.putIfAbsent(bookId, Object.new);

  String get _key =>
      'local_cast_consent_v1_${sha256.convert(utf8.encode(bookId))}';
  final _service = ReaderAiFeaturesStore.instance;
  final _settings = AiSettingsStore.instance;
  ReaderAiRequestCancellation? _pending;
  String? message;

  PortraitDestination? get destination =>
      _service.portraitDestination(ReaderAiFeature.characters);
  String _signature(PortraitDestination target) => sha256
      .convert(
        utf8.encode(
          jsonEncode([target.providerId, target.baseUrl, target.modelId]),
        ),
      )
      .toString();
  bool get allowed =>
      !_settings.device.deviceDisabled &&
      _settings.device.hasCloudConsent &&
      _settings.resolve(bookId).enabled;

  Future<bool> enabled() async {
    final prefs = await SharedPreferences.getInstance();
    if (!prefs.containsKey(_key)) return false;
    await _service.load();
    final target = destination;
    return target != null && prefs.getString(_key) == _signature(target);
  }

  /// A plan also needs explicit confirmation for this export. Never turn the
  /// ordinary per-book grant into a persistent permission for batch requests.
  Future<PortraitDestination?> planDestination() async {
    if (!await enabled() || !allowed) return null;
    return destination;
  }

  Future<void> authorize(PortraitDestination? confirmed) async {
    // Invalidate before awaiting storage so requests cannot continue while a
    // revocation is being persisted. A failed write also retires old plans.
    _grantRevisions[bookId] = Object();
    cancel();
    final prefs = await SharedPreferences.getInstance();
    if (confirmed != null) {
      await _service.load();
      if (destination != confirmed || !allowed) {
        throw StateError('选音授权或服务已变更');
      }
    }
    final saved = confirmed == null
        ? await prefs.remove(_key)
        : await prefs.setString(_key, _signature(confirmed));
    if (!saved) throw StateError('选音设置保存失败');
    message = null;
  }

  void cancel() {
    _pending?.cancel();
    _pending = null;
  }

  /// Ordinary playback or an explicitly confirmed export. Opening a book,
  /// ordinary export and prefetch never run this method.
  Future<NarrationRoles?> prepare({
    required NarrationRoles roles,
    PortraitDestination? confirmedPlanDestination,
    required bool Function() current,
    required Future<NarrationRoles> Function() reload,
    Map<String, HttpTtsOption> speakers = const {},
    required Future<Map<String, String>> Function(bool Function() valid)
    catalogue,
  }) async {
    cancel();
    message = null;
    if (!roles.enabled || roles.bookId != bookId || !current()) return null;
    final revision = grantRevision;
    final job = ReaderAiRequestCancellation();
    _pending = job;
    bool active() =>
        !job.isCancelled && identical(grantRevision, revision) && current();
    try {
      final prefs = await SharedPreferences.getInstance();
      final grant = prefs.getString(_key);
      if (grant == null || !active()) return null;
      await _service.load();
      if (!active()) return null;
      final target = destination;
      if (target == null ||
          grant != _signature(target) ||
          !allowed ||
          confirmedPlanDestination != null &&
              target != confirmedPlanDestination) {
        message = 'AI 选音已暂停，请检查本书 AI 开关及选音授权。';
        return null;
      }
      bool valid() =>
          active() &&
          allowed &&
          prefs.getString(_key) == grant &&
          destination == target;
      if (roles.castingTargets.isEmpty) return null;
      Future<Map<String, String>> loadVoices() =>
          catalogue(valid).timeout(const Duration(seconds: 5));
      var voices = await loadVoices();
      if (!valid()) return null;
      if (voices.isEmpty) {
        message = '没有可用的候选音色，本章沿用现有配音。';
        return null;
      }
      final result = await ReadAloudAutoCast.instance.assignMissing(
        scope: (bookId: bookId, engine: roles.engine, model: grant),
        enabled: true,
        canSend: valid,
        reload: reload,
        voices: () => voices,
        speakers: speakers,
        request: (request) async {
          final send = ReaderAiRequestCancellation();
          job.abortTrigger.then((_) => send.cancel());
          final choices = await _service
              .assignCastVoices(
                automatic: true,
                bookId: bookId,
                chapterId: roles.chapterId,
                request: request,
                confirmedDestination: target,
                canSend: valid,
                cancellation: send,
              )
              .timeout(
                const Duration(seconds: 12),
                onTimeout: () {
                  send.cancel();
                  throw TimeoutException('自动选音超时');
                },
              );
          if (valid()) voices = await loadVoices();
          return choices;
        },
      );
      if (!valid()) return null;
      message = switch (result.status) {
        ReadAloudAutoCastStatus.blocked => '自动选音暂缓，可手动分配音色。',
        ReadAloudAutoCastStatus.stale => '角色或音色目录已变更，已忽略本次选音。',
        ReadAloudAutoCastStatus.applied => '已自动补齐 ${result.assigned} 个音色。',
        _ => null,
      };
      return result.roles;
    } on AiNetworkException catch (error) {
      if (active()) message = '自动选音暂停，${error.message}';
    } catch (_) {
      if (active()) message = '自动选音失败，本章沿用现有配音。';
    } finally {
      // A timed-out catalogue Future may still be awaiting a vendor probe.
      // Retire its validity before dropping our handle so it cannot probe
      // additional engines after ordinary narration has resumed.
      job.cancel();
      if (identical(job, _pending)) _pending = null;
    }
    return null;
  }
}
