import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/media_item.dart';
import 'backend_service.dart';
import 'plugin_discover_migration.dart';
import 'plugin_host_ffi.dart';

/// Official plugin bundled inside the app assets and installed automatically
/// on first run (can be disabled/uninstalled by the user and restored anytime).
class BundledOfficialPlugin {
  const BundledOfficialPlugin({
    required this.id,
    required this.assetPath,
    required this.bundledVersion,
  });

  final String id;
  final String assetPath;
  final String bundledVersion;
}

const List<BundledOfficialPlugin> kBundledOfficialPlugins = [
  BundledOfficialPlugin(
    id: PluginManager.defaultOfficialPluginId,
    assetPath: 'assets/plugins/novel_official.zip',
    bundledVersion: '1.3.0',
  ),
];

/// Compares two dot-separated plugin version strings (`<0` if [a] < [b],
/// `0` if equal, `>0` if [a] > [b]).
int comparePluginSemver(String a, String b) {
  List<int> parse(String v) => v
      .split('.')
      .map((s) => int.tryParse(s.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
      .toList(growable: false);
  final pa = parse(a);
  final pb = parse(b);
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final av = i < pa.length ? pa[i] : 0;
    final bv = i < pb.length ? pb[i] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  return 0;
}

bool _isOlderSemver(String installed, String bundled) =>
    comparePluginSemver(installed, bundled) < 0;

class PluginInspection {
  const PluginInspection({
    required this.id,
    required this.name,
    required this.version,
    required this.author,
    required this.description,
    required this.apiVersion,
    required this.capabilities,
    required this.httpHosts,
    required this.signedRequestHosts,
    required this.storage,
    required this.trustLevel,
    required this.wasmSize,
    this.publisher = 'unsigned',
  });

  final String id;
  final String name;
  final String version;
  final String author;
  final String description;
  final String apiVersion;
  final List<String> capabilities;
  final List<String> httpHosts;
  final List<String> signedRequestHosts;
  final bool storage;
  final String trustLevel;
  final int wasmSize;
  final String publisher;

  bool get isOfficial => trustLevel == 'official';
  bool get isBuiltIn => kBundledOfficialPlugins.any((b) => b.id == id);
  bool get isUnsignedThirdParty =>
      !isOfficial && (publisher.isEmpty || publisher == 'unsigned');
  bool get usesSignedRequests => signedRequestHosts.isNotEmpty;

  static PluginInspection fromNative(Map<String, dynamic> raw) {
    final manifest = (raw['manifest'] as Map).cast<String, dynamic>();
    final perms = ((manifest['permissions'] as Map?) ?? const {})
        .cast<String, dynamic>();
    List<String> strList(dynamic v) => v is List
        ? v.map((e) => e.toString()).toList(growable: false)
        : const [];
    return PluginInspection(
      id: (manifest['id'] ?? '').toString(),
      name: (manifest['name'] ?? '').toString(),
      version: (manifest['version'] ?? '').toString(),
      author: (manifest['author'] ?? '').toString(),
      description: (manifest['description'] ?? '').toString(),
      apiVersion: (manifest['apiVersion'] ?? '').toString(),
      capabilities: strList(manifest['capabilities']),
      httpHosts: strList(perms['httpHosts']),
      signedRequestHosts: strList(perms['signedRequestHosts']),
      storage: perms['storage'] == true,
      trustLevel: (raw['trustLevel'] ?? 'unsigned_third_party').toString(),
      wasmSize: (raw['wasmSize'] as num?)?.toInt() ?? 0,
      publisher: (manifest['publisher'] ?? raw['publisher'] ?? 'unsigned')
          .toString(),
    );
  }
}

class InstalledPlugin {
  const InstalledPlugin({
    required this.id,
    required this.name,
    required this.version,
    required this.author,
    required this.description,
    required this.zipPath,
    required this.capabilities,
    required this.httpHosts,
    required this.signedRequestHosts,
    required this.trustLevel,
    required this.enabled,
    this.publisher = 'unsigned',
    this.revokedReason,
  });

  final String id;
  final String name;
  final String version;
  final String author;
  final String description;
  final String zipPath;
  final List<String> capabilities;
  final List<String> httpHosts;
  final List<String> signedRequestHosts;
  final String trustLevel;
  final bool enabled;
  final String publisher;
  final String? revokedReason;

  /// Storage & session isolation namespace key scoped by both source ID and
  /// publisher identity (`<id>::<publisher_or_unsigned>`).
  String get storageNamespaceKey {
    final normPub = publisher.trim().isEmpty ? 'unsigned' : publisher.trim();
    return '$id::$normPub';
  }

  String get publisherTrustLabel {
    if (isOfficial) return '官方签名';
    if (publisher.trim().isNotEmpty && publisher.trim() != 'unsigned') {
      return '第三方签名';
    }
    return '未签名第三方';
  }

  bool get isOfficial => trustLevel == 'official';
  bool get isBuiltIn => kBundledOfficialPlugins.any((b) => b.id == id);
  bool hasCapability(String cap) => capabilities.contains(cap);
  bool get supportsDiscover => hasCapability('discover');
  bool get isOfficialMediaSource =>
      id == PluginManager.defaultOfficialPluginId &&
      isOfficial &&
      publisher == officialPublisher;
  bool get supportsHome => hasCapability('home') || hasCapability('discover');
  bool get supportsSearch => hasCapability('search');
  bool get supportsCategories =>
      hasCapability('categories') || hasCapability('discover');
  bool get supportsRankings => hasCapability('rankings');
  bool get supportsDetail => hasCapability('detail');
  bool get supportsChapters => hasCapability('chapters');
  bool get supportsContent => hasCapability('content');
  bool get supportsBookReviews =>
      hasCapability('bookReviews') || hasCapability('comments');
  bool get supportsChapterReviews => hasCapability('chapterReviews');
  bool get supportsCommentReplies => hasCapability('commentReplies');
  bool get supportsNovelFullChain =>
      supportsSearch && supportsDetail && supportsChapters && supportsContent;
  bool get supportsAudio => hasCapability('audio');
  bool get supportsDrama => hasCapability('drama');
  bool get supportsMotionComic => hasCapability('motion_comic');
  bool get supportsComic => hasCapability('comic');
  bool get supportsAllFiveMediaTypes =>
      supportsNovelFullChain &&
      supportsAudio &&
      supportsDrama &&
      supportsMotionComic &&
      supportsComic;
  bool get isRevoked => revokedReason != null && revokedReason!.isNotEmpty;

  List<String> get capabilityLabels {
    final labels = <String>[];
    if (supportsHome) labels.add('首页');
    if (supportsDiscover) labels.add('题材发现');
    if (supportsSearch) labels.add('搜索');
    if (supportsCategories) labels.add('分类');
    if (supportsRankings) labels.add('榜单');
    if (supportsDetail) labels.add('详情');
    if (supportsChapters && supportsContent) labels.add('正文');
    if (supportsBookReviews) labels.add('评论');
    if (hasCapability('audio')) labels.add('听书');
    if (hasCapability('drama')) labels.add('短剧');
    if (hasCapability('motion_comic')) labels.add('漫剧');
    if (hasCapability('comic')) labels.add('漫画');
    return labels;
  }

  InstalledPlugin copyWith({bool? enabled, String? revokedReason}) =>
      InstalledPlugin(
        id: id,
        name: name,
        version: version,
        author: author,
        description: description,
        zipPath: zipPath,
        capabilities: capabilities,
        httpHosts: httpHosts,
        signedRequestHosts: signedRequestHosts,
        trustLevel: trustLevel,
        enabled: enabled ?? this.enabled,
        publisher: publisher,
        revokedReason: revokedReason ?? this.revokedReason,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'author': author,
    'description': description,
    'zipPath': zipPath,
    'capabilities': capabilities,
    'httpHosts': httpHosts,
    'signedRequestHosts': signedRequestHosts,
    'trustLevel': trustLevel,
    'enabled': enabled,
    'publisher': publisher,
  };

  static InstalledPlugin fromJson(Map<String, dynamic> j) {
    List<String> strList(dynamic v) => v is List
        ? v.map((e) => e.toString()).toList(growable: false)
        : const [];
    return InstalledPlugin(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      version: (j['version'] ?? '').toString(),
      author: (j['author'] ?? '').toString(),
      description: (j['description'] ?? '').toString(),
      zipPath: (j['zipPath'] ?? '').toString(),
      capabilities: strList(j['capabilities']),
      httpHosts: strList(j['httpHosts']),
      signedRequestHosts: strList(j['signedRequestHosts']),
      trustLevel: (j['trustLevel'] ?? 'unsigned_third_party').toString(),
      enabled: j['enabled'] == true,
      publisher: (j['publisher'] ?? 'unsigned').toString(),
    );
  }
}

class PluginDiscoverItem {
  const PluginDiscoverItem({
    required this.bookId,
    required this.title,
    required this.author,
    required this.category,
    required this.intro,
    required this.latestChapter,
    required this.status,
    required this.tags,
    this.coverUrl = '',
    this.hot = '',
    this.wordCount = 0,
  });

  final String bookId;
  final String title;
  final String author;
  final String category;
  final String intro;
  final String latestChapter;
  final String status;
  final List<String> tags;
  final String coverUrl;
  final String hot;
  final int wordCount;

  /// Map cleanly into the app's native [MediaItem] so built-in [HomeMediaCard]
  /// renders cover, author, heat, tags, and length identically, while
  /// gracefully degrading when a third-party plugin omits optional fields.
  MediaItem toMediaItem({String kind = 'book', String source = 'plugin'}) {
    final normStatus = status.trim().toLowerCase();
    final creationStatus = normStatus == 'completed' || normStatus == '完结'
        ? 0
        : (normStatus == 'ongoing' || normStatus == '连载' ? 1 : -1);
    final badgeText = category.trim().isNotEmpty
        ? category.trim()
        : (tags.isNotEmpty ? tags.first : '');
    final heatText = hot.trim();
    final scoreMatch = RegExp(r'^(\d+(?:\.\d+)?)\s*分?$').firstMatch(heatText);
    final parsedScore = scoreMatch != null
        ? double.tryParse(scoreMatch.group(1)!)
        : null;
    return MediaItem(
      id: bookId,
      title: title.trim().isEmpty ? '未命名作品' : title.trim(),
      cover: coverUrl.trim(),
      author: author.trim(),
      badge: badgeText,
      ep: latestChapter.trim().isNotEmpty ? latestChapter.trim() : heatText,
      kind: kind,
      readCount: parsedScore == null ? heatText : '',
      creationStatus: creationStatus,
      wordNumber: wordCount,
      score: parsedScore,
      intro: intro.trim(),
      categories: tags.isNotEmpty
          ? tags
          : (category.trim().isNotEmpty ? [category.trim()] : const []),
      rankTags: heatText.isNotEmpty ? [heatText] : const [],
      source: source,
    );
  }

  Map<String, dynamic> toJson() => {
    'bookId': bookId,
    'title': title,
    'author': author,
    'category': category,
    'intro': intro,
    'latestChapter': latestChapter,
    'status': status,
    'tags': tags,
    'coverUrl': coverUrl,
    'hot': hot,
    'wordCount': wordCount,
  };

  static PluginDiscoverItem fromJson(Map<String, dynamic> j) =>
      PluginDiscoverItem(
        bookId: (j['bookId'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        author: (j['author'] ?? '').toString(),
        category: (j['category'] ?? '').toString(),
        intro: (j['intro'] ?? '').toString(),
        latestChapter: (j['latestChapter'] ?? '').toString(),
        status: (j['status'] ?? 'unknown').toString(),
        tags: (j['tags'] is List)
            ? (j['tags'] as List)
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList(growable: false)
            : const [],
        coverUrl: (j['coverUrl'] ?? j['cover'] ?? j['thumbUrl'] ?? '')
            .toString()
            .trim(),
        hot: (j['hot'] ?? j['score'] ?? j['heat'] ?? j['subInfo'] ?? '')
            .toString()
            .trim(),
        wordCount: (j['wordCount'] as num?)?.toInt() ?? 0,
      );
}

class PluginDiscoverResult {
  const PluginDiscoverResult({
    required this.items,
    required this.fuel,
    required this.elapsedMs,
    required this.queryKey,
  });

  final List<PluginDiscoverItem> items;
  final int fuel;
  final double elapsedMs;
  final String queryKey;
}

class PluginBookDetail {
  const PluginBookDetail({
    required this.bookId,
    required this.title,
    required this.author,
    required this.intro,
    required this.category,
    required this.status,
    required this.wordCount,
    required this.chapterCount,
    required this.latestChapter,
    this.coverUrl = '',
    this.score = '',
    this.tags = const [],
  });

  final String bookId;
  final String title;
  final String author;
  final String intro;
  final String category;
  final String status;
  final int wordCount;
  final int chapterCount;
  final String latestChapter;
  final String coverUrl;
  final String score;
  final List<String> tags;

  static PluginBookDetail fromJson(Map<String, dynamic> j) => PluginBookDetail(
    bookId: (j['bookId'] ?? '').toString(),
    title: (j['title'] ?? '').toString(),
    author: (j['author'] ?? '').toString(),
    intro: (j['intro'] ?? '').toString(),
    category: (j['category'] ?? '').toString(),
    status: (j['status'] ?? 'unknown').toString(),
    wordCount: (j['wordCount'] as num?)?.toInt() ?? 0,
    chapterCount: (j['chapterCount'] as num?)?.toInt() ?? 0,
    latestChapter: (j['latestChapter'] ?? '').toString(),
    coverUrl: (j['coverUrl'] ?? j['cover'] ?? j['thumbUrl'] ?? '')
        .toString()
        .trim(),
    score: (j['score'] ?? j['hot'] ?? '').toString().trim(),
    tags: (j['tags'] is List)
        ? (j['tags'] as List)
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList(growable: false)
        : const [],
  );
}

class PluginChapterItem {
  const PluginChapterItem({
    required this.chapterId,
    required this.title,
    required this.index,
    required this.volume,
  });

  final String chapterId;
  final String title;
  final int index;
  final String volume;

  static PluginChapterItem fromJson(Map<String, dynamic> j) =>
      PluginChapterItem(
        chapterId: (j['chapterId'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        index: (j['index'] as num?)?.toInt() ?? 0,
        volume: (j['volume'] ?? '').toString(),
      );
}

class PluginChapterContent {
  const PluginChapterContent({
    required this.bookId,
    required this.chapterId,
    required this.title,
    required this.paragraphs,
  });

  final String bookId;
  final String chapterId;
  final String title;
  final List<String> paragraphs;

  static PluginChapterContent fromJson(Map<String, dynamic> j) {
    final blocks = (j['blocks'] as List?) ?? const [];
    final paras = <String>[];
    for (final b in blocks) {
      if (b is Map) {
        final text = (b['text'] ?? '').toString().trim();
        if (text.isNotEmpty) paras.add(text);
      }
    }
    return PluginChapterContent(
      bookId: (j['bookId'] ?? '').toString(),
      chapterId: (j['chapterId'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      paragraphs: paras,
    );
  }
}

class PluginCategoryItem {
  const PluginCategoryItem({
    required this.id,
    required this.name,
    this.count = 0,
    this.cover = '',
  });

  final String id;
  final String name;
  final int count;
  final String cover;

  static PluginCategoryItem fromJson(Map<String, dynamic> j) =>
      PluginCategoryItem(
        id: (j['id'] ?? j['categoryId'] ?? '').toString(),
        name: (j['name'] ?? j['title'] ?? '').toString(),
        count: (j['count'] as num?)?.toInt() ?? 0,
        cover: (j['cover'] ?? '').toString(),
      );
}

class PluginRankItem {
  const PluginRankItem({
    required this.rank,
    required this.bookId,
    required this.title,
    required this.author,
    this.score = '',
    this.category = '',
    this.intro = '',
    this.coverUrl = '',
    this.tags = const [],
    this.wordCount = 0,
  });

  final int rank;
  final String bookId;
  final String title;
  final String author;
  final String score;
  final String category;
  final String intro;
  final String coverUrl;
  final List<String> tags;
  final int wordCount;

  PluginDiscoverItem toDiscoverItem() => PluginDiscoverItem(
    bookId: bookId,
    title: title,
    author: author,
    category: category,
    intro: intro,
    latestChapter: '',
    status: 'unknown',
    tags: tags,
    coverUrl: coverUrl,
    hot: score,
    wordCount: wordCount,
  );

  static PluginRankItem fromJson(Map<String, dynamic> j, int fallbackRank) =>
      PluginRankItem(
        rank: (j['rank'] as num?)?.toInt() ?? fallbackRank,
        bookId: (j['bookId'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        author: (j['author'] ?? '').toString(),
        score: (j['score'] ?? j['hot'] ?? '').toString().trim(),
        category: (j['category'] ?? '').toString(),
        intro: (j['intro'] ?? '').toString(),
        coverUrl: (j['coverUrl'] ?? j['cover'] ?? j['thumbUrl'] ?? '')
            .toString()
            .trim(),
        tags: (j['tags'] is List)
            ? (j['tags'] as List)
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList(growable: false)
            : const [],
        wordCount: (j['wordCount'] as num?)?.toInt() ?? 0,
      );
}

class PluginCommentItem {
  const PluginCommentItem({
    required this.commentId,
    required this.author,
    required this.content,
    this.likes = 0,
    this.createdAt = '',
  });

  final String commentId;
  final String author;
  final String content;
  final int likes;
  final String createdAt;

  static PluginCommentItem fromJson(Map<String, dynamic> j) =>
      PluginCommentItem(
        commentId: (j['commentId'] ?? j['id'] ?? '').toString(),
        author: (j['author'] ?? j['userName'] ?? '匿名书友').toString(),
        content: (j['content'] ?? j['text'] ?? '').toString(),
        likes: (j['likes'] as num?)?.toInt() ?? 0,
        createdAt: (j['createdAt'] ?? j['time'] ?? '').toString(),
      );
}

/// Health state of the default built-in official full-media plugin.
enum DefaultPluginStatus { ready, disabled, missing, corrupted }

class PluginManager extends ChangeNotifier {
  PluginManager._();

  static final PluginManager instance = PluginManager._();
  static const String defaultOfficialPluginId = 'org.fqapp.novel_official';
  static const _prefsKey = 'fq_installed_plugins_v1';
  static const _activeSourcePrefsKey = 'fq_active_book_source_id_v1';
  static const _uninstalledBuiltInPrefsKey =
      'fq_uninstalled_builtin_plugins_v1';
  static const _discoverPrefsKey = 'fq_official_discover_enabled_v1';

  final List<InstalledPlugin> _plugins = [];
  final Set<String> _uninstalledBuiltInIds = {};
  final Set<String> _corruptedPluginIds = {};
  final Set<String> _loadedPluginKeys = {};
  String? _activeSourceId;
  bool _officialDiscoverEnabled = true;
  bool _ready = false;
  Future<void>? _initFuture;

  String _loadKeyFor(InstalledPlugin plugin) =>
      '${plugin.id}@${plugin.version}:${plugin.zipPath}';

  void _invalidateLoadedPlugin(String id) {
    _loadedPluginKeys.removeWhere((k) => k.startsWith('$id@'));
  }

  bool get isInitialized => _ready;

  /// In production builds, strict book-source separation is always enabled:
  /// the app body never calls direct Fanqie content endpoints and routes
  /// default content through the built-in official plugin
  /// (`org.fqapp.novel_official`).
  ///
  /// In `FLUTTER_TEST`, defaults to `false` so existing legacy `HomePage` unit
  /// tests that inject mock `HomeNotifier` loaders stay untouched; source
  /// separation tests set [sourceSeparationOverride] = `true`.
  @visibleForTesting
  bool? sourceSeparationOverride;

  bool get sourceSeparationEnabled =>
      sourceSeparationOverride ??
      !Platform.environment.containsKey('FLUTTER_TEST');

  @visibleForTesting
  PluginInspection Function(String zipPath)? inspectZipOverride;

  @visibleForTesting
  Future<Directory> Function()? documentsDirOverride;

  @visibleForTesting
  Future<Uint8List> Function(String assetPath)? assetBytesLoaderOverride;

  @visibleForTesting
  bool allowBuiltInInstallInTest = false;

  List<InstalledPlugin> get plugins => List.unmodifiable(_plugins);

  InstalledPlugin? findById(String id) {
    for (final item in _plugins) {
      if (item.id == id) return item;
    }
    return null;
  }

  InstalledPlugin? findItemSource(String id) {
    final plugin = findById(id);
    if (id != retiredDiscoverId || plugin != null) return plugin;
    final official = findById(defaultOfficialPluginId);
    return official?.isOfficialMediaSource == true ? official : null;
  }

  /// True if [plugin] is known corrupted (missing/empty ZIP file on disk or
  /// previously failed native ZIP/SHA-256/WASM verification).
  bool isPluginCorrupted(InstalledPlugin plugin) {
    if (_corruptedPluginIds.contains(plugin.id)) return true;
    if (Platform.environment.containsKey('FLUTTER_TEST') &&
        documentsDirOverride == null) {
      return false;
    }
    try {
      final f = File(plugin.zipPath);
      return !f.existsSync() || f.lengthSync() <= 0;
    } catch (_) {
      return true;
    }
  }

  /// Current availability state of the default official full-media plugin.
  DefaultPluginStatus get defaultOfficialPluginStatus {
    final item = findById(defaultOfficialPluginId);
    if (item == null) return DefaultPluginStatus.missing;
    if (!item.enabled || item.isRevoked) return DefaultPluginStatus.disabled;
    if (isPluginCorrupted(item)) return DefaultPluginStatus.corrupted;
    return DefaultPluginStatus.ready;
  }

  /// True when at least one bundled official plugin is missing or corrupted and
  /// can be restored via [restoreDefaultPlugins].
  bool get hasMissingBuiltInPlugins => kBundledOfficialPlugins.any((b) {
    final existing = findById(b.id);
    return existing == null || isPluginCorrupted(existing);
  });

  /// Currently selected first-class book source plugin ID, or `null` when
  /// using the default official plugin (in strict separation mode).
  String? get activeSourceId => _activeSourceId;

  /// Explicitly selected enabled & healthy plugin source, or `null` when no
  /// explicit plugin is chosen.
  InstalledPlugin? get activePlugin {
    final id = _activeSourceId;
    if (id == null || id.isEmpty) return null;
    for (final item in _plugins) {
      if (item.id == id &&
          item.enabled &&
          !item.isRevoked &&
          !isPluginCorrupted(item)) {
        return item;
      }
    }
    return null;
  }

  /// Effective WASM plugin driving Home/Search/Category/Rank/Detail/Players:
  /// - Returns the explicitly selected enabled & healthy plugin if set.
  /// - In strict source-separation mode, when [activeSourceId] is `null`
  ///   (seamless upgrade for existing users), automatically resolves to the
  ///   built-in default official plugin (`org.fqapp.novel_official`) if healthy.
  /// - Returns `null` when the default official plugin is disabled, missing,
  ///   or corrupted (triggering explicit recovery UI instead of direct Fanqie).
  InstalledPlugin? get effectiveActivePlugin {
    final explicit = activePlugin;
    if (explicit != null) return explicit;
    if (!sourceSeparationEnabled) return null;
    if (defaultOfficialPluginStatus == DefaultPluginStatus.ready) {
      return findById(defaultOfficialPluginId);
    }
    return null;
  }

  /// Resolves the healthy enabled WASM plugin responsible for a shelf/history
  /// item's [source]:
  /// - Explicit third-party plugin ID -> returns that plugin only if installed,
  ///   enabled, and healthy (never silently falls back to direct Fanqie APIs).
  /// - Legacy `'fanqie'`, empty, or [defaultOfficialPluginId] -> returns the
  ///   built-in default official plugin if installed, enabled, and healthy.
  InstalledPlugin? resolvePluginForItemSource(String source) {
    final trimmed = source.trim();
    if (trimmed.isNotEmpty &&
        trimmed != 'fanqie' &&
        trimmed != defaultOfficialPluginId) {
      final specific = findItemSource(trimmed);
      if (specific != null &&
          specific.enabled &&
          !specific.isRevoked &&
          !isPluginCorrupted(specific)) {
        return specific;
      }
      return null;
    }
    if (defaultOfficialPluginStatus == DefaultPluginStatus.ready) {
      return findById(defaultOfficialPluginId);
    }
    return null;
  }

  @visibleForTesting
  void markCorruptedForTest(String pluginId) {
    _corruptedPluginIds.add(pluginId);
    notifyListeners();
  }

  /// One-tap recovery for the default official plugin from unavailable state:
  /// - If disabled -> re-enables it and selects it as active source.
  /// - If missing or corrupted -> restores from bundled APK assets and enables.
  Future<InstalledPlugin?> recoverDefaultOfficialPlugin() async {
    await init();
    final status = defaultOfficialPluginStatus;
    if (status == DefaultPluginStatus.disabled) {
      await setEnabled(defaultOfficialPluginId, true);
    } else if (status == DefaultPluginStatus.missing ||
        status == DefaultPluginStatus.corrupted) {
      await restoreDefaultPlugins(forceReplaceCorrupted: true);
    }
    final recovered = findById(defaultOfficialPluginId);
    if (recovered != null &&
        recovered.enabled &&
        !isPluginCorrupted(recovered)) {
      _activeSourceId = defaultOfficialPluginId;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_activeSourcePrefsKey, defaultOfficialPluginId);
      notifyListeners();
      return recovered;
    }
    return null;
  }

  /// Switch the active first-class book source. Pass `null` to return to the
  /// built-in default source.
  Future<void> setActiveSource(String? pluginId) async {
    await init();
    final normalized = (pluginId == null || pluginId.trim().isEmpty)
        ? null
        : pluginId.trim();
    if (normalized != null) {
      final exists = _plugins.any(
        (p) => p.id == normalized && p.enabled && !p.isRevoked,
      );
      if (!exists) {
        throw StateError('插件未安装或未启用，无法切换为当前书源');
      }
    }
    if (_activeSourceId == normalized) return;
    _activeSourceId = normalized;
    final prefs = await SharedPreferences.getInstance();
    if (normalized == null) {
      await prefs.remove(_activeSourcePrefsKey);
    } else {
      await prefs.setString(_activeSourcePrefsKey, normalized);
    }
    notifyListeners();
  }

  InstalledPlugin? get activeDiscoverPlugin {
    for (final item in _plugins) {
      if (canDiscover(item)) return item;
    }
    return null;
  }

  bool canDiscover(InstalledPlugin item) =>
      item.enabled &&
      item.supportsDiscover &&
      !item.isRevoked &&
      (!item.isOfficialMediaSource || _officialDiscoverEnabled) &&
      !isPluginCorrupted(item);

  Future<void> setOfficialDiscoverEnabled(bool enabled) async {
    await init();
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(_discoverPrefsKey, enabled)) {
      throw StateError('保存题材发现开关失败');
    }
    _officialDiscoverEnabled = enabled;
    notifyListeners();
  }

  Future<Directory> _resolveDocsDir() async {
    final override = documentsDirOverride;
    if (override != null) return override();
    return getApplicationDocumentsDirectory();
  }

  Future<Uint8List> _loadAssetBytes(String assetPath) async {
    final override = assetBytesLoaderOverride;
    if (override != null) return override(assetPath);
    final data = await rootBundle.load(assetPath);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  Future<void> _configureStorageRoot() async {
    if (Platform.environment.containsKey('FLUTTER_TEST') &&
        documentsDirOverride == null) {
      return;
    }
    try {
      final docsDir = await _resolveDocsDir();
      final storageRoot = Directory(
        p.join(docsDir.path, 'plugin_isolated_storage'),
      );
      await storageRoot.create(recursive: true);
      PluginHostFfi.tryOpen()?.setStorageRoot(storageRoot.path);
    } catch (_) {
      // Ignore if path_provider or native host is unavailable.
    }
  }

  Future<void> init() {
    if (_ready) return Future<void>.value();
    return _initFuture ??= _doInit();
  }

  Future<void> _doInit() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      _activeSourceId = prefs.getString(_activeSourcePrefsKey);
      _officialDiscoverEnabled = prefs.getBool(_discoverPrefsKey) ?? true;
      _uninstalledBuiltInIds
        ..clear()
        ..addAll(prefs.getStringList(_uninstalledBuiltInPrefsKey) ?? const []);
      if (raw != null && raw.isNotEmpty) {
        try {
          final list = jsonDecode(raw);
          if (list is List) {
            _plugins
              ..clear()
              ..addAll(
                list.whereType<Map>().map(
                  (e) => InstalledPlugin.fromJson(e.cast<String, dynamic>()),
                ),
              );
          }
        } catch (_) {
          // Ignore corrupt cache
        }
      }
      await _configureStorageRoot();
      await _ensureBuiltInPluginsInstalled();
      _ready = true;
      notifyListeners();
    } finally {
      if (!_ready) {
        _initFuture = null;
      }
    }
  }

  Future<void> _ensureBuiltInPluginsInstalled() async {
    if (Platform.environment.containsKey('FLUTTER_TEST') &&
        !allowBuiltInInstallInTest) {
      return;
    }
    for (final bundled in kBundledOfficialPlugins) {
      if (_uninstalledBuiltInIds.contains(bundled.id)) continue;
      final existing = findById(bundled.id);
      if (existing != null &&
          (!existing.isOfficialMediaSource ||
              !_isOlderSemver(existing.version, bundled.bundledVersion))) {
        continue;
      }
      try {
        await _installBundledAsset(bundled, preserveEnabled: existing?.enabled);
      } catch (error) {
        debugPrint('内置书源安装失败，保留原插件：$error');
        continue;
      }
      await _save();
    }
    await _migrateDiscover();
  }

  Future<void> _migrateDiscover() async {
    final old = findById(retiredDiscoverId);
    if (old != null &&
        (!old.isOfficial || old.publisher != officialPublisher)) {
      return;
    }
    final media = findById(defaultOfficialPluginId);
    final removed = _uninstalledBuiltInIds.contains(defaultOfficialPluginId);
    if (media == null
        ? !removed
        : !media.isOfficialMediaSource ||
              !media.supportsDiscover ||
              isPluginCorrupted(media)) {
      return;
    }
    try {
      final migration = DiscoverMigration(
        await _resolveDocsDir(),
        defaultOfficialPluginId,
      );
      final optedOut = _uninstalledBuiltInIds.contains(retiredDiscoverId);
      final selected = _activeSourceId == retiredDiscoverId;
      final prefs = await SharedPreferences.getInstance();
      final obsoleteCache = prefs.getKeys().where(
        (key) =>
            key.startsWith('fq_plugin_home_cache_v1_${retiredDiscoverId}_'),
      );
      if (old == null &&
          !optedOut &&
          !selected &&
          obsoleteCache.isEmpty &&
          !await migration.hasLeftovers()) {
        return;
      }

      if (old != null || optedOut) {
        final enabled = !optedOut && old?.enabled == true;
        if (!await prefs.setBool(_discoverPrefsKey, enabled)) return;
        _officialDiscoverEnabled = enabled;
      }
      await migration.mergeStorage();
      if (selected) {
        final saved = media == null
            ? await prefs.remove(_activeSourcePrefsKey)
            : await prefs.setString(_activeSourcePrefsKey, media.id);
        if (!saved) return;
        _activeSourceId = media?.id;
      }
      for (final key in obsoleteCache) {
        if (!await prefs.remove(key)) return;
      }
      PluginHostFfi.tryOpen()?.unloadPlugin(retiredDiscoverId);
      _invalidateLoadedPlugin(retiredDiscoverId);
      _corruptedPluginIds.remove(retiredDiscoverId);
      _plugins.removeWhere((item) => item.id == retiredDiscoverId);
      _uninstalledBuiltInIds.remove(retiredDiscoverId);
      await _save();
      await migration.cleanUp();
    } catch (error) {
      debugPrint('题材发现迁移未完成，下次启动重试：${error.runtimeType}');
    }
  }

  Future<InstalledPlugin> _installBundledAsset(
    BundledOfficialPlugin bundled, {
    bool? preserveEnabled,
  }) async {
    final docsDir = await _resolveDocsDir();
    final pluginDir = Directory(p.join(docsDir.path, 'plugins', bundled.id));
    await pluginDir.create(recursive: true);
    final targetZip = p.join(pluginDir.path, 'plugin.zip');
    final bytes = await _loadAssetBytes(bundled.assetPath);
    final staged = File('$targetZip.installing');
    final PluginInspection inspection;
    try {
      await staged.writeAsBytes(bytes, flush: true);
      inspection = inspectZip(staged.path);
      if (inspection.id != bundled.id ||
          inspection.version != bundled.bundledVersion ||
          !inspection.isOfficial ||
          inspection.publisher != officialPublisher ||
          !inspection.capabilities.contains('discover')) {
        throw StateError('内置书源与打包清单不匹配');
      }
      PluginHostFfi.tryOpen()?.unloadPlugin(bundled.id);
      _invalidateLoadedPlugin(bundled.id);
      await staged.rename(targetZip);
    } finally {
      if (await staged.exists()) await staged.delete();
    }
    final installed = InstalledPlugin(
      id: inspection.id,
      name: inspection.name,
      version: inspection.version,
      author: inspection.author,
      description: inspection.description,
      zipPath: targetZip,
      capabilities: inspection.capabilities,
      httpHosts: inspection.httpHosts,
      signedRequestHosts: inspection.signedRequestHosts,
      trustLevel: inspection.trustLevel,
      enabled: preserveEnabled ?? true,
      publisher: inspection.publisher,
    );
    _plugins.removeWhere((item) => item.id == installed.id);
    _plugins.add(installed);
    return installed;
  }

  /// Restore any missing or corrupted built-in official plugins from bundled
  /// app assets, without overwriting healthy already-installed or upgraded
  /// plugins. Returns the list of newly restored/repaired plugins.
  Future<List<InstalledPlugin>> restoreDefaultPlugins({
    bool forceReplaceCorrupted = true,
  }) async {
    await init();
    final restored = <InstalledPlugin>[];
    for (final bundled in kBundledOfficialPlugins) {
      final existing = findById(bundled.id);
      final needsRepair =
          existing != null &&
          forceReplaceCorrupted &&
          isPluginCorrupted(existing);
      if (existing != null && !needsRepair) continue;
      final item = await _installBundledAsset(
        bundled,
        preserveEnabled: existing?.enabled,
      );
      _uninstalledBuiltInIds.remove(bundled.id);
      _corruptedPluginIds.remove(bundled.id);
      restored.add(item);
    }
    await _save();
    await _migrateDiscover();
    notifyListeners();
    return restored;
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
      _prefsKey,
      jsonEncode(_plugins.map((e) => e.toJson()).toList(growable: false)),
    );
    final savedRemoved = await prefs.setStringList(
      _uninstalledBuiltInPrefsKey,
      _uninstalledBuiltInIds.toList(growable: false),
    );
    if (!saved || !savedRemoved) throw StateError('保存插件设置失败');
  }

  PluginInspection inspectZip(String zipPath) {
    final override = inspectZipOverride;
    if (override != null) return override(zipPath);
    final host = PluginHostFfi.tryOpen();
    if (host == null) {
      throw StateError('WASM 插件宿主库（fq_plugin_host）未加载');
    }
    final res = host.inspectZip(zipPath);
    if (res['ok'] != true) {
      throw StateError((res['error'] ?? 'ZIP 校验失败').toString());
    }
    return PluginInspection.fromNative(res);
  }

  /// Install a new plugin ZIP or overwrite-upgrade an existing plugin with the
  /// same ID, preserving its enabled state, active source selection, and
  /// isolated private storage/session data.
  Future<InstalledPlugin> installZip(String sourceZipPath) async {
    await init();
    final inspection = inspectZip(sourceZipPath);
    if (inspection.id == retiredDiscoverId &&
        inspection.publisher == officialPublisher) {
      throw StateError('短剧题材发现已并入官方全媒体书源，请使用「恢复默认」');
    }
    final existing = findById(inspection.id);

    // Unload any previously loaded WASM instance before replacing plugin.zip.
    if (existing != null) {
      PluginHostFfi.tryOpen()?.unloadPlugin(existing.id);
      _invalidateLoadedPlugin(existing.id);
    }

    final docsDir = await _resolveDocsDir();
    final pluginDir = Directory(p.join(docsDir.path, 'plugins', inspection.id));
    await pluginDir.create(recursive: true);
    final targetZip = p.join(pluginDir.path, 'plugin.zip');
    if (p.normalize(sourceZipPath) != p.normalize(targetZip)) {
      await File(sourceZipPath).copy(targetZip);
    }

    // Preserve user's enabled toggle when upgrading an existing plugin.
    final preservedEnabled = existing?.enabled ?? true;
    final installed = InstalledPlugin(
      id: inspection.id,
      name: inspection.name,
      version: inspection.version,
      author: inspection.author,
      description: inspection.description,
      zipPath: targetZip,
      capabilities: inspection.capabilities,
      httpHosts: inspection.httpHosts,
      signedRequestHosts: inspection.signedRequestHosts,
      trustLevel: inspection.trustLevel,
      enabled: preservedEnabled,
      publisher: inspection.publisher,
    );
    final existingIndex = _plugins.indexWhere(
      (item) => item.id == installed.id,
    );
    if (existingIndex >= 0) {
      _plugins[existingIndex] = installed;
    } else {
      _plugins.add(installed);
    }
    _uninstalledBuiltInIds.remove(installed.id);
    _corruptedPluginIds.remove(installed.id);
    await _save();
    if (installed.isOfficialMediaSource) await _migrateDiscover();
    notifyListeners();
    return installed;
  }

  /// Repair a corrupted built-in official plugin directly from bundled assets.
  Future<InstalledPlugin?> repairPlugin(String id) async {
    await init();
    BundledOfficialPlugin? target;
    for (final b in kBundledOfficialPlugins) {
      if (b.id == id) {
        target = b;
        break;
      }
    }
    if (target == null) return null;
    final existing = findById(id);
    final repaired = await _installBundledAsset(
      target,
      preserveEnabled: existing?.enabled ?? true,
    );
    _uninstalledBuiltInIds.remove(id);
    _corruptedPluginIds.remove(id);
    await _save();
    await _migrateDiscover();
    notifyListeners();
    return repaired;
  }

  Future<void> setEnabled(String id, bool enabled) async {
    await init();
    final idx = _plugins.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    _plugins[idx] = _plugins[idx].copyWith(enabled: enabled);
    if (!enabled) {
      PluginHostFfi.tryOpen()?.unloadPlugin(id);
      _invalidateLoadedPlugin(id);
      if (_activeSourceId == id && id != defaultOfficialPluginId) {
        _activeSourceId = null;
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_activeSourcePrefsKey);
      }
    }
    await _save();
    notifyListeners();
  }

  Future<void> uninstall(String id) async {
    await init();
    final idx = _plugins.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    final removed = _plugins.removeAt(idx);
    PluginHostFfi.tryOpen()?.unloadPlugin(id);
    _invalidateLoadedPlugin(id);
    if (_activeSourceId == id) {
      _activeSourceId = null;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_activeSourcePrefsKey);
    }
    if (kBundledOfficialPlugins.any((b) => b.id == id)) {
      _uninstalledBuiltInIds.add(id);
    }
    try {
      final dir = File(removed.zipPath).parent;
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
    await _save();
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _plugins.clear();
    _uninstalledBuiltInIds.clear();
    _corruptedPluginIds.clear();
    _loadedPluginKeys.clear();
    _activeSourceId = null;
    _officialDiscoverEnabled = true;
    _ready = false;
    _initFuture = null;
    sourceSeparationOverride = null;
    inspectZipOverride = null;
    documentsDirOverride = null;
    assetBytesLoaderOverride = null;
    allowBuiltInInstallInTest = false;
  }

  Future<PluginDiscoverResult> discover(
    InstalledPlugin plugin, {
    String genre = '全部',
    int limit = 20,
  }) async {
    if (!canDiscover(plugin)) throw StateError('题材发现未启用或不可用');
    final res = await _invokeRaw(plugin, 'discover', {
      'channel': 'short_drama',
      'category': 'all',
      'filters': {
        'genre': genre == '全部' ? '0' : genre,
        'region': '0',
        'year': '0',
        'status': '0',
        'sort': 'hot',
        'payType': 'free',
      },
      'cursor': null,
      'limit': limit,
    });
    final envelope = jsonDecode((res['response'] ?? '{}').toString()) as Map;
    if (envelope['ok'] != true) {
      throw StateError((envelope['error'] ?? '插件返回错误').toString());
    }
    final data = (envelope['data'] as Map).cast<String, dynamic>();
    final rawItems = (data['items'] as List?) ?? const [];
    return PluginDiscoverResult(
      items: rawItems
          .whereType<Map>()
          .map((e) => PluginDiscoverItem.fromJson(e.cast<String, dynamic>()))
          .toList(growable: false),
      fuel: (res['fuel'] as num?)?.toInt() ?? 0,
      elapsedMs: (res['elapsedMs'] as num?)?.toDouble() ?? 0,
      queryKey: (data['queryKey'] ?? '').toString(),
    );
  }

  Future<Map<String, dynamic>> _invokeRaw(
    InstalledPlugin plugin,
    String op,
    Map<String, dynamic> req,
  ) async {
    if (isPluginCorrupted(plugin)) {
      PluginHostFfi.tryOpen()?.unloadPlugin(plugin.id);
      _invalidateLoadedPlugin(plugin.id);
      _corruptedPluginIds.add(plugin.id);
      notifyListeners();
      throw StateError('插件文件缺失或已损坏，请修复或恢复默认插件');
    }
    final host = PluginHostFfi.tryOpen();
    if (host == null) {
      throw StateError('WASM 插件宿主库未加载');
    }
    if (!Platform.environment.containsKey('FLUTTER_TEST') &&
        plugin.signedRequestHosts.isNotEmpty &&
        !BackendService.instance.isRunning) {
      await BackendService.instance.start();
    }
    final baseUrl = BackendService.instance.baseUrl;
    final loadKey = _loadKeyFor(plugin);
    final needsLoad = !_loadedPluginKeys.contains(loadKey);
    final res = await PluginHostFfi.invokeInIsolate(
      zipPath: plugin.zipPath,
      pluginId: plugin.id,
      op: op,
      req: req,
      needsLoad: needsLoad,
      coreProxyBaseUrl: baseUrl.isNotEmpty ? baseUrl : null,
    );
    if (res['stage'] == 'load' && res['ok'] != true) {
      final err = (res['error'] ?? '插件加载失败').toString();
      _invalidateLoadedPlugin(plugin.id);
      _corruptedPluginIds.add(plugin.id);
      notifyListeners();
      throw StateError(err);
    }
    if (res['ok'] != true) {
      throw StateError((res['error'] ?? '插件调用失败').toString());
    }
    _loadedPluginKeys.add(loadKey);
    _corruptedPluginIds.remove(plugin.id);
    return res;
  }

  Future<Map<String, dynamic>> _invokeEnvelope(
    InstalledPlugin plugin,
    String op,
    Map<String, dynamic> req,
  ) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final res = await _invokeRaw(plugin, op, req);
      final envelope = jsonDecode((res['response'] ?? '{}').toString()) as Map;
      if (envelope['ok'] == true) {
        return (envelope['data'] as Map).cast<String, dynamic>();
      }
      final errStr = (envelope['error'] ?? '插件返回错误').toString();
      if (attempt == 0 && errStr.contains('Connection refused')) {
        await Future<void>.delayed(const Duration(seconds: 2));
        continue;
      }
      throw StateError(errStr);
    }
    throw StateError('插件调用失败');
  }

  Future<List<PluginDiscoverItem>> search(
    InstalledPlugin plugin,
    String query, {
    int limit = 20,
  }) async {
    final data = await _invokeEnvelope(plugin, 'search', {
      'query': query,
      'cursor': null,
      'limit': limit,
    });
    final rawItems = (data['items'] as List?) ?? const [];
    return rawItems
        .whereType<Map>()
        .map((e) => PluginDiscoverItem.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  Future<PluginBookDetail> detail(InstalledPlugin plugin, String bookId) async {
    final data = await _invokeEnvelope(plugin, 'detail', {'bookId': bookId});
    return PluginBookDetail.fromJson(data);
  }

  Future<List<PluginChapterItem>> chapters(
    InstalledPlugin plugin,
    String bookId,
  ) async {
    final data = await _invokeEnvelope(plugin, 'chapters', {
      'bookId': bookId,
      'cursor': null,
      'limit': 500,
    });
    final raw = (data['chapters'] as List?) ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => PluginChapterItem.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  Future<PluginChapterContent> content(
    InstalledPlugin plugin,
    String bookId,
    String chapterId,
  ) async {
    final data = await _invokeEnvelope(plugin, 'content', {
      'bookId': bookId,
      'chapterId': chapterId,
    });
    return PluginChapterContent.fromJson(data);
  }

  Future<List<PluginDiscoverItem>> home(
    InstalledPlugin plugin, {
    String channel = 'recommend',
    int offset = 0,
    int limit = 20,
  }) async {
    final op = plugin.hasCapability('home') ? 'home' : 'discover';
    final data = await _invokeEnvelope(plugin, op, {
      'channel': channel,
      'offset': offset,
      'limit': limit,
    });
    final rawItems = (data['items'] as List?) ?? const [];
    return rawItems
        .whereType<Map>()
        .map((e) => PluginDiscoverItem.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  Future<List<PluginCategoryItem>> categories(
    InstalledPlugin plugin, {
    int tab = 0,
  }) async {
    final op = plugin.hasCapability('categories') ? 'categories' : 'discover';
    final data = await _invokeEnvelope(plugin, op, {'tab': tab});
    final rawCats =
        (data['categories'] as List?) ?? (data['items'] as List?) ?? const [];
    return rawCats
        .whereType<Map>()
        .map((e) => PluginCategoryItem.fromJson(e.cast<String, dynamic>()))
        .where((c) => c.name.isNotEmpty)
        .toList(growable: false);
  }

  Future<List<PluginRankItem>> rankings(
    InstalledPlugin plugin, {
    String rankId = 'default',
    int offset = 0,
    int limit = 20,
  }) async {
    final data = await _invokeEnvelope(plugin, 'rankings', {
      'rankId': rankId,
      'offset': offset,
      'limit': limit,
    });
    final rawItems = (data['items'] as List?) ?? const [];
    final out = <PluginRankItem>[];
    for (var i = 0; i < rawItems.length; i++) {
      final item = rawItems[i];
      if (item is Map) {
        out.add(PluginRankItem.fromJson(item.cast<String, dynamic>(), i + 1));
      }
    }
    return out;
  }

  Future<List<PluginCommentItem>> bookComments(
    InstalledPlugin plugin,
    String bookId, {
    int offset = 0,
    int limit = 20,
  }) async {
    final op = plugin.hasCapability('bookReviews') ? 'bookReviews' : 'comments';
    final data = await _invokeEnvelope(plugin, op, {
      'bookId': bookId,
      'offset': offset,
      'limit': limit,
    });
    final rawItems =
        (data['comments'] as List?) ?? (data['items'] as List?) ?? const [];
    return rawItems
        .whereType<Map>()
        .map((e) => PluginCommentItem.fromJson(e.cast<String, dynamic>()))
        .where((c) => c.content.isNotEmpty)
        .toList(growable: false);
  }

  List<String> getLogs(String pluginId) {
    return PluginHostFfi.tryOpen()?.getLogs(pluginId) ?? const [];
  }

  /// Trigger an unauthorized-domain HTTP request and a signed-request burst
  /// so the host records `[BLOCKED]` and `[RATE_LIMIT]` entries in plugin logs.
  void runSandboxSelfCheck(InstalledPlugin plugin) {
    final host = PluginHostFfi.tryOpen();
    if (host == null) return;
    host.loadPlugin(plugin.zipPath);
    host.invoke(plugin.id, 'test_http_blocked', const {});
    for (var i = 0; i < 12; i++) {
      host.invoke(plugin.id, 'test_signed_http', const {});
    }
  }

  /// Clear all isolated private KV storage and session data for this plugin's
  /// `(plugin_id, publisher)` namespace.
  bool clearPrivateData(InstalledPlugin plugin) {
    final host = PluginHostFfi.tryOpen();
    if (host == null) return false;
    return host.clearPrivateData(plugin.id, plugin.publisher);
  }

  /// Run an on-device isolation check verifying that writing a probe key to
  /// `(plugin.id, plugin.publisher)` cannot be read by another publisher of the
  /// same plugin ID or by another plugin under the same publisher.
  Map<String, dynamic> verifyStorageIsolation(InstalledPlugin plugin) {
    final host = PluginHostFfi.tryOpen();
    if (host == null) {
      return {'ok': false, 'error': 'WASM 宿主库未加载'};
    }
    const probeKey = '_isolation_probe';
    final probeVal = 'secret_${DateTime.now().millisecondsSinceEpoch}';
    final otherPub = plugin.publisher == 'unsigned'
        ? 'official:org.fqapp.other'
        : 'unsigned';
    final otherId = '${plugin.id}.peer';

    final wrote = host.kvSet(plugin.id, plugin.publisher, probeKey, probeVal);
    final selfRead = host.kvGet(plugin.id, plugin.publisher, probeKey);
    final diffPubRead = host.kvGet(plugin.id, otherPub, probeKey);
    final diffIdRead = host.kvGet(otherId, plugin.publisher, probeKey);

    final isolated =
        wrote &&
        selfRead['value'] == probeVal &&
        diffPubRead['value'] == null &&
        diffIdRead['value'] == null;
    return {
      'ok': isolated,
      'selfNamespace': selfRead['namespaceHash'] ?? '',
      'selfValue': selfRead['value'],
      'diffPublisherNamespace': diffPubRead['namespaceHash'] ?? '',
      'diffPublisherValue': diffPubRead['value'],
      'diffSourceNamespace': diffIdRead['namespaceHash'] ?? '',
      'diffSourceValue': diffIdRead['value'],
    };
  }
}
