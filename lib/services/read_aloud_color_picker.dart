import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ReadAloudColorPickerMode { grid, spectrum, rgb }

/// Opaque RGB editing used by NG's listening motion host. Draft input stays
/// separate from the last valid color, including when changing editor modes.
class ReadAloudColorPickerState extends ChangeNotifier {
  ReadAloudColorPickerState(int color) {
    setColor(color);
  }

  static const defaultColor = 0xffd13a27;
  int _color = defaultColor;
  HSVColor _hsv = const HSVColor.fromAHSV(1, 0, 0, 0);
  String hexInput = '';
  List<String> rgbInputs = const ['0', '0', '0'];
  ReadAloudColorPickerMode mode = ReadAloudColorPickerMode.grid;

  int get color => _color;
  double get hue => _hsv.hue;
  double get saturation => _hsv.saturation;
  double get value => _hsv.value;
  List<int> get channels => [
    (_color >> 16) & 255,
    (_color >> 8) & 255,
    _color & 255,
  ];
  bool get hexError => parseHex(hexInput) == null;
  List<bool> get rgbErrors =>
      rgbInputs.map((v) => _parseChannel(v) == null).toList();
  bool get isInputValid => !hexError && !rgbErrors.contains(true);

  static int opaque(int color) => (color & 0xffffff) | 0xff000000;

  static String formatHex(int color) =>
      '#${(color & 0xffffffff).toRadixString(16).padLeft(8, '0').toUpperCase()}';

  static int? parseHex(String text) {
    final value = text.trim().replaceFirst(RegExp(r'^#'), '');
    if (!RegExp(r'^(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$').hasMatch(value)) {
      return null;
    }
    return int.parse(value.length == 6 ? 'FF$value' : value, radix: 16);
  }

  static int? _parseChannel(String text) {
    if (!RegExp(r'^[0-9]{1,3}$').hasMatch(text)) return null;
    final result = int.parse(text);
    return result <= 255 ? result : null;
  }

  void _readHsv() {
    final next = HSVColor.fromColor(Color(_color));
    // Gray remembers hue and black remembers hue and saturation. This lets
    // dragging out of a corner restore the user's previous editing axis.
    _hsv = next.value == 0
        ? _hsv.withValue(0)
        : next.saturation == 0
        ? next.withHue(_hsv.hue)
        : next;
  }

  void _refreshInputs() {
    hexInput = formatHex(_color);
    rgbInputs = channels.map((v) => '$v').toList();
  }

  void setColor(int color) {
    _color = opaque(color);
    _readHsv();
    _refreshInputs();
    notifyListeners();
  }

  /// Returns true when leaving RGB discards an unfinished channel draft.
  bool setMode(ReadAloudColorPickerMode next) {
    final discarded = next != mode && rgbErrors.contains(true);
    if (discarded) rgbInputs = channels.map((v) => '$v').toList();
    mode = next;
    notifyListeners();
    return discarded;
  }

  void editHex(String text) {
    hexInput = text.trim().toUpperCase();
    final parsed = parseHex(hexInput);
    if (parsed != null) {
      _color = opaque(parsed);
      _readHsv();
      rgbInputs = channels.map((v) => '$v').toList();
      if (parsed != _color) hexInput = formatHex(_color);
    }
    notifyListeners();
  }

  void editRgb(int channel, String text) {
    RangeError.checkValidIndex(channel, rgbInputs);
    rgbInputs = [...rgbInputs]..[channel] = text;
    final values = rgbInputs.map(_parseChannel).toList();
    if (!values.contains(null)) {
      _color = 0xff000000 | (values[0]! << 16) | (values[1]! << 8) | values[2]!;
      _readHsv();
      hexInput = formatHex(_color);
    }
    notifyListeners();
  }

  void setRgb(int channel, int value) {
    RangeError.checkValidIndex(channel, rgbInputs);
    final shift = (2 - channel) * 8;
    setColor((_color & ~(255 << shift)) | (value.clamp(0, 255) << shift));
  }

  static double _finite(double value, double maximum) =>
      value.isFinite ? value.clamp(0, maximum).toDouble() : 0;

  void setHue(double hue) {
    _hsv = _hsv.withHue(_finite(hue, 360));
    _applyHsv();
  }

  void setSaturationValue(double saturation, double value) {
    _hsv = _hsv
        .withSaturation(_finite(saturation, 1))
        .withValue(_finite(value, 1));
    _applyHsv();
  }

  void _applyHsv() {
    _color = opaque(_hsv.toColor().toARGB32());
    _refreshInputs();
    notifyListeners();
  }

  /// Row-major 12 by 10 palette from NgColorPickerColors.gridColors.
  static final List<int> gridColors = List.unmodifiable([
    for (var i = 0; i < 12; i++)
      Color.fromARGB(
        255,
        (255 * (1 - i / 11)).round(),
        (255 * (1 - i / 11)).round(),
        (255 * (1 - i / 11)).round(),
      ).toARGB32(),
    for (final row in const [
      (1.0, .28),
      (1.0, .46),
      (1.0, .64),
      (1.0, .82),
      (1.0, 1.0),
      (.8, 1.0),
      (.6, 1.0),
      (.4, 1.0),
      (.2, 1.0),
    ])
      for (final hue in const [
        190.0,
        215.0,
        250.0,
        275.0,
        310.0,
        350.0,
        15.0,
        35.0,
        50.0,
        65.0,
        90.0,
        120.0,
      ])
        HSVColor.fromAHSV(1, hue, row.$1, row.$2).toColor().toARGB32(),
  ]);
}

enum ReadAloudSavedColorResult { added, alreadySaved, full }

/// Ordered favorites, shared by picker sessions and persisted only after a
/// successful write. NG keeps seven colors and never evicts an existing one.
class ReadAloudSavedColorsStore {
  ReadAloudSavedColorsStore({Future<SharedPreferences> Function()? preferences})
    : _preferences = preferences ?? SharedPreferences.getInstance;

  static final instance = ReadAloudSavedColorsStore();
  static const preferenceKey = 'read_aloud_saved_colors_v1';
  static const limit = 7;
  final Future<SharedPreferences> Function() _preferences;
  List<int> _colors = const [];
  Future<void>? _loading;
  Future<void> _writes = Future<void>.value();

  List<int> get colors => _colors;

  Future<void> load() => _loading ??= _load().catchError((Object error) {
    _loading = null;
    throw error;
  });

  Future<void> _load() async {
    final values =
        (await _preferences()).getStringList(preferenceKey) ?? const [];
    _colors = List.unmodifiable(
      values
          .map(ReadAloudColorPickerState.parseHex)
          .whereType<int>()
          .map(ReadAloudColorPickerState.opaque)
          .toSet()
          .take(limit),
    );
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final pending = _writes.then((_) => action());
    _writes = pending.then<void>((_) {}, onError: (Object _) {});
    return pending;
  }

  Future<void> _persist(List<int> values) async {
    final preferences = await _preferences();
    bool saved;
    try {
      saved = await preferences.setStringList(
        preferenceKey,
        values.map(ReadAloudColorPickerState.formatHex).toList(),
      );
    } catch (_) {
      await preferences.reload();
      rethrow;
    }
    if (!saved) {
      // SharedPreferences updates its cache before the platform acknowledges
      // a write. Reloading prevents a failed favorite appearing after reopen.
      await preferences.reload();
      throw StateError('保存颜色失败');
    }
    _colors = List.unmodifiable(values);
  }

  Future<ReadAloudSavedColorResult> add(int color) => _enqueue(() async {
    await load();
    color = ReadAloudColorPickerState.opaque(color);
    if (_colors.contains(color)) return ReadAloudSavedColorResult.alreadySaved;
    if (_colors.length >= limit) return ReadAloudSavedColorResult.full;
    await _persist([..._colors, color]);
    return ReadAloudSavedColorResult.added;
  });

  Future<void> remove(int color) => _enqueue(() async {
    await load();
    if (_colors.contains(color)) {
      await _persist(_colors.where((v) => v != color).toList());
    }
  });
}
