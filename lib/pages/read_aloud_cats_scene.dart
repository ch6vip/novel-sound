// CATV0001 decoding and skinning adapted from Legado NG 18f1160b,
// plugins/theme-cats/ReadAloudCatsRenderer.kt, under GNU GPL version 3.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Fixed seven-layer geometry, including all 300 baked puppet frames.
/// This reader accepts only the bounded upstream CATV0001 scene format.
class ReadAloudCatsScene {
  ReadAloudCatsScene._(this.layers);
  final List<ReadAloudCatsLayer> layers;
  static const textureNames = [
    'background.webp',
    'canopy.webp',
    'black_cat.webp',
    'white_cat.webp',
    'fence.webp',
    'paws.webp',
    'foreground.webp',
  ];
  static const textureWidths = [1440, 1430, 960, 884, 1496, 1196, 1172];
  static const textureHeights = [2560, 1280, 1038, 1124, 1938, 1186, 1656];

  factory ReadAloudCatsScene.decode(Uint8List bytes) {
    if (bytes.length > 2 * 1024 * 1024 || bytes.length < 20) {
      throw const FormatException('Invalid CATV0001 length');
    }
    final source = _CatsReader(bytes);
    for (final byte in 'CATV0001'.codeUnits) {
      if (source.byte() != byte) {
        throw const FormatException('Unsupported CATV scene protocol');
      }
    }
    for (final value in [720, 1280, 30, 300, 7, 7]) {
      if (source.short() != value) {
        throw const FormatException('Unsupported CATV0001 dimensions');
      }
    }
    const kinds = [0, 0, 1, 1, 0, 1, 1];
    const bones = [0, 0, 3, 3, 0, 3, 8];
    const vertices = [4, 4, 328, 351, 4, 167, 666];
    const indices = [6, 6, 1575, 1722, 6, 852, 3210];
    final layers = <ReadAloudCatsLayer>[];
    for (var index = 0; index < 7; index++) {
      final kind = source.byte(), texture = source.byte();
      final boneCount = source.byte(), reserved = source.byte();
      final originX = source.float(), originY = source.float();
      final scaleX = source.float(), scaleY = source.float();
      final vertexCount = source.integer(), indexCount = source.integer();
      final matrixCount = source.integer();
      if (kind != kinds[index] ||
          texture != index ||
          reserved != 0 ||
          boneCount != bones[index] ||
          vertexCount != vertices[index] ||
          indexCount != indices[index] ||
          matrixCount != 300 * boneCount * 16) {
        throw const FormatException('Unsupported CATV0001 layer layout');
      }
      final positions = Float32List(vertexCount * 3);
      final uv = Float32List(vertexCount * 2);
      final boneIndices = Uint8List(vertexCount * 4);
      final weights = Float32List(vertexCount * 4);
      for (var vertex = 0; vertex < vertexCount; vertex++) {
        for (var component = 0; component < 3; component++) {
          positions[vertex * 3 + component] = source.float();
        }
        uv[vertex * 2] = source.float();
        uv[vertex * 2 + 1] = source.float();
        if (kind == 1) {
          for (var bone = 0; bone < 4; bone++) {
            final value = source.byte();
            if (value >= boneCount) {
              throw const FormatException('CATV0001 bone outside skeleton');
            }
            boneIndices[vertex * 4 + bone] = value;
          }
          var sum = 0.0;
          for (var bone = 0; bone < 4; bone++) {
            final weight = source.float();
            if (weight < 0 || weight > 1.001) {
              throw const FormatException('Invalid CATV0001 skin weight');
            }
            weights[vertex * 4 + bone] = weight;
            sum += weight;
          }
          if ((sum - 1).abs() > .02) {
            throw const FormatException(
              'CATV0001 skin weights must sum to one',
            );
          }
        }
      }
      final elements = Uint16List(indexCount);
      for (var i = 0; i < indexCount; i++) {
        final value = source.short();
        if (value >= vertexCount) {
          throw const FormatException('CATV0001 index outside vertex range');
        }
        elements[i] = value;
      }
      final matrices = Float32List(matrixCount);
      for (var i = 0; i < matrixCount; i++) {
        matrices[i] = source.float();
      }
      layers.add(
        ReadAloudCatsLayer._(
          index,
          kind,
          boneCount,
          originX,
          originY,
          scaleX,
          scaleY,
          positions,
          uv,
          boneIndices,
          weights,
          elements,
          matrices,
        ),
      );
    }
    if (source.offset != bytes.length) {
      throw const FormatException('Trailing bytes in CATV0001');
    }
    return ReadAloudCatsScene._(List.unmodifiable(layers));
  }

  static double hash(int seed) {
    var value = (seed * 0x45d9f3b) & 0xffffffff;
    value = (value ^ (value >>> 16)) & 0xffffffff;
    value = (value * 0x45d9f3b) & 0xffffffff;
    value = (value ^ (value >>> 16)) & 0xffffffff;
    return (value & 0x00ffffff) / 16777216;
  }
}

class ReadAloudCatsLayer {
  ReadAloudCatsLayer._(
    this.index,
    this.kind,
    this.boneCount,
    this.originX,
    this.originY,
    this.scaleX,
    this.scaleY,
    this.positions,
    this.uv,
    this.boneIndices,
    this.weights,
    this.indices,
    this.matrices,
  );
  final int index, kind, boneCount;
  final double originX, originY, scaleX, scaleY;
  final Float32List positions, uv, weights, matrices;
  final Uint8List boneIndices;
  final Uint16List indices;
  int get vertexCount => positions.length ~/ 3;

  Float32List positionsAt(double seconds, double intensity) {
    final output = Float32List(vertexCount * 2);
    // Only the baked bone sequence repeats every ten seconds. The wind
    // frequencies don't line up with that loop, so keep their time continuous.
    final frame = ((seconds % 10) * 30).floor() % 300;
    final frameBase = frame * boneCount * 16;
    final sway =
        (index == 1
            ? 1.25
            : index == 6
            ? .7
            : 0) *
        intensity;
    for (var vertex = 0; vertex < vertexCount; vertex++) {
      final x = positions[vertex * 3], y = positions[vertex * 3 + 1];
      final z = positions[vertex * 3 + 2];
      var localX = x, localY = y;
      if (kind == 1) {
        localX = 0;
        localY = 0;
        for (var bone = 0; bone < 4; bone++) {
          final weight = weights[vertex * 4 + bone];
          if (weight == 0) {
            continue;
          }
          final offset = frameBase + boneIndices[vertex * 4 + bone] * 16;
          localX +=
              weight *
              (matrices[offset] * x +
                  matrices[offset + 4] * y +
                  matrices[offset + 8] * z +
                  matrices[offset + 12]);
          localY +=
              weight *
              (matrices[offset + 1] * x +
                  matrices[offset + 5] * y +
                  matrices[offset + 9] * z +
                  matrices[offset + 13]);
        }
        localX += math.sin(seconds * .74 + localY * .012) * sway * 2.7;
      } else {
        final h = ((localY + 420) / 840).clamp(0.0, 1.0);
        final heightWeight = h * h * (3 - 2 * h);
        localX +=
            math.sin(seconds * .82 + localY * .011) * sway * 3.2 * heightWeight;
      }
      output[vertex * 2] = originX + localX * scaleX;
      output[vertex * 2 + 1] = 1280 - (originY + localY * scaleY);
    }
    return output;
  }

  void paint(
    ui.Canvas canvas,
    ui.Image texture,
    double seconds,
    double intensity,
  ) {
    final coordinates = Float32List(uv.length);
    for (var i = 0; i < vertexCount; i++) {
      coordinates[i * 2] = uv[i * 2] * texture.width;
      coordinates[i * 2 + 1] = uv[i * 2 + 1] * texture.height;
    }
    final vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      positionsAt(seconds, intensity),
      textureCoordinates: coordinates,
      indices: indices,
    );
    final transform = Float64List(16)
      ..[0] = 1
      ..[5] = 1
      ..[10] = 1
      ..[15] = 1;
    final shader = ui.ImageShader(
      texture,
      ui.TileMode.clamp,
      ui.TileMode.clamp,
      transform,
      filterQuality: ui.FilterQuality.low,
    );
    try {
      canvas.drawVertices(
        vertices,
        ui.BlendMode.srcOver,
        ui.Paint()..shader = shader,
      );
    } finally {
      vertices.dispose();
      shader.dispose();
    }
  }
}

class _CatsReader {
  _CatsReader(Uint8List bytes) : data = ByteData.sublistView(bytes);
  final ByteData data;
  int offset = 0;
  void _need(int count) {
    if (offset + count > data.lengthInBytes) {
      throw const FormatException('Truncated CATV0001 scene');
    }
  }

  int byte() {
    _need(1);
    return data.getUint8(offset++);
  }

  int short() {
    _need(2);
    final value = data.getUint16(offset, Endian.little);
    offset += 2;
    return value;
  }

  int integer() {
    _need(4);
    final value = data.getInt32(offset, Endian.little);
    offset += 4;
    return value;
  }

  double float() {
    _need(4);
    final value = data.getFloat32(offset, Endian.little);
    offset += 4;
    if (!value.isFinite) {
      throw const FormatException('Non-finite CATV0001 value');
    }
    return value;
  }
}
