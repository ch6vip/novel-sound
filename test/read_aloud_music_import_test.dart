import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/audio_read_aloud_music_import.dart';
import 'package:fqapp/services/narration_mix.dart';
import 'package:fqapp/services/read_aloud_music.dart';
import 'package:fqapp/services/read_aloud_music_import.dart';
import 'package:fqapp/services/read_aloud_music_sources.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

ReadAloudMusicCandidate candidate(
  String name, {
  bool supported = true,
  int? duration = 60000,
  int? size = 1234,
  String? uri,
  String? directoryUri,
  List<String> relativePath = const [],
}) => ReadAloudMusicCandidate(
  uri: uri ?? 'content://music/tree/root/document/$name',
  rootUri: 'content://music/tree/root',
  name: '$name.mp3',
  title: name,
  artist: '歌手 $name',
  durationMs: duration,
  size: size,
  supported: supported,
  reason: supported ? null : '设备没有此编码的解码器',
  directoryUri: directoryUri ?? 'content://music/tree/root',
  relativePath: relativePath,
);

const _root = 'content://music/tree/root';
const _album = 'content://music/tree/root/document/opaque-7';
const _nested = 'content://music/tree/root/document/opaque-2';
const _sibling = 'content://music/tree/root/document/opaque-7-unrelated';
Map<String, Object?> directoryBatch() => {
  'done': true,
  'scanned': 4,
  'checked': 4,
  'directories': [
    {
      'uri': _album,
      'parentUri': _root,
      'name': '专辑甲',
      'relativePath': ['专辑甲'],
    },
    {
      'uri': _nested,
      'parentUri': _album,
      'name': '第二辑',
      'relativePath': ['专辑甲', '第二辑'],
    },
    {
      'uri': _sibling,
      'parentUri': _root,
      'name': '专辑乙',
      'relativePath': ['专辑乙'],
    },
    {
      'uri': 'empty',
      'parentUri': _root,
      'name': '空目录',
      'relativePath': ['空目录'],
    },
  ],
  'items': [
    for (final row in [
      candidate('根目录歌曲', uri: 'root-song'),
      candidate(
        '同名歌曲',
        uri: 'album-song',
        directoryUri: _album,
        relativePath: ['专辑甲', '同名歌曲.mp3'],
      ),
      candidate(
        '同名歌曲',
        uri: 'nested-song',
        directoryUri: _nested,
        relativePath: ['专辑甲', '第二辑', '同名歌曲.mp3'],
      ),
      candidate(
        '同名歌曲',
        uri: 'sibling-song',
        directoryUri: _sibling,
        relativePath: ['专辑乙', '同名歌曲.mp3'],
      ),
    ])
      {
        'uri': row.uri,
        'rootUri': row.rootUri,
        'name': row.name,
        'title': row.title,
        'supported': true,
        'directoryUri': row.directoryUri,
        'relativePath': row.relativePath,
        'durationMs': row.durationMs,
        'size': row.size,
      },
  ],
};

ReadAloudMusicSources directorySources() => ReadAloudMusicSources(
  invoke: (method, args) async {
    if (method == 'musicLibraryScanStart') return 'scan';
    if (method == 'musicLibraryScanNext') return directoryBatch();
    return null;
  },
);

Map<String, Object?> registered(Map<String, Object?> args, {String? id}) {
  final uri = args['uri']! as String;
  final digest = id ?? uri.split('/').last;
  return {
    'id': args['replaceId'] ?? digest,
    'title': '标签标题',
    'path': '',
    'bytes': 1234,
    'durationMs': 60000,
    'artist': '标签歌手',
    'album': '标签专辑',
    'reference': {
      'uri': uri,
      'rootUri': args['rootUri'],
      'name': '$digest.mp3',
      'digest': digest,
      'size': 1234,
    },
  };
}

class _LargeFile extends XFile {
  _LargeFile() : super('/not-read/large.mp3');
  @override
  Future<int> length() async => ReadAloudMusicLibrary.maxCopyBytes + 1;
}

class _MusicPreferences extends InMemorySharedPreferencesStore {
  _MusicPreferences() : super.empty();
  final libraryWrites = <int>[];
  bool failNext = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key.endsWith(ReadAloudMusicLibrary.preferenceKey)) {
      libraryWrites.add(
        ((jsonDecode(value as String) as Map)['tracks'] as List).length,
      );
      if (failNext) {
        failNext = false;
        return false;
      }
    }
    return super.setValue(valueType, key, value);
  }
}

_MusicPreferences _musicPreferences() {
  final original = SharedPreferencesStorePlatform.instance;
  SharedPreferences.resetStatic();
  final storage = _MusicPreferences();
  SharedPreferencesStorePlatform.instance = storage;
  addTearDown(() {
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = original;
  });
  return storage;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'reference import deduplicates content, updates all saved book queues and never deletes external files',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'music-reference-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final external = File('${directory.path}/original.mp3');
      await external.writeAsBytes([1, 2, 3]);
      final calls = <String>[];
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          calls.add(method);
          if (method == 'musicLibraryRegisterReference') {
            if (args['replaceId'] != null) {
              expect(args['expectedDigest'], 'same-digest');
            }
            return registered(args, id: 'same-digest');
          }
          return null;
        },
      );
      final library = ReadAloudMusicLibrary(
        directory: () async => directory,
        sources: sources,
      );
      addTearDown(library.dispose);
      final first = await library.importReference(candidate('one'));
      expect(first.added, isTrue);
      expect(first.track.path, isEmpty);
      final second = await library.importReference(candidate('two'));
      expect(second.added, isFalse);
      expect(second.track.source, first.track.source);
      expect(library.tracks, hasLength(1));
      expect(
        await Directory('${directory.path}/read-aloud-music').exists(),
        isFalse,
      );
      final mix = NarrationMix(localQueue: [first.track], localEnabled: true);
      await mix.save('book-one');
      await mix.save('book-two');
      await library.updateDetails(
        first.track.id,
        title: '自定义歌名',
        artist: '自定义歌手',
        album: '自定义专辑',
      );
      expect((await NarrationMix.load('book-one')).localTrack?.title, '自定义歌名');
      await library.relocate(first.track.id, candidate('moved'));
      for (final book in ['book-one', 'book-two']) {
        final saved = await NarrationMix.load(book);
        expect(saved.localTrack?.id, first.track.id);
        expect(saved.localTrack?.source, candidate('moved').uri);
        expect(saved.localTrack?.title, '自定义歌名');
      }
      await library.remove(first.track.id);
      for (final book in ['book-one', 'book-two']) {
        final saved = await NarrationMix.load(book);
        expect(saved.localQueue, isEmpty);
        expect(saved.localEnabled, isFalse);
        expect(saved.localIndex, 0);
      }
      expect(
        calls.where((method) => method == 'musicLibraryRemoveReference'),
        hasLength(1),
      );
      expect(await external.readAsBytes(), [1, 2, 3]);
    },
  );

  test(
    'copy limit and codec validation reject before library commit and clean the pending copy',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'music-copy-validation-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          expect(method, 'musicLibraryInspect');
          expect(await File(args['source']! as String).exists(), isTrue);
          return {
            'uri': args['source'],
            'name': args['name'],
            'supported': false,
            'reason': '没有可解码音轨',
          };
        },
      );
      final library = ReadAloudMusicLibrary(
        directory: () async => directory,
        sources: sources,
        validateCopies: true,
      );
      addTearDown(library.dispose);
      await expectLater(
        library.importFile(_LargeFile()),
        throwsFormatException,
      );
      final source = File('${directory.path}/invalid.mp3');
      await source.writeAsBytes([1, 2, 3]);
      await expectLater(
        library.importFile(XFile(source.path)),
        throwsFormatException,
      );
      expect(library.tracks, isEmpty);
      expect(
        await Directory('${directory.path}/read-aloud-music').list().toList(),
        isEmpty,
      );
      expect(await source.exists(), isTrue);
    },
  );

  test(
    'scan batches retain unknown metadata and visible selection stays stable across search and sort',
    () async {
      final first = candidate('A'),
          second = candidate('B', duration: null, size: null),
          unsupported = candidate('C', supported: false);
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          if (method == 'musicLibraryScanStart') return 'scan';
          if (method == 'musicLibraryScanNext') {
            return {
              'done': true,
              'scanned': 3,
              'checked': 3,
              'items': [
                for (final row in [first, second, unsupported])
                  {
                    'uri': row.uri,
                    'rootUri': row.rootUri,
                    'name': row.name,
                    'title': row.title,
                    'supported': row.supported,
                    'durationMs': row.durationMs,
                    'size': row.size,
                  },
              ],
            };
          }
          return null;
        },
      );
      final library = ReadAloudMusicLibrary(sources: sources);
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      await controller.scan(first.rootUri, '目录');
      expect(controller.checked, 3);
      expect(controller.candidates[second.uri]?.durationMs, isNull);
      controller.updateView(query: 'A');
      controller.selectVisible();
      controller.updateView(query: 'B');
      controller.selectVisible();
      expect(controller.selected, {first.uri, second.uri});
      controller.selectVisible(invert: true);
      expect(controller.selected, {first.uri});
      controller.updateView(
        query: '',
        sort: ReadAloudMusicSort.duration,
        minimumSeconds: 30,
      );
      controller.selectVisible();
      expect(controller.visible.last.uri, second.uri);
      expect(controller.selected, {first.uri, second.uri});
      expect(controller.selected, isNot(contains(unsupported.uri)));
    },
  );

  test(
    'batch reads at most four files and persists twenty additions at a time',
    () async {
      final storage = _musicPreferences();
      var reading = 0, maximum = 0, registrations = 0;
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          if (method != 'musicLibraryRegisterReference') return null;
          registrations++;
          reading++;
          if (reading > maximum) maximum = reading;
          await Future<void>.delayed(Duration.zero);
          reading--;
          return registered(args);
        },
      );
      final library = ReadAloudMusicLibrary(sources: sources);
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      final published = <int>[];
      library.addListener(() {
        if (library.tracks.isNotEmpty) published.add(library.tracks.length);
      });
      for (var index = 0; index < 45; index++) {
        final row = candidate('song-$index');
        controller.candidates[row.uri] = row;
        controller.selected.add(row.uri);
      }
      await controller.addSelected();
      expect(maximum, 4);
      expect(registrations, 45);
      expect(storage.libraryWrites, [20, 40, 45]);
      expect(published, [20, 40, 45]);
      expect(controller.added, 45);
      expect(controller.duplicates, 0);
      expect(controller.failed, isEmpty);
      expect(controller.unprocessed, 0);
      expect(controller.selected, isEmpty);
      final restored = ReadAloudMusicLibrary(sources: sources);
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.tracks.map((track) => track.id), [
        for (var index = 0; index < 45; index++) 'song-$index',
      ]);
    },
  );

  test(
    'failed batch rolls back new native references and retains dependent duplicates for retry',
    () async {
      final storage = _musicPreferences();
      final native = <String, Map<String, Object?>>{};
      final removed = <String>[];
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          if (method == 'musicLibraryRegisterReference') {
            final name = (args['uri']! as String).split('/').last;
            final id = name == 'C' ? 'B' : name;
            final row = registered(args, id: id);
            native.putIfAbsent(id, () => row);
            return {...row, 'reference': native[id]!['reference']};
          }
          if (method == 'musicLibraryRemoveReference') {
            final id = args['id']! as String;
            removed.add(id);
            native.remove(id);
          }
          return null;
        },
      );
      final library = ReadAloudMusicLibrary(sources: sources);
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      final original = (await library.importReference(candidate('A'))).track;
      await NarrationMix(
        localQueue: [original],
        localEnabled: true,
      ).save('retained-queue');
      final preferences = await SharedPreferences.getInstance();
      final queue = preferences.getString('narration_mix_v1_retained-queue');
      for (final name in ['B', 'C', 'D']) {
        final row = candidate(name);
        controller.candidates[row.uri] = row;
        controller.selected.add(row.uri);
      }
      storage.failNext = true;
      await controller.addSelected();
      expect(controller.added, 0);
      expect(controller.duplicates, 0);
      expect(controller.failed.keys, unorderedEquals(controller.selected));
      expect(controller.failed, hasLength(3));
      expect(controller.unprocessed, 0);
      expect(library.tracks.map((track) => track.id), ['A']);
      expect(native.keys, ['A']);
      expect(removed, ['B', 'D']);
      expect(preferences.getString('narration_mix_v1_retained-queue'), queue);
      expect(
        (jsonDecode(preferences.getString(ReadAloudMusicLibrary.preferenceKey)!)
            as Map)['tracks'],
        hasLength(1),
      );
      await controller.addSelected();
      expect(controller.added, 2);
      expect(controller.duplicates, 1);
      expect(controller.failed, isEmpty);
      expect(controller.selected, isEmpty);
      expect(library.tracks.map((track) => track.id), ['A', 'B', 'D']);
      expect(native.keys, ['A', 'B', 'D']);
      expect((await NarrationMix.load('retained-queue')).localTrack?.id, 'A');
    },
  );

  test(
    'stop drains in-flight registrations before finishing and saves their completed results',
    () async {
      final started = Completer<void>(), release = Completer<void>();
      var reading = 0, registrations = 0, finished = false;
      var librarySnapshot = 0;
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          if (method == 'musicLibraryRegisterReference') {
            registrations++;
            reading++;
            if (reading == 4) started.complete();
            await release.future;
            reading--;
            return registered(args);
          }
          if (method == 'musicLibraryFinishBatch') {
            expect(reading, 0);
            expect(librarySnapshot, 4);
            finished = true;
          }
          return null;
        },
      );
      final library = ReadAloudMusicLibrary(sources: sources);
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      library.addListener(() => librarySnapshot = library.tracks.length);
      for (var index = 0; index < 8; index++) {
        final row = candidate('song-$index');
        controller.candidates[row.uri] = row;
        controller.selected.add(row.uri);
      }
      final adding = controller.addSelected();
      await started.future;
      await controller.stopAdding();
      expect(finished, isFalse);
      expect(controller.adding, isTrue);
      release.complete();
      await adding;
      expect(finished, isTrue);
      expect(registrations, 4);
      expect(controller.added, 4);
      expect(controller.unprocessed, 4);
      expect(controller.selected, hasLength(4));
      expect(controller.failed, isEmpty);
      expect(library.tracks, hasLength(4));
    },
  );

  test(
    'dispose cancels and drains a prefetched group before native batch cleanup',
    () async {
      final started = Completer<void>(), release = Completer<void>();
      var reading = 0, cancellations = 0, finished = false;
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          if (method == 'musicLibraryRegisterReference') {
            reading++;
            if (reading == 4) started.complete();
            await release.future;
            reading--;
            throw PlatformException(code: 'music_cancelled');
          }
          if (method == 'musicLibraryCancelBatch') cancellations++;
          if (method == 'musicLibraryFinishBatch') {
            expect(reading, 0);
            finished = true;
          }
          return null;
        },
      );
      final library = ReadAloudMusicLibrary(sources: sources);
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      for (var index = 0; index < 8; index++) {
        final row = candidate('song-$index');
        controller.candidates[row.uri] = row;
        controller.selected.add(row.uri);
      }
      final adding = controller.addSelected();
      await started.future;
      controller.dispose();
      expect(cancellations, 1);
      expect(finished, isFalse);
      release.complete();
      await adding;
      expect(finished, isTrue);
      expect(library.tracks, isEmpty);
      expect(controller.unprocessed, 8);
      expect(controller.failed, isEmpty);
      expect(controller.selected, hasLength(8));
    },
  );

  test(
    'later single import waits for a failed batch rollback before registering',
    () async {
      final storage = _musicPreferences()..failNext = true;
      final started = Completer<void>(), release = Completer<void>();
      final registrations = <String>[];
      final native = <String>{};
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          if (method == 'musicLibraryRegisterReference') {
            final name = (args['uri']! as String).split('/').last;
            registrations.add(name);
            if (name == 'first') {
              started.complete();
              await release.future;
            }
            native.add('same');
            return registered(args, id: 'same');
          }
          if (method == 'musicLibraryRemoveReference') {
            native.remove(args['id']);
          }
          return null;
        },
      );
      final library = ReadAloudMusicLibrary(sources: sources);
      addTearDown(library.dispose);
      final results = <ReadAloudMusicReferenceResult>[];
      final batch = library.importReferences([
        candidate('first'),
      ], onResult: results.add);
      await started.future;
      final single = library.importReference(candidate('second'));
      await Future<void>.delayed(Duration.zero);
      expect(registrations, ['first']);
      release.complete();
      await batch;
      final imported = await single;
      expect(results.single.error, isStateError);
      expect(imported.added, isTrue);
      expect(registrations, ['first', 'second']);
      expect(native, {'same'});
      expect(library.tracks.single.id, 'same');
      expect(storage.libraryWrites, [1, 1]);
    },
  );

  test(
    'batch boundary failure does not invalidate a later matching reference',
    () async {
      _musicPreferences().failNext = true;
      final native = <String>{};
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          if (method == 'musicLibraryRegisterReference') {
            final name = (args['uri']! as String).split('/').last;
            final id = name == 'song-20' ? 'song-19' : name;
            native.add(id);
            return registered(args, id: id);
          }
          if (method == 'musicLibraryRemoveReference') {
            native.remove(args['id']);
          }
          return null;
        },
      );
      final library = ReadAloudMusicLibrary(sources: sources);
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      for (var index = 0; index < 21; index++) {
        final row = candidate('song-$index');
        controller.candidates[row.uri] = row;
        controller.selected.add(row.uri);
      }
      await controller.addSelected();
      expect(controller.added, 1);
      expect(controller.failed, hasLength(20));
      expect(controller.selected, hasLength(20));
      expect(controller.unprocessed, 0);
      expect(library.tracks.single.id, 'song-19');
      expect(native, {'song-19'});
    },
  );

  test(
    'reference duplicate of an owned copy removes only the unused native index',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'music-copy-reference-duplicate-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final source = File('${directory.path}/original.mp3');
      await source.writeAsBytes([1, 2, 3]);
      String? digest;
      final native = <String>{};
      final calls = <String>[];
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          calls.add(method);
          if (method == 'musicLibraryRegisterReference') {
            native.add(digest!);
            return registered(args, id: digest);
          }
          if (method == 'musicLibraryRemoveReference') {
            native.remove(args['id']);
          }
          return null;
        },
      );
      final library = ReadAloudMusicLibrary(
        directory: () async => directory,
        sources: sources,
        validateCopies: false,
      );
      addTearDown(library.dispose);
      final copied = await library.importFile(XFile(source.path));
      digest = copied.id;
      final imported = await library.importReference(candidate('same-file'));
      expect(imported.added, isFalse);
      expect(imported.track, same(copied));
      expect(native, isEmpty);
      expect(calls, [
        'musicLibraryRegisterReference',
        'musicLibraryRemoveReference',
      ]);
      expect(library.tracks.single.path, copied.path);
      expect(await File(copied.path).readAsBytes(), [1, 2, 3]);
      expect(await source.readAsBytes(), [1, 2, 3]);
    },
  );

  test(
    'rollback reports cleanup failures while continuing remaining cleanup and allows retry',
    () async {
      _musicPreferences().failNext = true;
      var failCleanup = true;
      final native = <String>{};
      final removed = <String>[];
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          if (method == 'musicLibraryRegisterReference') {
            final name = (args['uri']! as String).split('/').last;
            native.add(name);
            return registered(args);
          }
          if (method == 'musicLibraryRemoveReference') {
            final id = args['id']! as String;
            removed.add(id);
            if (id == 'A' && failCleanup) {
              throw StateError('native cleanup failed');
            }
            native.remove(id);
          }
          return null;
        },
      );
      final library = ReadAloudMusicLibrary(sources: sources);
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      for (final name in ['A', 'B']) {
        final row = candidate(name);
        controller.candidates[row.uri] = row;
        controller.selected.add(row.uri);
      }
      await controller.addSelected();
      expect(library.tracks, isEmpty);
      expect(controller.added, 0);
      expect(controller.failed, hasLength(2));
      expect(controller.failed[candidate('A').uri], contains('音频引用清理失败'));
      expect(removed, ['A', 'B']);
      expect(native, {'A'});
      expect(controller.selected, hasLength(2));
      failCleanup = false;
      await controller.addSelected();
      expect(controller.added, 2);
      expect(controller.failed, isEmpty);
      expect(controller.selected, isEmpty);
      expect(native, {'A', 'B'});
      expect(library.tracks.map((track) => track.id), ['A', 'B']);
    },
  );

  test(
    'batch stop preserves completed additions and separately counts duplicate failure and unprocessed',
    () async {
      final started = Completer<void>(), release = Completer<void>();
      var retry = false;
      final sources = ReadAloudMusicSources(
        invoke: (method, args) async {
          if (method == 'musicLibraryRegisterReference') {
            final name = (args['uri']! as String).split('/').last;
            if (!retry && name == 'C') {
              throw const FormatException('read failed');
            }
            if (!retry && name == 'D') {
              started.complete();
              await release.future;
              throw PlatformException(code: 'music_cancelled');
            }
            return registered(args, id: name == 'B' ? 'A' : name);
          }
          return null;
        },
      );
      final library = ReadAloudMusicLibrary(sources: sources);
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      for (final name in ['A', 'B', 'C', 'D', 'E']) {
        final row = candidate(name);
        controller.candidates[row.uri] = row;
      }
      controller.selectVisible();
      final adding = controller.addSelected();
      await started.future;
      await controller.stopAdding();
      release.complete();
      await adding;
      expect(controller.added, 1);
      expect(controller.duplicates, 1);
      expect(controller.failed, hasLength(1));
      expect(controller.unprocessed, 2);
      expect(controller.selected, hasLength(3));
      expect(library.tracks, hasLength(1));
      retry = true;
      await controller.addSelected();
      expect(controller.added, 3);
      expect(controller.failed, isEmpty);
      expect(controller.unprocessed, 0);
      expect(controller.selected, isEmpty);
      expect(library.tracks, hasLength(4));
    },
  );

  test('late old scan cannot populate a new directory', () async {
    final oldResult = Completer<Map<String, Object?>>();
    final oldStarted = Completer<void>();
    final sources = ReadAloudMusicSources(
      invoke: (method, args) async {
        if (method == 'musicLibraryScanStart') return args['rootUri'];
        if (method == 'musicLibraryScanNext') {
          if (args['scanId'] == 'old') {
            oldStarted.complete();
            return oldResult.future;
          }
          return {
            'done': true,
            'items': [
              {'uri': 'new-song', 'name': 'new', 'supported': true},
            ],
          };
        }
        return null;
      },
    );
    final library = ReadAloudMusicLibrary(sources: sources);
    final controller = ReadAloudMusicImport(library);
    addTearDown(library.dispose);
    addTearDown(controller.dispose);
    final old = controller.scan('old', '旧目录');
    await oldStarted.future;
    await controller.scan('new', '新目录');
    oldResult.complete({
      'done': true,
      'items': [
        {'uri': 'old-song', 'name': 'old'},
      ],
    });
    await old;
    expect(controller.root, 'new');
    expect(controller.candidates.keys, ['new-song']);
  });

  testWidgets(
    'directory page fits 320px with large text and unsupported unknown metadata',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const channel = MethodChannel('fqapp/system_tts');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final library = ReadAloudMusicLibrary();
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      final row = candidate(
        '无法解码的长名称音乐文件用于窄屏检查',
        supported: false,
        size: null,
        duration: null,
      );
      controller.candidates[row.uri] = row;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2.1)),
            child: child!,
          ),
          home: ReadAloudMusicImportPage(
            library: library,
            owner: 'test',
            controller: controller,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('时长未知'), findsOneWidget);
      expect(find.textContaining('设备没有此编码的解码器'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'opaque SAF directory identities use explicit parents and preserve selection across navigation and scope',
    () async {
      final library = ReadAloudMusicLibrary(sources: directorySources());
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      await controller.scan(_root, '音乐');
      expect(controller.visible, hasLength(4));
      expect(
        controller.visibleDirectories.map((directory) => directory.uri),
        containsAll([_album, _sibling, 'empty']),
      );
      controller.updateView(includeSubdirectories: false);
      expect(controller.visible.map((row) => row.uri), ['root-song']);
      controller.selectVisible();
      controller.navigateTo(_album);
      expect(controller.currentPath, ['音乐', '专辑甲']);
      expect(controller.visible.map((row) => row.uri), ['album-song']);
      expect(controller.parentDirectory, _root);
      controller.selectVisible();
      controller.updateView(includeSubdirectories: true);
      expect(
        controller.visible.map((row) => row.uri),
        containsAll(['album-song', 'nested-song']),
      );
      expect(
        controller.visible.map((row) => row.uri),
        isNot(contains('sibling-song')),
      );
      controller.navigateTo(_nested);
      controller.selectVisible();
      expect(controller.currentPath, ['音乐', '专辑甲', '第二辑']);
      controller.navigateTo(_sibling);
      controller.selectVisible();
      expect(controller.selected, {
        'root-song',
        'album-song',
        'nested-song',
        'sibling-song',
      });
      controller.updateView(query: '同名', sort: ReadAloudMusicSort.size);
      controller.selectVisible(invert: true);
      expect(controller.selected, {'root-song', 'album-song', 'nested-song'});
      controller.navigateTo(_nested);
      await controller.scan(_root, '音乐');
      expect(controller.currentDirectory, _nested);
      expect(controller.selected, {'root-song', 'album-song', 'nested-song'});
      controller.navigateTo('empty');
      expect(controller.visible, isEmpty);
      expect(controller.selected, hasLength(3));
      await controller.scan('other-root', '另一目录');
      expect(controller.selected, isEmpty);
      expect(controller.currentDirectory, 'other-root');
    },
  );

  test(
    'hidden and recording filters use display paths without interpreting opaque document ids',
    () {
      final library = ReadAloudMusicLibrary();
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      final visible = candidate(
        '正常音乐',
        uri: 'content://provider/document/.opaque-record-id',
        relativePath: ['普通专辑', '正常音乐.mp3'],
      );
      final hidden = candidate(
        '隐藏音乐',
        uri: 'opaque-1',
        relativePath: ['.隐藏文件夹', '隐藏音乐.mp3'],
      );
      final recording = candidate(
        '采样',
        uri: 'opaque-2',
        relativePath: ['录音', '采样.mp3'],
      );
      for (final row in [visible, hidden, recording]) {
        controller.candidates[row.uri] = row;
      }
      controller.updateView(includeRecordings: false);
      expect(controller.visible.map((row) => row.uri), [visible.uri]);
      controller.updateView(
        includeHidden: true,
        includeRecordings: true,
        query: '隐藏文件夹',
      );
      expect(controller.visible.map((row) => row.uri), [hidden.uri]);
    },
  );

  testWidgets(
    'directory header and lazy rows stay usable above the keyboard at 320px',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 620));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const channel = MethodChannel('fqapp/system_tts');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final library = ReadAloudMusicLibrary(sources: directorySources());
      final controller = ReadAloudMusicImport(library);
      final keyboard = ValueNotifier<double>(0);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      addTearDown(keyboard.dispose);
      await controller.scan(_root, '用于目录导入布局回归的长名称音乐目录');
      for (var i = 0; i < 200; i++) {
        final row = candidate(
          '回归歌曲${i.toString().padLeft(3, '0')}',
          uri: 'layout-$i',
        );
        controller.candidates[row.uri] = row;
      }
      controller.selected.add('root-song');
      controller.total = 20;
      controller.added = 10;
      controller.unprocessed = 10;
      controller.currentName = '正在处理的长名称音乐文件用于检查导入信息显示';
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => ValueListenableBuilder<double>(
            valueListenable: keyboard,
            builder: (context, inset, _) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2.1),
                viewInsets: EdgeInsets.only(bottom: inset),
              ),
              child: child!,
            ),
          ),
          home: ReadAloudMusicImportPage(
            library: library,
            owner: 'keyboard-layout-test',
            controller: controller,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final viewport = find.byKey(
        const ValueKey('read-aloud-music-directory-list'),
      );
      expect(tester.widget(viewport), isA<CustomScrollView>());
      expect(controller.visible.length, greaterThanOrEqualTo(200));
      expect(
        find.byKey(const ValueKey('read-aloud-music-candidate-layout-199')),
        findsNothing,
      );
      final search = find.byKey(
        const ValueKey('read-aloud-music-directory-search'),
      );
      await tester.ensureVisible(search);
      await tester.tap(search);
      keyboard.value = 300;
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);
      final footer = find.byKey(
        const ValueKey('read-aloud-music-directory-footer'),
      );
      final footerTop = tester.getRect(footer).top;
      final add = find.byKey(const ValueKey('read-aloud-music-directory-add'));
      expect(add.hitTestable(), findsOneWidget);
      expect(tester.getRect(add).bottom, lessThanOrEqualTo(320.1));
      final scrollable = find.descendant(
        of: viewport,
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      final first = find.byKey(
        const ValueKey('read-aloud-music-candidate-layout-0'),
      );
      await tester.scrollUntilVisible(
        first,
        200,
        scrollable: scrollable,
        maxScrolls: 30,
      );
      expect(find.byType(SliverList), findsOneWidget);
      await tester.tap(find.text('回归歌曲000'));
      await tester.pumpAndSettle();
      expect(controller.selected, contains('layout-0'));
      expect(tester.getRect(footer).top, closeTo(footerTop, .1));
      expect(add.hitTestable(), findsOneWidget);
      expect(
        tester
            .getRect(
              find.byKey(const ValueKey('read-aloud-music-directory-up')),
            )
            .bottom,
        lessThanOrEqualTo(kToolbarHeight),
      );
      expect(
        find.byKey(const ValueKey('read-aloud-music-candidate-layout-199')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      keyboard.value = 0;
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final size in [const Size(280, 320), const Size(320, 220)]) {
    testWidgets(
      'directory footer remains reachable with large text at $size and keyboard inset',
      (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        const channel = MethodChannel('fqapp/system_tts');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final library = ReadAloudMusicLibrary(sources: directorySources());
        final controller = ReadAloudMusicImport(library);
        addTearDown(library.dispose);
        addTearDown(controller.dispose);
        await controller.scan(_root, '窄屏和极小高度下仍保留全部操作的音乐目录');
        controller.selected.add('root-song');
        controller.total = 20;
        controller.currentName = '长名称文件及扫描结果需要在受限高度内显示';
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2.1),
                viewInsets: const EdgeInsets.only(bottom: 100),
              ),
              child: child!,
            ),
            home: ReadAloudMusicImportPage(
              library: library,
              owner: 'short-layout-test',
              controller: controller,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final footer = find.byKey(
          const ValueKey('read-aloud-music-directory-footer'),
        );
        final viewport = find.byKey(
          const ValueKey('read-aloud-music-directory-list'),
        );
        final add = find.byKey(
          const ValueKey('read-aloud-music-directory-add'),
        );
        expect(tester.getSize(viewport).height, greaterThan(0));
        expect(tester.getSize(footer).height, greaterThan(0));
        expect(
          tester.getRect(footer).bottom,
          lessThanOrEqualTo(size.height - 100 + .1),
        );
        expect(add.hitTestable(), findsOneWidget);
        expect(tester.widget<FilledButton>(add).onPressed, isNotNull);
        expect(controller.selected, {'root-song'});
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'directory navigation keeps selections and switches current or recursive scope at 320px',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const channel = MethodChannel('fqapp/system_tts');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final library = ReadAloudMusicLibrary(sources: directorySources());
      final controller = ReadAloudMusicImport(library);
      addTearDown(library.dispose);
      addTearDown(controller.dispose);
      await controller.scan(_root, '音乐');
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2.1)),
            child: child!,
          ),
          home: ReadAloudMusicImportPage(
            library: library,
            owner: 'test',
            controller: controller,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-music-directory-current')),
      );
      await tester.pumpAndSettle();
      final album = find.byKey(
        const ValueKey('read-aloud-music-folder-$_album'),
      );
      await tester.ensureVisible(album);
      await tester.tap(album);
      await tester.pumpAndSettle();
      expect(controller.currentDirectory, _album);
      expect(find.text('音乐 / 专辑甲'), findsOneWidget);
      final albumSong = find.byKey(
        const ValueKey('read-aloud-music-candidate-album-song'),
      );
      await tester.ensureVisible(albumSong);
      await tester.tap(albumSong);
      await tester.pumpAndSettle();
      final nested = find.byKey(
        const ValueKey('read-aloud-music-folder-$_nested'),
      );
      await tester.ensureVisible(nested);
      await tester.tap(nested);
      await tester.pumpAndSettle();
      final nestedSong = find.byKey(
        const ValueKey('read-aloud-music-candidate-nested-song'),
      );
      await tester.ensureVisible(nestedSong);
      await tester.tap(nestedSong);
      await tester.pumpAndSettle();
      expect(controller.selected, {'album-song', 'nested-song'});
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-music-directory-up')),
      );
      await tester.pumpAndSettle();
      expect(controller.currentDirectory, _album);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-music-directory-root')),
      );
      await tester.pumpAndSettle();
      expect(controller.currentDirectory, _root);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-music-directory-recursive')),
      );
      await tester.pumpAndSettle();
      expect(controller.visible, hasLength(4));
      expect(controller.selected, {'album-song', 'nested-song'});
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
