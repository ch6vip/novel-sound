// Original scene rendering adapted from Legado NG 18f1160b theme-cats,
// theme-sakura and theme-rain-night under GNU GPL version 3.
// Wallpaper artwork remains user-supplied and is never bundled here.
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import '../services/read_aloud_background.dart';
import '../services/read_aloud_scene_assets.dart';
import 'read_aloud_cats_scene.dart';
import 'read_aloud_scene_motion.dart';

class ReadAloudOriginalSceneLease {
  ReadAloudOriginalSceneLease._(this._entry, this.textures);
  final _SceneCacheEntry _entry;
  final ReadAloudOriginalSceneTextures textures;
  bool _released = false;
  void release() {
    if (_released) {
      return;
    }
    _released = true;
    _entry.users--;
    ReadAloudOriginalSceneTextures.trimCache();
  }
}

/// Shared decoded textures serve the full player and settings preview.
/// Inactive entries are bounded and can be released on memory pressure.
class ReadAloudOriginalSceneTextures {
  ReadAloudOriginalSceneTextures._(
    this.effect,
    this.images,
    this.cats,
    this.program,
    this.lightProgram,
    this.sprite,
    this.poster,
  );
  final ReadAloudMotionEffect effect;
  final List<ui.Image> images;
  final ReadAloudCatsScene? cats;
  final ui.FragmentProgram? program, lightProgram;
  final ui.Image? sprite;
  final ui.Image? poster;
  static final _cache =
      <(ReadAloudMotionEffect, int, bool), _SceneCacheEntry>{};
  static int _serial = 0;

  static Future<ReadAloudOriginalSceneLease?> acquire(
    ReadAloudMotionEffect effect, {
    bool highResolution = false,
  }) async {
    final store = ReadAloudSceneAssets.instance;
    final key = (effect, store.revision(effect), highResolution);
    final entry = _cache.putIfAbsent(
      key,
      () => _SceneCacheEntry(_decode(effect, highResolution)),
    );
    entry.users++;
    entry.lastUsed = ++_serial;
    final textures = await entry.future;
    if (textures == null) {
      entry.users--;
      if (identical(_cache[key], entry)) {
        _cache.remove(key);
      }
      trimCache();
      return null;
    }
    return ReadAloudOriginalSceneLease._(entry, textures);
  }

  static void trimCache({bool memoryPressure = false}) {
    final unused =
        _cache.entries.where((entry) => entry.value.users == 0).toList()
          ..sort((a, b) => b.value.lastUsed.compareTo(a.value.lastUsed));
    for (final entry in unused.skip(memoryPressure ? 0 : 1)) {
      _cache.remove(entry.key);
      unawaited(entry.value.future.then((textures) => textures?._dispose()));
    }
  }

  static Future<ReadAloudOriginalSceneTextures?> _decode(
    ReadAloudMotionEffect effect,
    bool highResolution,
  ) async {
    final store = ReadAloudSceneAssets.instance;
    final images = <ui.Image>[];
    ui.Image? sprite;
    ui.Image? poster;
    try {
      final background = await store.read(effect, 'background.webp');
      if (background == null) {
        return null;
      }
      Future<Uint8List> required(String name) async {
        final bytes = await store.read(effect, name);
        if (bytes == null) {
          throw FormatException('Missing NG scene file $name');
        }
        return bytes;
      }

      Future<ui.Image> image(Uint8List bytes, {int? width}) async {
        final codec = await ui.instantiateImageCodec(bytes, targetWidth: width);
        try {
          return (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      }

      Future<ui.FragmentProgram> shader(String name) =>
          ui.FragmentProgram.fromAsset('assets/shaders/$name.frag');

      ReadAloudCatsScene? cats;
      ui.FragmentProgram? program, light;
      if (effect == ReadAloudMotionEffect.cats) {
        cats = ReadAloudCatsScene.decode(await required('scene.catv'));
        for (var i = 0; i < ReadAloudCatsScene.textureNames.length; i++) {
          final bytes = i == 0
              ? background
              : await required(ReadAloudCatsScene.textureNames[i]);
          images.add(
            await image(
              bytes,
              width:
                  ReadAloudCatsScene.textureWidths[i] ~/
                  (highResolution ? 1 : 2),
            ),
          );
        }
        light = await shader('read_aloud_cats_light');
        final bytes = await store.read(effect, 'poster.webp');
        if (bytes != null) {
          poster = await image(bytes, width: highResolution ? 1440 : 720);
        }
      } else {
        images.add(await image(background, width: highResolution ? 1440 : 720));
        if (effect == ReadAloudMotionEffect.sakura) {
          images.add(await image(await required('water_normal.png')));
          images.add(await image(await required('water_phase.png')));
          program = await shader('read_aloud_sakura');
          sprite = await _makePetalSprite();
        } else {
          program = await shader('read_aloud_rain_night');
          sprite = await _makeLeafAtlas();
        }
      }
      return ReadAloudOriginalSceneTextures._(
        effect,
        List.unmodifiable(images),
        cats,
        program,
        light,
        sprite,
        poster,
      );
    } catch (error, stack) {
      for (final image in images) {
        image.dispose();
      }
      sprite?.dispose();
      poster?.dispose();
      debugPrint(
        'NG ${effect.name} scene could not be decoded: $error\n$stack',
      );
      return null;
    }
  }

  void _dispose() {
    for (final image in images) {
      image.dispose();
    }
    sprite?.dispose();
    poster?.dispose();
  }
}

class _SceneCacheEntry {
  _SceneCacheEntry(this.future);
  final Future<ReadAloudOriginalSceneTextures?> future;
  int users = 0, lastUsed = 0;
}

double _smooth(double low, double high, double value) {
  final p = ((value - low) / (high - low)).clamp(0.0, 1.0);
  return p * p * (3 - 2 * p);
}

Future<ui.Image> _rgbaImage(Uint8List rgba, int width, int height) {
  final result = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    width,
    height,
    ui.PixelFormat.rgba8888,
    result.complete,
  );
  return result.future;
}

Future<ui.Image> _makePetalSprite() {
  const size = 128;
  final rgba = Uint8List(size * size * 4);
  double field(double x, double y) {
    final p = -y + .15;
    final base = x * x + p * p - 1;
    return base * base * base - x * x * p * p * p;
  }

  const step = 2.6 / size;
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final px = (x + .5) * step - 1.3, py = (y + .5) * step - 1.3;
      final value = field(px, py);
      final edge = math.max(
        .012,
        (field(px + step, py) - value).abs() +
            (field(px, py + step) - value).abs(),
      );
      final alpha = (1 - _smooth(-edge, edge, value)) * 255;
      final i = (y * size + x) * 4;
      final premultiplied = alpha.round().clamp(0, 255);
      rgba[i] = rgba[i + 1] = rgba[i + 2] = premultiplied;
      rgba[i + 3] = premultiplied;
    }
  }
  return _rgbaImage(rgba, size, size);
}

const _leafColors = [
  ui.Color(0xff4d6a2a),
  ui.Color(0xff4d6200),
  ui.Color(0xff4d4f00),
  ui.Color(0xff657b30),
];

Future<ui.Image> _makeLeafAtlas() {
  const tileWidth = 64, height = 128, width = tileWidth * 8;
  final rgba = Uint8List(width * height * 4);
  for (var tile = 0; tile < 8; tile++) {
    final variant = tile ~/ 4;
    for (var y = 0; y < height; y++) {
      final py = (y + .5) / height * 2 - 1, vertical = py.abs();
      final bound = variant == 0
          ? math.pow(math.max(0, 1 - vertical * vertical), .58).toDouble()
          : math.pow(math.max(0, 1 - vertical), .36).toDouble() *
                (.82 + .18 * (1 - vertical));
      for (var x = 0; x < tileWidth; x++) {
        final px = (x + .5) / tileWidth * 2 - 1;
        final distance = px.abs() - bound;
        final edge = math.max(.015, 3 / tileWidth);
        final coverage =
            (1 - _smooth(-edge, edge, distance)) *
            (1 - _smooth(.96, 1, vertical));
        final border = _smooth(-.12, -.015, distance) * coverage;
        final vein =
            (1 - _smooth(.012, .050, px.abs())) *
            (1 - _smooth(.15, .82, vertical));
        var color = ui.Color.lerp(
          _leafColors[tile % 4],
          const ui.Color(0xff1c260c),
          border * .72,
        )!;
        color = ui.Color.lerp(color, const ui.Color(0xffadb85c), vein * .52)!;
        final index = (y * width + tile * tileWidth + x) * 4;
        rgba[index] = (color.r * coverage * 255).round();
        rgba[index + 1] = (color.g * coverage * 255).round();
        rgba[index + 2] = (color.b * coverage * 255).round();
        rgba[index + 3] = (coverage * 255).round().clamp(0, 255);
      }
    }
  }
  return _rgbaImage(rgba, width, height);
}

/// Original artwork and original animation coordinates share one repaint layer.
class ReadAloudOriginalScenePainter extends CustomPainter {
  ReadAloudOriginalScenePainter({
    required this.textures,
    required this.clock,
    required this.settings,
    required this.color,
  }) : super(repaint: clock);
  final ReadAloudOriginalSceneTextures textures;
  final ValueListenable<double> clock;
  final ReadAloudBackgroundSettings settings;
  final ui.Color color;
  double get seconds => clock.value;
  double get strength => settings.intensity / 100;
  @override
  void paint(ui.Canvas canvas, ui.Size size) {
    if (size.isEmpty) {
      return;
    }
    canvas.save();
    canvas.clipRect(ui.Offset.zero & size);
    if (textures.effect == ReadAloudMotionEffect.cats) {
      _cats(canvas, size);
    } else {
      _background(canvas, size);
      if (strength > 0) {
        textures.effect == ReadAloudMotionEffect.sakura
            ? _petals(canvas, size)
            : _rain(canvas, size);
      }
    }
    canvas.restore();
  }

  void _background(ui.Canvas canvas, ui.Size size) {
    final image = textures.images.first;
    final scale = math.max(
      size.width / image.width,
      size.height / image.height,
    );
    final rect = ui.Rect.fromLTWH(
      (size.width - image.width * scale) / 2,
      (size.height - image.height * scale) / 2,
      image.width * scale,
      image.height * scale,
    );
    canvas.save();
    canvas.translate(rect.left, rect.top);
    final shader = textures.program?.fragmentShader();
    if (shader == null) {
      canvas.drawImageRect(
        image,
        ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        ui.Rect.fromLTWH(0, 0, rect.width, rect.height),
        ui.Paint()..filterQuality = ui.FilterQuality.low,
      );
    } else {
      try {
        final motion =
            textures.effect == ReadAloudMotionEffect.sakura && strength > 0
            ? .28 + strength * .72
            : strength;
        shader
          ..setFloat(0, rect.width)
          ..setFloat(1, rect.height)
          ..setFloat(
            2,
            seconds %
                (textures.effect == ReadAloudMotionEffect.sakura ? 4096 : 20),
          )
          ..setFloat(3, motion)
          ..setImageSampler(0, image);
        if (textures.effect == ReadAloudMotionEffect.sakura) {
          shader
            ..setImageSampler(1, textures.images[1])
            ..setImageSampler(2, textures.images[2]);
        }
        canvas.drawRect(
          ui.Rect.fromLTWH(0, 0, rect.width, rect.height),
          ui.Paint()..shader = shader,
        );
      } finally {
        shader.dispose();
      }
    }
    canvas.restore();
  }

  void _cats(ui.Canvas canvas, ui.Size size) {
    final poster = textures.poster;
    if (strength == 0 && poster != null) {
      paintImage(
        canvas: canvas,
        rect: ui.Offset.zero & size,
        image: poster,
        fit: BoxFit.cover,
        filterQuality: ui.FilterQuality.low,
      );
      return;
    }
    final scene = textures.cats!;
    final scale = math.max(size.width / 720, size.height / 1280);
    canvas.save();
    canvas.translate(
      (size.width - 720 * scale) / 2,
      (size.height - 1280 * scale) / 2,
    );
    canvas.scale(scale);
    scene.layers[0].paint(canvas, textures.images[0], seconds, strength);
    canvas.save();
    canvas.translate(
      (720 - size.width / scale) / 2,
      (1280 - size.height / scale) / 2,
    );
    final light = textures.lightProgram?.fragmentShader();
    if (light != null && strength > 0) {
      try {
        light
          ..setFloat(0, size.width / scale)
          ..setFloat(1, size.height / scale)
          ..setFloat(2, seconds % 10)
          ..setFloat(3, strength);
        canvas.drawRect(
          ui.Rect.fromLTWH(0, 0, size.width / scale, size.height / scale),
          ui.Paint()..shader = light,
        );
      } finally {
        light.dispose();
      }
    }
    canvas.restore();
    if (strength > 0) {
      _catBirds(canvas);
    }
    scene.layers[1].paint(canvas, textures.images[1], seconds, strength);
    if (strength > 0) {
      _catLeaves(canvas, false);
    }
    for (var index = 2; index < 7; index++) {
      scene.layers[index].paint(
        canvas,
        textures.images[index],
        seconds,
        strength,
      );
    }
    if (strength > 0) {
      _catLeaves(canvas, true);
    }
    canvas.restore();
  }

  void _catBirds(ui.Canvas canvas) {
    final t = seconds % 10;
    final paint = ui.Paint()
      ..color = ui.Color.fromRGBO(23, 41, 20, .42 * strength);
    for (var i = 0; i < 3; i++) {
      final phase = (t / 10 + i / 3) % 1;
      final x = -70 + phase * 940,
          y = 1280 - (1120 + math.sin(phase * math.pi) * 95 + i * 24);
      final wing = math.sin(t * 8 + i * 1.7) * 4.5, size = 8 + i * 1.7;
      canvas.drawPath(
        ui.Path()
          ..moveTo(x, y)
          ..lineTo(x - size, y - wing)
          ..lineTo(x - 1, y + 2)
          ..close()
          ..moveTo(x, y)
          ..lineTo(x + size, y + wing)
          ..lineTo(x + 1, y + 2)
          ..close(),
        paint,
      );
    }
  }

  void _catLeaves(ui.Canvas canvas, bool front) {
    for (var i = 0; i < (front ? 8 : 14); i++) {
      final seed = ReadAloudCatsScene.hash(i + (front ? 109 : 17)),
          seed2 = ReadAloudCatsScene.hash(i + (front ? 307 : 61));
      final phase = ((seconds % 10) / 10 + seed) % 1;
      final x =
          seed2 * 820 - 50 + math.sin(phase * math.pi * 2 + seed * 9) * 42;
      final y = 1280 - (1370 - phase * 1540);
      final width = (front ? 8 : 5) + seed * 8,
          height = width * (.42 + seed2 * .2);
      final angle = phase * math.pi * 2 + seed2 * 4;
      final path = ui.Path();
      for (var point = 0; point < 6; point++) {
        final local = point * math.pi * 2 / 6;
        final dx = math.cos(local) * width, dy = math.sin(local) * height;
        final px = x + dx * math.cos(angle) - dy * math.sin(angle),
            py = y - dx * math.sin(angle) - dy * math.cos(angle);
        point == 0 ? path.moveTo(px, py) : path.lineTo(px, py);
      }
      path.close();
      canvas.drawPath(
        path,
        ui.Paint()
          ..color = ui.Color.fromRGBO(
            i % 4 == 0 ? 184 : 71,
            i % 4 == 0 ? 199 : 122,
            31,
            (front ? .56 : .34) * strength,
          ),
      );
    }
  }

  void _petals(ui.Canvas canvas, ui.Size size) {
    final sprite = textures.sprite!;
    final batch = _SpriteBatch();
    final scale = math.min(size.width / 732, size.height / 1626);
    for (var i = 0; i < (360 * strength).round(); i++) {
      final p = ReadAloudSceneMotion.petal(i, seconds, strength);
      final base = p.hue > .75
          ? const ui.Color(0xffffbce3)
          : const ui.Color(0xfff9d5ef);
      batch.quad(
        x: p.x * size.width / 732,
        y: p.y * size.height / 1626,
        width: p.size * p.flutter * scale * 1.3,
        height: p.size * scale * 1.3,
        rotation: p.rotation,
        color: base.withValues(alpha: p.alpha),
        texture: ui.Rect.fromLTWH(
          0,
          0,
          sprite.width.toDouble(),
          sprite.height.toDouble(),
        ),
      );
    }
    batch.paint(canvas, sprite);
  }

  void _rain(ui.Canvas canvas, ui.Size size) {
    final scale = math.max(size.width / 732, size.height / 1626);
    canvas.save();
    canvas.translate(
      (size.width - 732 * scale) / 2,
      (size.height - 1626 * scale) / 2,
    );
    canvas.scale(scale);
    const lengths = [18.0, 30.0, 48.0, 76.0],
        widths = [.45, .65, .9, 1.2],
        alphas = [.065, .095, .14, .2];
    for (var layer = 0; layer < 4; layer++) {
      final lines = ui.Path();
      for (var i = 0; i < ReadAloudSceneMotion.rainCounts[layer]; i++) {
        final point = ReadAloudSceneMotion.rain(i, layer, seconds);
        lines
          ..moveTo(point.dx, point.dy)
          ..lineTo(point.dx, point.dy + lengths[layer]);
      }
      canvas.drawPath(
        lines,
        ui.Paint()
          ..color = const ui.Color(
            0xffcce0d6,
          ).withValues(alpha: alphas[layer] * 1.3416407865 * strength)
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = widths[layer]
          ..strokeCap = ui.StrokeCap.round,
      );
    }
    _droplets(canvas);
    _fog(canvas);
    _rainLeaves(canvas);
    canvas.restore();
  }

  void _droplets(ui.Canvas canvas) {
    final loop = (seconds % 20) / 20;
    for (var i = 0; i < 48; i++) {
      final cycles = 2 + (ReadAloudSceneMotion.rainHash(i + 300) * 5).floor();
      final phase =
          (loop * cycles + ReadAloudSceneMotion.rainHash(i + 390)) % 1;
      if (phase > .68) {
        continue;
      }
      final life = math.min(phase / .68, 1.0);
      final radius =
          (2 + ReadAloudSceneMotion.rainHash(i + 410) * 9) * (.55 + life * .70);
      final alpha = math.sin(life * math.pi) * .16 * 1.6 * strength;
      final x = 18 + ReadAloudSceneMotion.rainHash(i + 430) * 696;
      final y = 28 + ReadAloudSceneMotion.rainHash(i + 450) * 1516;
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(.12);
      final rect = ui.Rect.fromLTRB(
        -radius * .72,
        -radius,
        radius * .72,
        radius,
      );
      final gradient = RadialGradient(
        center: const Alignment(-.3472222, -.25),
        radius: .80,
        colors: [
          const ui.Color(0xffe1eee7).withValues(alpha: alpha * .65),
          const ui.Color(0xffaeccbe).withValues(alpha: alpha * .20),
          const ui.Color(0xffe2eee8).withValues(alpha: alpha),
          const ui.Color(0xffb4cdc0).withValues(alpha: 0),
        ],
        stops: const [.10, .595, .802, 1],
      );
      canvas.drawOval(rect, ui.Paint()..shader = gradient.createShader(rect));
      canvas.restore();
    }
  }

  void _fog(ui.Canvas canvas) {
    final loop = (seconds % 20) / 20;
    for (var i = 0; i < 6; i++) {
      final side = i ~/ 3, index = i % 3, seed = 600 + (i ~/ 3) * 17 + i % 3;
      final hash = ReadAloudSceneMotion.rainHash(seed);
      final x =
          (side == 0 ? -35 : 767) +
          math.sin(math.pi * 2 * (loop * (1 + index % 2) + hash)) * 28;
      final y =
          240 +
          index * 470 +
          math.sin(
                math.pi *
                    2 *
                    (loop * (1 + (index + 1) % 2) +
                        ReadAloudSceneMotion.rainHash(seed + 1)),
              ) *
              55;
      final radius = 160 + hash * 90;
      final rect = ui.Rect.fromCircle(center: ui.Offset(x, y), radius: radius);
      canvas.drawCircle(
        ui.Offset(x, y),
        radius,
        ui.Paint()
          ..blendMode = ui.BlendMode.screen
          ..shader = RadialGradient(
            colors: [
              const ui.Color(
                0xff8aa395,
              ).withValues(alpha: .037 * 1.6 * strength),
              const ui.Color(0x008aa395),
            ],
          ).createShader(rect),
      );
    }
  }

  void _rainLeaves(ui.Canvas canvas) {
    final batch = _SpriteBatch();
    final loop = (seconds % 20) / 20;
    final sprite = textures.sprite!;
    for (var i = 0; i < 25; i++) {
      final seed = 5000 + i * 37;
      double hash(int offset) => ReadAloudSceneMotion.rainHash(seed + offset);
      final phase = (loop + hash(3)) % 1;
      final alpha =
          .89 *
          math.min(
            (phase / .10).clamp(0.0, 1.0),
            ((1 - phase) / .12).clamp(0.0, 1.0),
          ) *
          .7745966692 *
          strength;
      final right = hash(1) > .70;
      final startX = right ? 737 + hash(4) * 30 : hash(4) * 608;
      final startY = (right ? 145 : 175) + hash(5) * 113;
      final drift = right ? 80 + hash(6) * 60 : 30 + hash(6) * 50;
      final sway =
          math.sin(math.pi * 2 * (phase + hash(9))) * (8 + hash(10) * 12);
      final x = startX - drift * phase + sway,
          y = startY + (850 + hash(7) * 300) * phase;
      final small = hash(13) < .24,
          size = (small ? 24 : 42) + hash(14) * (small ? 12 : 16);
      final rotation =
          hash(17) * math.pi * 2 +
          phase * (hash(15) < .5 ? -1 : 1) * (.25 + hash(16) * .35) +
          math.sin(math.pi * 2 * (phase + hash(18))) * .12;
      final flip = .72 + math.cos(math.pi * 2 * (phase + hash(19))) * .28;
      final variant = hash(20) < .5 ? 0 : 1,
          palette = (hash(21) * 4).floor().clamp(0, 3);
      batch.quad(
        x: x,
        y: y,
        width: size * (variant == 0 ? .90 : .68) * flip,
        height: size * (variant == 0 ? 1.08 : 1.16),
        rotation: rotation,
        color: const ui.Color(
          0xffffffff,
        ).withValues(alpha: alpha.clamp(0.0, 1.0)),
        texture: ui.Rect.fromLTWH((variant * 4 + palette) * 64.0, 0, 64, 128),
      );
    }
    batch.paint(canvas, sprite);
  }

  @override
  bool shouldRepaint(ReadAloudOriginalScenePainter oldDelegate) =>
      oldDelegate.textures != textures ||
      oldDelegate.settings != settings ||
      oldDelegate.clock != clock ||
      oldDelegate.color != color;
}

class _SpriteBatch {
  final _positions = <double>[], _uv = <double>[];
  final _colors = <int>[], _indices = <int>[];
  void quad({
    required double x,
    required double y,
    required double width,
    required double height,
    required double rotation,
    required ui.Color color,
    required ui.Rect texture,
  }) {
    final base = _colors.length;
    final cosine = math.cos(rotation), sine = math.sin(rotation);
    for (final (px, py) in [(-.5, -.5), (.5, -.5), (-.5, .5), (.5, .5)]) {
      final dx = px * width, dy = py * height;
      _positions.addAll([
        x + dx * cosine - dy * sine,
        y + dx * sine + dy * cosine,
      ]);
      _uv.addAll([
        px < 0 ? texture.left : texture.right,
        py < 0 ? texture.top : texture.bottom,
      ]);
      _colors.add(color.toARGB32());
    }
    _indices.addAll([base, base + 1, base + 2, base + 2, base + 1, base + 3]);
  }

  void paint(ui.Canvas canvas, ui.Image sprite) {
    if (_colors.isEmpty) {
      return;
    }
    final vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      Float32List.fromList(_positions),
      textureCoordinates: Float32List.fromList(_uv),
      colors: Int32List.fromList(_colors),
      indices: Uint16List.fromList(_indices),
    );
    final matrix = Float64List.fromList([
      1,
      0,
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      0,
      1,
    ]);
    final shader = ui.ImageShader(
      sprite,
      ui.TileMode.clamp,
      ui.TileMode.clamp,
      matrix,
      filterQuality: ui.FilterQuality.low,
    );
    try {
      canvas.drawVertices(
        vertices,
        ui.BlendMode.modulate,
        ui.Paint()..shader = shader,
      );
    } finally {
      vertices.dispose();
      shader.dispose();
    }
  }
}
