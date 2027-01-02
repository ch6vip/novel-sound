import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'platform_channel.dart';
import 'system_theme_font.dart';
import 'theme_package.dart';

enum ComponentMaterial {
  liquid('液态玻璃'),
  frosted('磨砂玻璃'),
  solid('纯色');

  const ComponentMaterial(this.label);
  final String label;
}

/// Device settings are independent of the active package. A theme can still
/// supply a bundled typeface when the user has not chosen a local override.
class AppearancePreferences extends ChangeNotifier {
  static final instance = AppearancePreferences();
  static const _scrollKey = 'appearance_eink_scroll';
  static const _positionKey = 'appearance_eink_scroll_position';
  bool _einkScroll = false;
  bool get einkScroll => _einkScroll;
  bool _left = false;
  bool get einkScrollLeft => _left;
  double _y = .52;
  double get einkScrollY => _y;

  Future<void> setEinkScroll(bool enabled) => _write(
    (sp) => sp.setBool(_scrollKey, enabled),
    () => _einkScroll = enabled,
  );

  Future<void> setEinkScrollPosition(bool left, double y) => _write(
    (sp) =>
        sp.setStringList(_positionKey, [left ? 'left' : 'right', y.toString()]),
    () {
      _left = left;
      _y = y;
    },
  );

  static const _fontKey = 'appearance_font';
  static const _scaleKey = 'appearance_scale';
  static const _predictiveBackKey = 'appearance_predictive_back';
  static const _systemColorKey = 'appearance_system_color';
  static const _seedKey = 'appearance_expressive_seed';
  Color? _seed;
  Color? get expressiveSeed => _seed;
  bool get hasSystemColor => useSystemColor && systemAccent != null;

  Future<void> setExpressiveSeed(Color? color) {
    final rgb = color == null ? null : color.toARGB32() & 0xffffff;
    return _write(
      (sp) => rgb == null ? sp.remove(_seedKey) : sp.setInt(_seedKey, rgb),
      () => _seed = rgb == null ? null : Color(0xff000000 | rgb),
    );
  }

  static const _channel = AppMethodChannel('fqapp/appearance');
  bool _predictiveBack = true;
  bool get predictiveBack => _predictiveBack;
  bool get supportsPredictiveBackSetting =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<void> setPredictiveBack(bool value) => _write(
    (sp) => sp.setBool(_predictiveBackKey, value),
    () => _predictiveBack = value,
  );

  bool _useSystemColor = true;
  Color? _systemAccent;
  bool get useSystemColor => _useSystemColor;
  Color? get systemAccent => _systemAccent;

  Future<void> refreshSystemAccent() async {
    if (defaultTargetPlatform != TargetPlatform.android || kIsWeb) return;
    try {
      final value = await _channel.invokeMethod<int>('systemAccent');
      final next = value == null ? null : Color(value);
      if (next == _systemAccent) return;
      _systemAccent = next;
      notifyListeners();
    } on MissingPluginException {
      // Tests and hosts without Android system colors use the brand palette.
    } on PlatformException {
      // Keep the last usable color if Android cannot resolve the resource.
    }
  }

  Future<void> setUseSystemColor(bool value) => _write(
    (sp) => sp.setBool(_systemColorKey, value),
    () => _useSystemColor = value,
  );

  static const _materialKey = 'appearance_material';
  static const fonts = {
    'theme': '跟随主题',
    'system': '系统默认字体',
    'serif': '系统衬线',
    'Home Serif': '内置宋体',
    'monospace': '等宽字体',
  };
  static const scales = [90, 95, 100, 105, 110, 115, 120];
  String _font = 'theme';
  String? _systemFamily;
  bool _fontLoading = false;
  bool _fontFailed = false;
  bool get systemFontUnavailable => _font == 'system' && _fontFailed;
  static Map<String, String> get fontOptions =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android
      ? {...fonts, 'system': '跟随手机主题字体'}
      : fonts;

  void _requestSystemFont() {
    if (_fontLoading ||
        _systemFamily != null ||
        _font != 'system' ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    _fontLoading = true;
    _fontFailed = false;
    // Avoid native I/O before the first frame, even on a cold start.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(
        SystemThemeFont.load().then((family) {
          _fontLoading = false;
          _fontFailed = family == null;
          _systemFamily = family;
          if (hasListeners && _font == 'system') notifyListeners();
        }),
      );
    });
  }

  int _scale = 100;
  ComponentMaterial _material = ComponentMaterial.liquid;
  String get font => _font;
  int get scale => _scale;
  ComponentMaterial get material => _material;

  void load(SharedPreferences prefs) {
    _einkScroll = prefs.get(_scrollKey) == true;
    final position = prefs.get(_positionKey);
    _left = false;
    _y = .52;
    if (position is List && position.length == 2) {
      final y = double.tryParse(position.last.toString());
      if (y != null && y >= 0 && y <= 1) {
        _left = position.first == 'left';
        _y = y;
      }
    }
    _predictiveBack = prefs.get(_predictiveBackKey) != false;
    _useSystemColor = prefs.get(_systemColorKey) != false;
    final rgb = prefs.get(_seedKey);
    _seed = rgb is int && rgb >= 0 && rgb <= 0xffffff
        ? Color(0xff000000 | rgb)
        : null;
    final font = prefs.get(_fontKey);
    final scale = prefs.get(_scaleKey);
    _font = font is String && fonts.containsKey(font) ? font : 'theme';
    _requestSystemFont();
    _scale = scale is int && scales.contains(scale) ? scale : 100;
    _material = ComponentMaterial.values.firstWhere(
      (v) => v.name == prefs.get(_materialKey),
      orElse: () => ComponentMaterial.liquid,
    );
    notifyListeners();
  }

  Future<void> _write(
    Future<bool> Function(SharedPreferences) write,
    VoidCallback apply,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await write(prefs)) {
      throw StateError('Appearance preference not saved');
    }
    apply();
    notifyListeners();
  }

  Future<void> setFont(String value) {
    if (!fonts.containsKey(value)) throw ArgumentError.value(value);
    return _write((sp) => sp.setString(_fontKey, value), () {
      _font = value;
      _requestSystemFont();
    });
  }

  Future<void> setScale(int value) {
    if (!scales.contains(value)) throw ArgumentError.value(value);
    return _write((sp) => sp.setInt(_scaleKey, value), () => _scale = value);
  }

  Future<void> setMaterial(ComponentMaterial value) => _write(
    (sp) => sp.setString(_materialKey, value.name),
    () => _material = value,
  );

  ThemeData applyFont(ThemeData theme) {
    if (font == 'theme') return theme;
    final family = font == 'system' ? (_systemFamily ?? 'Roboto') : font;
    return InterfaceFont(family).apply(theme);
  }

  TextScaler textScaler(TextScaler system) =>
      scale == 100 ? system : _InterfaceScaler(system, scale / 100);
}

/// Carries a device override across pages that rebuild their own ThemeData.
class InterfaceFont extends ThemeExtension<InterfaceFont> {
  const InterfaceFont(this.family);
  final String family;

  ThemeData apply(ThemeData theme) {
    final result = ThemeTypographySpec(fontFamily: family).apply(theme);
    return result.copyWith(extensions: [...result.extensions.values, this]);
  }

  @override
  InterfaceFont copyWith({String? family}) =>
      InterfaceFont(family ?? this.family);

  @override
  InterfaceFont lerp(InterfaceFont? other, double t) =>
      other == null || t < .5 ? this : other;
}

class _InterfaceScaler extends TextScaler {
  const _InterfaceScaler(this.system, this.factor);
  final TextScaler system;
  final double factor;
  @override
  double scale(double fontSize) => system.scale(fontSize) * factor;
  @override
  double get textScaleFactor => scale(14) / 14;
  @override
  bool operator ==(Object other) =>
      other is _InterfaceScaler &&
      other.system == system &&
      other.factor == factor;
  @override
  int get hashCode => Object.hash(system, factor);
}
