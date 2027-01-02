import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as image;

const effectParameterSchema = <Map<String, dynamic>>[
  {
    'key': 'speed',
    'label': '流动速度',
    'type': 'range',
    'defaultValue': '1',
    'min': 0,
    'max': 2,
    'step': .25,
  },
  {
    'key': 'shape',
    'label': '形态',
    'type': 'choice',
    'defaultValue': 'smoke',
    'options': [
      {'value': 'smoke', 'label': '烟雾'},
      {'value': 'wave', 'label': '水波'},
    ],
  },
  {
    'key': 'sparkle',
    'label': '显示星点',
    'type': 'boolean',
    'defaultValue': 'false',
  },
  {'key': 'tint', 'label': '颜色', 'type': 'color', 'defaultValue': '#FF123456'},
];

/// Data fixture with deliberately invalid DEX bytes. Tests inspect the ZIP and
/// use a fake approval bridge. No test loads, instantiates or runs package code.
Uint8List readAloudEffectFixture({
  String id = 'test.effect',
  int revision = 1,
  Object? schema = effectParameterSchema,
  Map<String, String> values = const {},
  Object? playerPalette,
  Object? colors,
}) {
  final manifest = utf8.encode(
    jsonEncode({
      'format': 'reading-ng-listening-effect',
      'version': 2,
      'darkBackgroundAsset': 'night.png',
      'theme': {
        'id': id, 'name': '测试特效',
        'colors': ?colors,
        'effect': {
          'apiVersion': 1,
          'entryClass': 'example.fixture.Effect',
          'targets': ['player'],
          'preview': 'preview.png',
          'parameterSchema': schema,
          'playerPalette': ?playerPalette,
        },
        'effectValues': values,
        // Import must ignore consent-looking fields supplied by a ZIP author.
        'approvedSha256':
            'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff',
        'runApproved': true,
        'publication': {'versionName': '$revision.0', 'author': 'Fixture'},
      },
    }),
  );
  final png = image.encodePng(image.Image(width: 2, height: 2));
  final archive = Archive()
    ..addFile(ArchiveFile('manifest.json', manifest.length, manifest))
    ..addFile(ArchiveFile('night.png', png.length, png))
    ..addFile(ArchiveFile('preview.png', png.length, png))
    ..addFile(ArchiveFile('classes.dex', 4, [0, revision, 0, 0]));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}
