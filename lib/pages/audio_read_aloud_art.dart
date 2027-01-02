import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show MethodChannel, StandardMessageCodec;
import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../services/audio_page_theme.dart';
import '../services/poster_cache.dart';
import '../services/read_aloud_background.dart';
import '../services/read_aloud_motion_environment.dart';
import '../services/read_aloud_soft_light.dart';
import '../services/shelf_store.dart';
import '../services/system_tts.dart';
import '../widgets/app_motion.dart';
import '../widgets/shelf/shelf_cover_image.dart';
import 'read_aloud_effect_surface.dart';
import 'read_aloud_scene_surface.dart';
import 'audio_read_aloud_background.dart' show ReadAloudCoverTheme;

Color _backdropTint(Color color) {
  final hsl = HSLColor.fromColor(color);
  return hsl.withSaturation(hsl.saturation * .24).toColor();
}

/// Cover-derived atmosphere behind the read-aloud cover and controls.
class ReadAloudBackdrop extends StatefulWidget {
  const ReadAloudBackdrop({
    super.key,
    required this.eink,
    required this.oled,
    this.book,
    this.settings,
    this.store,
    this.publishCoverColor = true,
    this.animationAllowed = true,
    this.backgroundOnly = false,
    this.motionEnvironment,
  });

  final bool eink, oled;
  final SystemTtsBook? book;
  final ReadAloudBackgroundSettings? settings;
  final ReadAloudBackgroundStore? store;

  /// Only the player backdrop publishes. Drawer previews use their own local
  /// extraction without changing the palette captured by the surrounding route.
  final bool publishCoverColor;
  final bool animationAllowed;
  final bool backgroundOnly;
  final ReadAloudMotionEnvironment? motionEnvironment;

  @override
  State<ReadAloudBackdrop> createState() => _ReadAloudBackdropState();
}

class _ReadAloudBackdropState extends State<ReadAloudBackdrop>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _animation = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  );
  ReadAloudBackgroundStore get _store =>
      widget.store ?? ReadAloudBackgroundStore.instance;
  ReadAloudBackgroundSettings get _settings => widget.settings ?? _store.value;
  final _ownedEnvironment = ReadAloudMotionEnvironment();
  ReadAloudMotionEnvironment get _environment =>
      widget.motionEnvironment ?? _ownedEnvironment;
  Color _coverColor = ReadAloudCoverTheme.fallback;
  ReadAloudSoftLightPalette _softLight = ReadAloudSoftLightPalette.neutral;
  ReadAloudCoverTheme? _coverTheme;
  bool _foreground = true;
  int _coverRequest = 0;
  int _paletteRequest = 0;
  String? _artworkSource;

  Color get _playerColor {
    final seed = _store.playerSeed(
      dark: Theme.of(context).brightness == Brightness.dark,
      eink: widget.eink,
      settings: _settings,
    );
    return seed == null ? _coverColor : Color(seed);
  }

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _store.addListener(_changed);
    _environment.addListener(_changed);
    _environment.start();
    ShelfStore.instance.listenable.addListener(_artworkChanged);
    unawaited(_store.load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _coverTheme = ReadAloudCoverTheme.maybeOf(context);
    _refreshArtwork();
    _publishCoverColor();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(ReadAloudBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.motionEnvironment != widget.motionEnvironment) {
      (oldWidget.motionEnvironment ?? _ownedEnvironment).removeListener(
        _changed,
      );
      _environment.addListener(_changed);
      _environment.start();
    }
    if (oldWidget.store != widget.store) {
      (oldWidget.store ?? ReadAloudBackgroundStore.instance).removeListener(
        _changed,
      );
      _store.addListener(_changed);
      unawaited(_store.load());
    }
    if (oldWidget.book?.bookId != widget.book?.bookId ||
        oldWidget.book?.coverUrl != widget.book?.coverUrl ||
        oldWidget.eink != widget.eink) {
      _artworkSource = null;
    }
    _refreshArtwork();
    _publishCoverColor();
    _syncAnimation();
  }

  void _refreshArtwork() {
    final book = widget.book;
    final source = book == null
        ? ''
        : ShelfCoverImage.tintArtwork(context, _coverItem, 100).source ?? '';
    if (_artworkSource == source) return;
    _artworkSource = source;
    unawaited(_readCoverColor(source));
  }

  void _artworkChanged() {
    if (!mounted) return;
    setState(_refreshArtwork);
  }

  void _publishCoverColor() {
    final theme = _coverTheme;
    if (!widget.publishCoverColor || theme == null) return;
    final value = _playerColor;
    final drawerValue = _softLight.primary;
    final request = ++_paletteRequest;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          widget.publishCoverColor &&
          request == _paletteRequest &&
          _playerColor == value &&
          _softLight.primary == drawerValue &&
          _coverTheme == theme) {
        if (theme.color.value != value) theme.color.value = value;
        final drawer = theme.drawerColor;
        if (drawer != null && drawer.value != drawerValue) {
          drawer.value = drawerValue;
        }
      }
    });
  }

  Future<void> _readCoverColor(String url) async {
    final request = ++_coverRequest;
    _coverColor = ReadAloudCoverTheme.fallback;
    _softLight = ReadAloudSoftLightPalette.neutral;
    _publishCoverColor();
    if (url.isEmpty || widget.eink) {
      return;
    }
    try {
      final file = isRemoteCover(url)
          ? await PosterCache.instance.getSingleFile(
              url,
              headers: PosterCacheFileService.coverHeaders,
            )
          : File(url.startsWith('file:') ? Uri.parse(url).toFilePath() : url);
      if (!await file.exists()) return;
      final bytes = await file.readAsBytes();
      final color = await coverDominantColor(bytes);
      final softLight = await ReadAloudSoftLightPalette.decode(bytes);
      if (!mounted || request != _coverRequest) return;
      setState(() {
        _coverColor = color ?? ReadAloudCoverTheme.fallback;
        _softLight = softLight;
      });
      _publishCoverColor();
    } catch (_) {
      // Keep the neutral palette when the shared artwork is unavailable.
    }
  }

  void _changed() {
    if (!mounted) return;
    _publishCoverColor();
    _syncAnimation();
    setState(() {});
  }

  bool get _motion =>
      _foreground &&
      _environment.allowed &&
      widget.animationAllowed &&
      !widget.eink &&
      AppMotion.enabled(context) &&
      TickerMode.valuesOf(context).enabled &&
      _settings.kind == ReadAloudBackgroundKind.motion &&
      _settings.effect != ReadAloudMotionEffect.package &&
      _settings.intensity > 0;

  void _syncAnimation() {
    if (_motion && !_settings.effect.isScene) {
      if (!_animation.isAnimating) _animation.repeat();
    } else {
      _animation.stop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncAnimation();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _store.removeListener(_changed);
    _environment.removeListener(_changed);
    _ownedEnvironment.dispose();
    ShelfStore.instance.listenable.removeListener(_artworkChanged);
    _animation.dispose();
    super.dispose();
  }

  MediaItem get _coverItem => MediaItem(
    id: widget.book!.bookId,
    title: widget.book!.title,
    cover: widget.book!.coverUrl,
    author: '',
    badge: '',
    ep: '',
    kind: 'book',
  );

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    final playerColor = _playerColor;
    final backdropTint = _backdropTint(playerColor);
    final package = _store.packages
        .where((p) => p.id == settings.packageId)
        .firstOrNull;
    final color = switch (settings.colorMode) {
      ReadAloudColorMode.original =>
        settings.effect == ReadAloudMotionEffect.fluid
            ? const Color(0xff36a9d0)
            : const Color(0xffff5018),
      ReadAloudColorMode.cover => playerColor,
      ReadAloudColorMode.custom => Color(settings.customColor),
    };
    final canvasMotion = AnimatedBuilder(
      animation: _animation,
      builder: (_, _) => CustomPaint(
        key: ValueKey(
          _motion
              ? 'read-aloud-background-animated'
              : 'read-aloud-background-still',
        ),
        painter: _ReadAloudMotionPainter(
          settings: settings,
          color: color,
          phase: _motion ? _animation.value * math.pi * 2 : 0,
        ),
      ),
    );
    return ExcludeSemantics(
      child: IgnorePointer(
        child: RepaintBoundary(
          key: const ValueKey('read-aloud-background'),
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(
                painter:
                    !widget.eink &&
                        settings.kind == ReadAloudBackgroundKind.softLight
                    ? ReadAloudSoftLightPainter(_softLight, oled: widget.oled)
                    : _ReadAloudBackdropPainter(
                        eink: widget.eink,
                        oled: widget.oled,
                        coverColor: backdropTint,
                      ),
              ),
              if (!widget.eink &&
                  settings.kind != ReadAloudBackgroundKind.softLight &&
                  widget.book != null &&
                  widget.book!.coverUrl.isNotEmpty)
                ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                  child: Transform.scale(
                    scale: 1.06,
                    child: Opacity(
                      opacity: .76,
                      child: LayoutBuilder(
                        builder: (context, box) => ShelfCoverImage(
                          item: _coverItem,
                          width: box.maxWidth,
                          height: box.maxHeight,
                          fit: BoxFit.fill,
                          fallback: const SizedBox.expand(),
                        ),
                      ),
                    ),
                  ),
                ),
              if (!widget.eink &&
                  settings.kind == ReadAloudBackgroundKind.motion &&
                  settings.effect == ReadAloudMotionEffect.package &&
                  package != null)
                if (package.runApproved &&
                    Platform.isAndroid &&
                    _foreground &&
                    _environment.allowed &&
                    widget.animationAllowed &&
                    settings.intensity > 0 &&
                    AppMotion.enabled(context) &&
                    TickerMode.valuesOf(context).enabled)
                  ReadAloudEffectSurface(
                    key: ValueKey(package.sha256),
                    package: package,
                    intensity: settings.intensity,
                  )
                else
                  Image.file(
                    File(package.fallbackPath),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const SizedBox.expand(),
                  ),
              if (!widget.eink &&
                  settings.kind == ReadAloudBackgroundKind.motion &&
                  settings.effect != ReadAloudMotionEffect.package &&
                  (settings.intensity > 0 || settings.effect.isScene))
                settings.effect.isScene
                    ? ReadAloudSceneSurface(
                        key: ValueKey(
                          'read-aloud-scene-${settings.effect.name}',
                        ),
                        settings: settings,
                        color: color,
                        animated: _motion,
                      )
                    : _motion && Platform.isAndroid
                    ? _ReadAloudNativeMotion(
                        // A rotated AndroidView can retain its old texture
                        // height. Recreate the surface on an orientation change,
                        // but keep it alive during sheet and slider animations.
                        key: ValueKey((
                          settings.effect,
                          MediaQuery.orientationOf(context),
                        )),
                        settings: settings,
                        color: color,
                        fallback: canvasMotion,
                      )
                    : canvasMotion,
              if (!widget.eink &&
                  settings.kind != ReadAloudBackgroundKind.softLight)
                AnimatedOpacity(
                  key: const ValueKey('read-aloud-control-shade'),
                  opacity:
                      widget.backgroundOnly &&
                          settings.kind == ReadAloudBackgroundKind.motion
                      ? .26
                      : 1,
                  duration: AppMotion.enabled(context)
                      ? const Duration(milliseconds: 210)
                      : Duration.zero,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient:
                          settings.kind == ReadAloudBackgroundKind.motion &&
                              settings.effect.isScene
                          ? const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: [0, .18, .34, .45, .68, 1],
                              colors: [
                                Color(0x33000000),
                                Color(0x44000000),
                                Color(0x99000000),
                                Color(0x99000000),
                                Color(0x99000000),
                                Color(0xdd000000),
                              ],
                            )
                          : const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: [0, .42, .68, 1],
                              colors: [
                                Color(0x22000000),
                                Color(0x33000000),
                                Color(0x99000000),
                                Color(0xdd000000),
                              ],
                            ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Android uses the original GLES simulation and fire compositor. The fallback
/// is retained when this build has no plugin, GLES is unavailable or a renderer
/// reports a terminal failure. Imported packages never enter this code path.
class _ReadAloudNativeMotion extends StatefulWidget {
  const _ReadAloudNativeMotion({
    super.key,
    required this.settings,
    required this.color,
    required this.fallback,
  });
  final ReadAloudBackgroundSettings settings;
  final Color color;
  final Widget fallback;
  @override
  State<_ReadAloudNativeMotion> createState() => _ReadAloudNativeMotionState();
}

class _ReadAloudNativeMotionState extends State<_ReadAloudNativeMotion> {
  bool _supported = false, _failed = false;
  MethodChannel? _channel;
  Map<String, Object?> get _parameters => {
    ...widget.settings.toJson(),
    'intensity': widget.settings.intensity,
    'color': widget.color.toARGB32(),
  };

  @override
  void initState() {
    super.initState();
    unawaited(_probe());
  }

  Future<void> _probe() async {
    try {
      final supported = await const MethodChannel('fqapp/read_aloud_background')
          .invokeMethod<bool>('available', {
            'effect': widget.settings.effect.name,
          });
      if (mounted) setState(() => _supported = supported == true);
    } catch (_) {
      // Older or unsupported builds continue using the Canvas renderer.
    }
  }

  @override
  void didUpdateWidget(_ReadAloudNativeMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_channel != null && !_failed) unawaited(_update());
  }

  Future<void> _update() async {
    try {
      await _channel?.invokeMethod<void>('update', _parameters);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _created(int id) {
    if (!mounted) return;
    final channel = _channel = MethodChannel('fqapp/read_aloud_background/$id');
    channel.setMethodCallHandler((call) async {
      if (call.method == 'error' && mounted) setState(() => _failed = true);
    });
    unawaited(_update());
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !_supported || _failed
      ? widget.fallback
      : AndroidView(
          viewType: 'fqapp/read_aloud_background',
          creationParams: _parameters,
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: _created,
          layoutDirection: TextDirection.ltr,
        );
}

/// Canvas fallback for platforms without the Android GLES renderer. Flame
/// density is advected upward through smooth noise; fluid ribbons follow a
/// periodic velocity field rather than moving a screenshot or cover bitmap.
class _ReadAloudMotionPainter extends CustomPainter {
  const _ReadAloudMotionPainter({
    required this.settings,
    required this.color,
    required this.phase,
  });
  final ReadAloudBackgroundSettings settings;
  final Color color;
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final strength = settings.intensity / 100;
    if (settings.effect == ReadAloudMotionEffect.flame) {
      _flame(canvas, size, strength);
    } else {
      switch (settings.fluidStyle) {
        case ReadAloudFluidStyle.smoke:
          _smoke(canvas, size, strength);
        case ReadAloudFluidStyle.water:
          _water(canvas, size, strength);
        case ReadAloudFluidStyle.edge:
          _edge(canvas, size, strength);
      }
    }
  }

  double _hash(double x, double y) {
    final n = math.sin(x * 127.1 + y * 311.7) * 43758.5453;
    return n - n.floor();
  }

  double _noise(double x, double y) {
    final ix = x.floorToDouble(), iy = y.floorToDouble();
    final dx = x - ix, dy = y - iy;
    final u = dx * dx * (3 - 2 * dx), v = dy * dy * (3 - 2 * dy);
    final a = _hash(ix, iy), b = _hash(ix + 1, iy);
    final c = _hash(ix, iy + 1), d = _hash(ix + 1, iy + 1);
    return a + (b - a) * u + (c - a) * v + (a - b - c + d) * u * v;
  }

  void _flame(Canvas canvas, Size size, double strength) {
    const cols = 34, rows = 46;
    final points = <Offset>[];
    final colors = <Color>[];
    final indices = <int>[];
    final style = settings.fireStyle;
    for (var row = 0; row <= rows; row++) {
      final y = row / rows;
      final rise = 1 - y;
      for (var col = 0; col <= cols; col++) {
        final x = col / cols;
        final drift = .08 * math.sin(phase * 3 + rise * 9);
        final n =
            _noise(x * 6 + drift, rise * 5 - phase * 2) * .65 +
            _noise(x * 13 - drift, rise * 11 - phase * 4) * .25 +
            _noise(x * 27, rise * 22 - phase * 7) * .10;
        final spread = switch (style) {
          ReadAloudFireStyle.godfire =>
            math.pow((x - .5 - drift).abs() * 1.7, 1.4).toDouble(),
          ReadAloudFireStyle.inferno => .1 + .09 * math.sin(x * 17 + phase),
          ReadAloudFireStyle.rift => (x - .5 - drift).abs() * 3.5,
        };
        final heat =
            ((1 - rise / (.4 + strength * .75)) * 1.3 + n * .85 - .52 - spread)
                .clamp(0.0, 1.0);
        final hot = Color.lerp(
          color,
          const Color(0xffffdf8b),
          (heat * heat * 1.1).clamp(0.0, 1.0),
        )!;
        points.add(Offset(x * size.width, y * size.height));
        colors.add(
          hot.withValues(alpha: (heat * 1.6 * strength).clamp(0.0, .88)),
        );
        if (row < rows && col < cols) {
          final i = row * (cols + 1) + col;
          indices.addAll([
            i,
            i + cols + 1,
            i + 1,
            i + 1,
            i + cols + 1,
            i + cols + 2,
          ]);
        }
      }
    }
    final vertices = ui.Vertices(
      ui.VertexMode.triangles,
      points,
      colors: colors,
      indices: indices,
    );
    canvas.drawVertices(
      vertices,
      BlendMode.srcOver,
      Paint()..blendMode = BlendMode.screen,
    );
    vertices.dispose();
    final ember = Paint();
    for (var i = 0; i < 28; i++) {
      final travel = ((phase / (math.pi * 2) * (1 + i % 3)) + i * .073) % 1;
      final x =
          (.5 + math.sin(i * 17.3) * .36 + .025 * math.sin(phase + i)) *
          size.width;
      ember.color = color.withValues(alpha: (1 - travel) * strength * .45);
      canvas.drawCircle(
        Offset(x, size.height * (1 - travel * .8)),
        .7 + i % 3 * .4,
        ember,
      );
    }
  }

  void _smoke(Canvas canvas, Size size, double strength) {
    for (var ribbon = 0; ribbon < 10; ribbon++) {
      final path = Path();
      for (var step = 0; step <= 65; step++) {
        final y = step / 65;
        final x =
            .5 +
            .25 * math.sin(y * 6 + phase + ribbon * .53) +
            .13 * math.cos(y * 11 - phase * 2 + ribbon * .28);
        final point = Offset(x * size.width, y * size.height);
        if (step == 0) {
          path.moveTo(point.dx, point.dy);
        } else {
          path.lineTo(point.dx, point.dy);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = size.width * (.065 + ribbon * .003)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18)
          ..color = HSVColor.fromColor(color)
              .withHue((HSVColor.fromColor(color).hue + ribbon * 9) % 360)
              .toColor()
              .withValues(alpha: strength * .09),
      );
    }
  }

  void _water(Canvas canvas, Size size, double strength) {
    final bounds = Offset.zero & size;
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = RadialGradient(
          center: Alignment(math.sin(phase) * .4, -.3),
          radius: 1.2,
          colors: [
            color.withValues(alpha: strength * .38),
            Colors.transparent,
          ],
        ).createShader(bounds),
    );
    for (var band = 0; band < 22; band++) {
      final path = Path();
      for (var i = 0; i <= 75; i++) {
        final x = i / 75;
        final y =
            band / 22 +
            math.sin(x * 7 + phase * 2 + band * .5) * .025 +
            math.sin(x * 16 - phase * 3 + band * .24) * .008;
        if (i == 0) {
          path.moveTo(0, y * size.height);
        } else {
          path.lineTo(x * size.width, y * size.height);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2 + band % 3
          ..color = Color.lerp(color, Colors.white, .4)!.withValues(
            alpha: strength * (.07 + .035 * math.sin(band + phase)),
          ),
      );
    }
  }

  void _edge(Canvas canvas, Size size, double strength) {
    final rect = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(12),
      const Radius.circular(40),
    );
    final metric = (Path()..addRRect(rect)).computeMetrics().first;
    for (var i = 0; i < 9; i++) {
      final start = ((phase / (math.pi * 2) + i / 9) % 1) * metric.length;
      final end = math.min(metric.length, start + metric.length * .12);
      canvas.drawPath(
        metric.extractPath(start, end),
        Paint()
          ..color = HSVColor.fromColor(color)
              .withHue((HSVColor.fromColor(color).hue + i * 13) % 360)
              .toColor()
              .withValues(alpha: strength * .65)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
      );
    }
  }

  @override
  bool shouldRepaint(_ReadAloudMotionPainter oldDelegate) =>
      oldDelegate.settings != settings ||
      oldDelegate.color != color ||
      oldDelegate.phase != phase;
}

class _ReadAloudBackdropPainter extends CustomPainter {
  const _ReadAloudBackdropPainter({
    required this.eink,
    required this.oled,
    required this.coverColor,
  });

  final bool eink, oled;
  final Color coverColor;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    if (eink) {
      canvas.drawRect(bounds, Paint()..color = Colors.white);
      return;
    }
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, .25, .57, 1],
          colors: [
            Color.lerp(Colors.black, coverColor, oled ? .16 : .24)!,
            Color.lerp(Colors.black, coverColor, oled ? .11 : .17)!,
            Color.lerp(Colors.black, coverColor, .04)!,
            Colors.black,
          ],
        ).createShader(bounds),
    );
    final arc = Rect.fromLTWH(
      -size.width * .31,
      size.height * .19,
      size.width * 1.52,
      size.height * .32,
    );
    canvas.drawOval(
      arc,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            coverColor.withValues(alpha: oled ? .07 : .10),
            Color.lerp(
              coverColor,
              Colors.white,
              .12,
            )!.withValues(alpha: oled ? .045 : .08),
          ],
        ).createShader(arc),
    );
    // The second circle is almost lost in the background, leaving only an arc.
    final shadow = Rect.fromLTWH(
      size.width * .60,
      -size.height * .08,
      size.width * 1.35,
      size.height * .50,
    );
    canvas.drawOval(
      shadow,
      Paint()..color = Colors.black.withValues(alpha: .07),
    );
  }

  @override
  bool shouldRepaint(_ReadAloudBackdropPainter oldDelegate) =>
      oldDelegate.eink != eink ||
      oldDelegate.oled != oled ||
      oldDelegate.coverColor != coverColor;
}

/// A real cover keeps the app's shared image pipeline. Books without artwork
/// receive a paper jacket with the title and quiet ink botanical decoration.
class ReadAloudCover extends StatelessWidget {
  const ReadAloudCover({
    super.key,
    required this.book,
    required this.eink,
    this.showFallbackTitle = true,
  });

  final SystemTtsBook book;
  final bool eink;
  final bool showFallbackTitle;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final height = constraints.maxHeight;
      final scale = width / 357;
      final radius = 23 * scale;
      final inset = 10 * scale;
      final innerWidth = math.max(0.0, width - 2 * inset);
      final innerHeight = math.max(0.0, height - 2 * inset);
      final paper = _PaperJacket(
        title: showFallbackTitle ? book.title : '',
        eink: eink,
      );
      return Semantics(
        image: true,
        label: showFallbackTitle ? '${book.title}封面' : '封面',
        child: Container(
          decoration: BoxDecoration(
            color: eink ? Colors.white : const Color(0xff51473a),
            borderRadius: BorderRadius.circular(radius),
            border: eink ? Border.all(color: Colors.black) : null,
          ),
          padding: EdgeInsets.all(inset),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16 * scale),
            child: book.coverUrl.trim().isEmpty
                ? paper
                : ShelfCoverImage(
                    item: MediaItem(
                      id: book.bookId,
                      title: book.title,
                      cover: book.coverUrl,
                      author: '',
                      badge: '',
                      ep: '',
                      kind: 'book',
                    ),
                    width: innerWidth,
                    height: innerHeight,
                    fallback: paper,
                  ),
          ),
        ),
      );
    },
  );
}

class _PaperJacket extends StatelessWidget {
  const _PaperJacket({required this.title, required this.eink});

  final String title;
  final bool eink;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => CustomPaint(
      painter: _PaperJacketPainter(eink: eink),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: constraints.maxWidth * .12),
        child: Center(
          child: Text(
            title,
            maxLines: 5,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Home Serif',
              fontSize: constraints.maxWidth * .095,
              height: 1.5,
              letterSpacing: constraints.maxWidth * .006,
              fontWeight: FontWeight.w500,
              color: eink ? Colors.black : const Color(0xff302a20),
            ),
          ),
        ),
      ),
    ),
  );
}

class _PaperJacketPainter extends CustomPainter {
  const _PaperJacketPainter({required this.eink});

  final bool eink;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 357, size.height / 507);
    const paper = Rect.fromLTWH(0, 0, 357, 507);
    canvas.drawRect(
      paper,
      eink
          ? (Paint()..color = Colors.white)
          : (Paint()
              ..shader = const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xffe8e3d5),
                  Color(0xfff2eee3),
                  Color(0xffe4dece),
                ],
              ).createShader(paper)),
    );
    if (!eink) _grain(canvas);
    final ink = eink ? Colors.black : const Color(0xff918367);
    final line = Paint()
      ..color = ink.withValues(alpha: eink ? 1 : .58)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .65;
    canvas.drawRect(const Rect.fromLTRB(2, 21, 355, 486), line);
    canvas.drawRect(const Rect.fromLTRB(11, 30, 346, 477), line);
    line.color = ink.withValues(alpha: eink ? 1 : .44);
    _dashedFrame(canvas, line);
    _cloud(canvas, const Offset(23, 43), ink);
    canvas.save();
    canvas.translate(334, 464);
    canvas.rotate(math.pi);
    _cloud(canvas, Offset.zero, ink);
    canvas.restore();
    _plum(canvas, ink);
    _bamboo(canvas, ink);
    canvas.restore();
  }

  void _grain(Canvas canvas) {
    final random = math.Random(817);
    final grain = Paint()..strokeWidth = .35;
    for (var i = 0; i < 1300; i++) {
      final point = Offset(
        random.nextDouble() * 357,
        random.nextDouble() * 507,
      );
      grain.color = const Color(
        0xff7a6b48,
      ).withValues(alpha: .025 + random.nextDouble() * .055);
      canvas.drawLine(
        point,
        point + Offset(random.nextDouble() * 2.4, .4),
        grain,
      );
    }
  }

  void _dashedFrame(Canvas canvas, Paint paint) {
    for (var x = 15.0; x < 342; x += 7) {
      canvas.drawLine(Offset(x, 34), Offset(math.min(x + 4, 342.0), 34), paint);
      canvas.drawLine(
        Offset(x, 473),
        Offset(math.min(x + 4, 342.0), 473),
        paint,
      );
    }
    for (var y = 34.0; y < 473; y += 7) {
      canvas.drawLine(Offset(15, y), Offset(15, math.min(y + 4, 473.0)), paint);
      canvas.drawLine(
        Offset(342, y),
        Offset(342, math.min(y + 4, 473.0)),
        paint,
      );
    }
  }

  void _cloud(Canvas canvas, Offset origin, Color ink) {
    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    final paint = Paint()
      ..color = ink.withValues(alpha: eink ? 1 : .33)
      ..strokeWidth = .7
      ..style = PaintingStyle.stroke;
    for (var i = 0; i < 3; i++) {
      final d = i * 3.0;
      final cloud = Path()
        ..moveTo(d, 27 - d)
        ..cubicTo(-7 + d, 18, 8 + d, 21, 4 + d, 13)
        ..cubicTo(-3 + d, 1 + d, 12, -6 + d, 17, 2 + d)
        ..cubicTo(23, -7 + d, 33, 1 + d, 28, 6 + d)
        ..cubicTo(48, 7 + d, 39, 22 - d, 28, 21 - d)
        ..cubicTo(13, 20 - d, 27, 31, 48, 28)
        ..cubicTo(79, 23, 82, 37, 54, 36)
        ..cubicTo(35, 35, 42, 42, 70, 40);
      canvas.drawPath(cloud, paint);
    }
    canvas.restore();
  }

  void _plum(Canvas canvas, Color ink) {
    final twig = Paint()
      ..color = ink.withValues(alpha: eink ? 1 : .76)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.6;
    canvas.drawPath(
      Path()
        ..moveTo(361, 64)
        ..cubicTo(333, 49, 324, 26, 306, 24)
        ..cubicTo(280, 20, 266, 41, 243, 45)
        ..cubicTo(222, 50, 207, 47, 185, 60),
      twig,
    );
    twig.strokeWidth = .8;
    final branches = [
      [const Offset(341, 48), const Offset(315, 11), const Offset(282, 2)],
      [const Offset(327, 38), const Offset(299, 44), const Offset(277, 66)],
      [const Offset(301, 25), const Offset(282, 13), const Offset(258, 10)],
      [const Offset(278, 31), const Offset(260, 20), const Offset(247, 1)],
      [const Offset(255, 42), const Offset(231, 29), const Offset(219, 17)],
      [const Offset(240, 46), const Offset(226, 62), const Offset(207, 70)],
      [const Offset(312, 29), const Offset(327, 25), const Offset(339, 4)],
    ];
    for (final branch in branches) {
      canvas.drawPath(
        Path()
          ..moveTo(branch[0].dx, branch[0].dy)
          ..quadraticBezierTo(
            branch[1].dx,
            branch[1].dy,
            branch[2].dx,
            branch[2].dy,
          ),
        twig,
      );
      _flower(canvas, branch[2], ink, 2.5);
      _flower(canvas, Offset.lerp(branch[1], branch[2], .5)!, ink, 1.8);
    }
    for (final point in [
      const Offset(186, 60),
      const Offset(243, 45),
      const Offset(302, 24),
    ]) {
      _flower(canvas, point, ink, 2.8);
    }
  }

  void _flower(Canvas canvas, Offset center, Color ink, double radius) {
    final petal = Paint()
      ..color = ink.withValues(alpha: eink ? 1 : .57)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .6;
    for (var i = 0; i < 5; i++) {
      final angle = i * math.pi * 2 / 5;
      final offset = Offset(math.cos(angle), math.sin(angle)) * radius;
      canvas.drawOval(
        Rect.fromCircle(center: center + offset, radius: radius * .72),
        petal,
      );
    }
    canvas.drawCircle(center, radius * .34, Paint()..color = ink);
  }

  void _bamboo(Canvas canvas, Color ink) {
    final bamboo = eink ? Colors.black : const Color(0xff66706a);
    final stem = Paint()
      ..color = bamboo.withValues(alpha: eink ? 1 : .72)
      ..strokeWidth = .7
      ..style = PaintingStyle.stroke;
    for (final tip in [
      const Offset(8, 411),
      const Offset(50, 434),
      const Offset(74, 452),
    ]) {
      final origin = const Offset(29, 493);
      final delta = tip - origin;
      canvas.drawPath(
        Path()
          ..moveTo(origin.dx, origin.dy)
          ..quadraticBezierTo(origin.dx - 12, origin.dy - 22, tip.dx, tip.dy),
        stem,
      );
      for (var i = 1; i <= 4; i++) {
        final joint = origin + delta * (i / 5);
        final direction = i.isEven ? 1.0 : -1.0;
        _leaf(canvas, joint, Offset(direction * 18, -7), bamboo);
        _leaf(canvas, joint, Offset(direction * 12, -20), bamboo);
        _leaf(canvas, joint, Offset(-direction * 13, -10), ink);
      }
    }
  }

  void _leaf(Canvas canvas, Offset origin, Offset direction, Color color) {
    final tip = origin + direction;
    final middle = origin + direction * .5;
    final normal = Offset(-direction.dy, direction.dx) * .10;
    canvas.drawPath(
      Path()
        ..moveTo(origin.dx, origin.dy)
        ..quadraticBezierTo(
          middle.dx + normal.dx,
          middle.dy + normal.dy,
          tip.dx,
          tip.dy,
        )
        ..quadraticBezierTo(
          middle.dx - normal.dx * .5,
          middle.dy - normal.dy * .5,
          origin.dx,
          origin.dy,
        ),
      Paint()..color = color.withValues(alpha: eink ? 1 : .64),
    );
  }

  @override
  bool shouldRepaint(_PaperJacketPainter oldDelegate) =>
      oldDelegate.eink != eink;
}
