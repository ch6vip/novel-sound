import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show OneSequenceGestureRecognizer;
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/foundation.dart' show Factory, mapEquals;
import 'package:flutter/services.dart'
    show
        AndroidViewController,
        MethodChannel,
        PlatformViewsService,
        StandardMessageCodec;
import 'package:material_ui/material_ui.dart';

import '../services/read_aloud_background.dart';

/// Imported themes are rendered on a remote Android SurfaceView. Keep the
/// packaged static image visible until a frame is ready, and also on failure.
class ReadAloudEffectSurface extends StatefulWidget {
  const ReadAloudEffectSurface({
    super.key,
    required this.package,
    required this.intensity,
  });
  final ReadAloudEffectPackage package;
  final int intensity;
  @override
  State<ReadAloudEffectSurface> createState() => _ReadAloudEffectSurfaceState();
}

class _ReadAloudEffectSurfaceState extends State<ReadAloudEffectSurface> {
  static const _type = 'fqapp/read_aloud_effect';
  MethodChannel? _channel;
  Timer? _startTimeout;
  bool _ready = false, _failed = false, _available = false;

  Map<String, Object> get _args => {
    'archivePath': widget.package.archivePath,
    'entryClass': widget.package.entryClass,
    'sha256': widget.package.sha256,
    'values': widget.package.values,
  };

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    if (!Platform.isAndroid || !widget.package.runApproved) return;
    try {
      final available = await const MethodChannel(
        _type,
      ).invokeMethod<bool>('available');
      if (mounted && available == true) setState(() => _available = true);
    } catch (_) {
      _fail();
    }
  }

  void _fail() {
    if (!mounted || _failed) return;
    _startTimeout?.cancel();
    _channel?.setMethodCallHandler(null);
    setState(() => _failed = true);
  }

  void _created(int id) {
    if (!mounted || _failed) return;
    final channel = _channel = MethodChannel('$_type/$id');
    _startTimeout = Timer(const Duration(seconds: 15), _fail);
    channel.setMethodCallHandler((call) async {
      if (!mounted || _channel != channel) return;
      if (call.method == 'error') _fail();
      if (call.method == 'ready') {
        _startTimeout?.cancel();
        setState(() => _ready = true);
      }
    });
    unawaited(_update());
  }

  Future<void> _update() async {
    try {
      await _channel?.invokeMethod<void>('update', _args);
    } catch (_) {
      _fail();
    }
  }

  @override
  void didUpdateWidget(ReadAloudEffectSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!mapEquals(oldWidget.package.values, widget.package.values) &&
        !_failed) {
      unawaited(_update());
    }
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    _startTimeout?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      Image.file(
        File(widget.package.fallbackPath),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const SizedBox.expand(),
      ),
      if (_available && !_failed && widget.package.runApproved)
        PlatformViewLink(
          viewType: _type,
          surfaceFactory: (context, controller) => AndroidViewSurface(
            controller: controller as AndroidViewController,
            gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
            hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          ),
          onCreatePlatformView: (params) {
            final controller =
                PlatformViewsService.initExpensiveAndroidView(
                    id: params.id,
                    viewType: _type,
                    layoutDirection: TextDirection.ltr,
                    creationParams: _args,
                    creationParamsCodec: const StandardMessageCodec(),
                  )
                  ..addOnPlatformViewCreatedListener(
                    params.onPlatformViewCreated,
                  )
                  ..addOnPlatformViewCreatedListener(_created);
            unawaited(
              controller.create().catchError((Object error) {
                _fail();
              }),
            );
            return controller;
          },
        ),
      if (!_ready && _available && !_failed)
        Image.file(
          File(widget.package.fallbackPath),
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => const SizedBox.expand(),
        ),
      if (_ready && widget.intensity < 100)
        ColoredBox(
          color: Colors.black.withValues(
            alpha: 1 - widget.intensity.clamp(0, 100) / 100,
          ),
        ),
    ],
  );
}
