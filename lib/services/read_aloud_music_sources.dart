import 'narration_mix.dart';
import 'platform_channel.dart';

class ReadAloudMusicCandidate {
  const ReadAloudMusicCandidate({
    required this.uri,
    required this.rootUri,
    required this.name,
    required this.title,
    this.artist = '',
    this.album = '',
    this.mime = '',
    this.coverPath = '',
    this.size,
    this.modifiedMs,
    this.durationMs,
    this.supported = false,
    this.reason,
    this.directoryUri = '',
    this.relativePath = const [],
  });
  final String uri, rootUri, name, title, artist, album, mime, coverPath;
  final int? size, modifiedMs, durationMs;
  final bool supported;
  final String? reason;
  final String directoryUri;
  final List<String> relativePath;
  factory ReadAloudMusicCandidate.fromMap(Map raw) => ReadAloudMusicCandidate(
    uri: raw['uri'] as String? ?? '',
    rootUri: raw['rootUri'] as String? ?? '',
    name: raw['name'] as String? ?? '',
    title: raw['title'] as String? ?? raw['name'] as String? ?? '',
    artist: raw['artist'] as String? ?? '',
    album: raw['album'] as String? ?? '',
    mime: raw['mime'] as String? ?? '',
    coverPath: raw['coverPath'] as String? ?? '',
    size: (raw['size'] as num?)?.toInt(),
    modifiedMs: (raw['modifiedMs'] as num?)?.toInt(),
    durationMs: (raw['durationMs'] as num?)?.toInt(),
    supported: raw['supported'] == true,
    reason: raw['reason'] as String?,
    directoryUri:
        raw['directoryUri'] as String? ?? raw['rootUri'] as String? ?? '',
    relativePath: List.unmodifiable(
      (raw['relativePath'] as List? ?? const []).whereType<String>(),
    ),
  );
}

class ReadAloudMusicDirectory {
  const ReadAloudMusicDirectory({
    required this.uri,
    required this.name,
    this.parentUri,
    this.relativePath = const [],
  });
  final String uri, name;
  final String? parentUri;
  final List<String> relativePath;
  factory ReadAloudMusicDirectory.fromMap(Map raw) => ReadAloudMusicDirectory(
    uri: raw['uri'] as String? ?? '',
    name: raw['name'] as String? ?? '',
    parentUri: raw['parentUri'] as String?,
    relativePath: List.unmodifiable(
      (raw['relativePath'] as List? ?? const []).whereType<String>(),
    ),
  );
}

typedef ReadAloudMusicNativeCall =
    Future<dynamic> Function(String method, Map<String, Object?> arguments);

class ReadAloudMusicSources {
  ReadAloudMusicSources({this.invoke});
  static final instance = ReadAloudMusicSources();
  static const _channel = AppMethodChannel('fqapp/system_tts');
  final ReadAloudMusicNativeCall? invoke;
  Future<dynamic> _call(
    String method, [
    Map<String, Object?> args = const {},
  ]) =>
      invoke?.call(method, args) ??
      _channel.invokeMethod<dynamic>(method, args);

  Future<({String uri, String name})?> pickDirectory() async {
    final raw = await _call('musicLibraryPickDirectory');
    return raw is Map
        ? (uri: raw['uri'] as String, name: raw['name'] as String? ?? '音乐目录')
        : null;
  }

  Future<List<ReadAloudMusicCandidate>> pickFiles({
    bool multiple = false,
  }) async {
    final raw = await _call('musicLibraryPickFiles', {'multiple': multiple});
    return raw is List
        ? [
            for (final row in raw)
              if (row is Map) ReadAloudMusicCandidate.fromMap(row),
          ]
        : const [];
  }

  Future<String> startScan(String root) async =>
      (await _call('musicLibraryScanStart', {'rootUri': root})) as String;
  Future<Map<Object?, Object?>> nextScan(String scan) async =>
      ((await _call('musicLibraryScanNext', {'scanId': scan})) as Map)
          .cast<Object?, Object?>();
  Future<void> stopScan(String scan) async =>
      _call('musicLibraryScanStop', {'scanId': scan});
  Future<void> cancelBatch(String batch) async =>
      _call('musicLibraryCancelBatch', {'batch': batch});
  Future<void> finishBatch(String batch) async =>
      _call('musicLibraryFinishBatch', {'batch': batch});

  Future<ReadAloudMusicCandidate> inspectCopy(String path, String name) async =>
      ReadAloudMusicCandidate.fromMap(
        (await _call('musicLibraryInspect', {'source': path, 'name': name}))
            as Map,
      );
  Future<LocalNarrationTrack> register(
    ReadAloudMusicCandidate source, {
    String? batch,
    String? replaceId,
    String? expectedDigest,
  }) async => LocalNarrationTrack.fromJson(
    (await _call('musicLibraryRegisterReference', {
          'uri': source.uri,
          'rootUri': source.rootUri,
          'batch': ?batch,
          'replaceId': ?replaceId,
          'expectedDigest': ?expectedDigest,
        }))
        as Map,
  );
  Future<void> removeReference(String id) async =>
      _call('musicLibraryRemoveReference', {'id': id});
  Future<void> restoreReference(LocalNarrationTrack previous) async => _call(
    'musicLibraryRestoreReference',
    {'id': previous.id, 'reference': previous.reference?.toJson()},
  );
}
