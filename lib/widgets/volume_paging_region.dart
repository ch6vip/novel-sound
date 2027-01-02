import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../services/volume_key.dart';
import '../services/volume_paging_preferences.dart';

/// The caller owns the controller and identifies the selected tab.
class VolumePagingRegion extends StatefulWidget {
  const VolumePagingRegion({
    super.key,
    required this.controller,
    this.enabled = true,
    this.obscuredExtent = 0,
    required this.child,
  });

  final ScrollController controller;
  final bool enabled;
  final double obscuredExtent;
  final Widget child;

  @override
  State<VolumePagingRegion> createState() => _VolumePagingRegionState();
}

class _VolumePagingRegionState extends State<VolumePagingRegion>
    with WidgetsBindingObserver {
  final _android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool _visible = false;
  bool _pending = false;
  VolumePagingPreferences? _bound;

  @override
  void initState() {
    super.initState();
    if (!_android) return;
    WidgetsBinding.instance.addObserver(this);
    VolumePagingPreferences.current.addListener(_sync);
    FocusManager.instance.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_android) return;
    final current = ModalRoute.isCurrentOf(context) ?? true;
    _visible = TickerMode.valuesOf(context).enabled && current;
    _afterLayout();
  }

  @override
  void didUpdateWidget(VolumePagingRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_android) _afterLayout();
  }

  void _afterLayout() {
    if (_pending ||
        (!VolumePagingPreferences.current.value.enabled && _bound == null)) {
      return;
    }
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (mounted) _sync();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _sync();

  ScrollPosition? get _target {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!widget.enabled ||
        !_visible ||
        !VolumePagingPreferences.current.value.enabled ||
        (state != null && state != AppLifecycleState.resumed)) {
      return null;
    }
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus?.findAncestorStateOfType<EditableTextState>() != null) {
      return null;
    }
    final positions = widget.controller.positions;
    if (positions.length != 1) return null;
    final p = positions.single;
    if (!p.hasContentDimensions ||
        !p.hasPixels ||
        p.axis != Axis.vertical ||
        p.viewportDimension <= widget.obscuredExtent ||
        p.maxScrollExtent <= p.minScrollExtent) {
      return null;
    }
    return p;
  }

  void _sync() {
    final prefs = _target == null
        ? null
        : VolumePagingPreferences.current.value;
    if (identical(_bound, prefs)) return;
    _bound = prefs;
    if (prefs == null) {
      unawaited(VolumeKeyService.instance.release(this));
    } else {
      unawaited(
        VolumeKeyService.instance.setEnabled(
          true,
          owner: this,
          onPage: _page,
          longPress: prefs.longPress,
          preferMedia: prefs.preferMedia,
          previousKeys: prefs.previousKeys,
          nextKeys: prefs.nextKeys,
        ),
      );
    }
  }

  void _page(int direction) {
    final p = _target;
    final prefs = _bound;
    if (p == null || prefs == null) return;
    final sign = prefs.reverse != (p.axisDirection == AxisDirection.up)
        ? -direction
        : direction;
    final distance =
        (p.viewportDimension - widget.obscuredExtent) * prefs.fraction;
    final offset = (p.pixels + sign * distance)
        .clamp(p.minScrollExtent, p.maxScrollExtent)
        .toDouble();
    // Discrete jumps avoid animation overlap on repeats and e-ink ghosting.
    if (offset != p.pixels) p.jumpTo(offset);
  }

  @override
  void dispose() {
    if (_android) {
      WidgetsBinding.instance.removeObserver(this);
      FocusManager.instance.removeListener(_sync);
      VolumePagingPreferences.current.removeListener(_sync);
      if (_bound != null) unawaited(VolumeKeyService.instance.release(this));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_android) return widget.child;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (_) {
        _sync();
        return false;
      },
      child: widget.child,
    );
  }
}
