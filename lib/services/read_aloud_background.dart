import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as image_codec;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ReadAloudBackgroundKind { softLight, coverFill, motion }

enum ReadAloudMotionEffect {
  flame,
  fluid,
  cats,
  sakura,
  rainNight,
  package;

  bool get isScene => this == cats || this == sakura || this == rainNight;
}

enum ReadAloudFireStyle { godfire, inferno, rift }

enum ReadAloudFluidStyle { smoke, water, edge }

enum ReadAloudColorMode { original, cover, custom }

T _enum<T extends Enum>(List<T> values, Object? value, T fallback) =>
    values.where((v) => v.name == value).firstOrNull ?? fallback;

int _percent(Object? value, int fallback) =>
    value is num && value.isFinite ? value.round().clamp(0, 100) : fallback;

@immutable
class ReadAloudBackgroundSettings {
  const ReadAloudBackgroundSettings({
    this.kind = ReadAloudBackgroundKind.softLight,
    this.effect = ReadAloudMotionEffect.flame,
    this.fireStyle = ReadAloudFireStyle.godfire,
    this.fluidStyle = ReadAloudFluidStyle.smoke,
    this.colorMode = ReadAloudColorMode.cover,
    this.customColor = 0xffd13a27,
    this.flameIntensity = 40,
    this.fluidIntensity = 100,
    this.catsIntensity = 100,
    this.sakuraIntensity = 100,
    this.rainNightIntensity = 100,
    this.packageId,
    this.packageIntensities = const {},
  });

  final ReadAloudBackgroundKind kind;
  final ReadAloudMotionEffect effect;
  final ReadAloudFireStyle fireStyle;
  final ReadAloudFluidStyle fluidStyle;
  final ReadAloudColorMode colorMode;
  final int customColor, flameIntensity, fluidIntensity;
  final int catsIntensity, sakuraIntensity, rainNightIntensity;
  final String? packageId;
  final Map<String, int> packageIntensities;

  int get intensity => switch (effect) {
    ReadAloudMotionEffect.flame => flameIntensity.clamp(0, 100),
    ReadAloudMotionEffect.fluid => fluidIntensity.clamp(0, 100),
    ReadAloudMotionEffect.cats => catsIntensity.clamp(0, 100),
    ReadAloudMotionEffect.sakura => sakuraIntensity.clamp(0, 100),
    ReadAloudMotionEffect.rainNight => rainNightIntensity.clamp(0, 100),
    ReadAloudMotionEffect.package =>
      (packageIntensities[packageId] ?? 100).clamp(0, 100),
  };

  ReadAloudBackgroundSettings copyWith({
    ReadAloudBackgroundKind? kind,
    ReadAloudMotionEffect? effect,
    ReadAloudFireStyle? fireStyle,
    ReadAloudFluidStyle? fluidStyle,
    ReadAloudColorMode? colorMode,
    int? customColor,
    int? intensity,
    Map<String, int>? packageIntensities,
    String? packageId,
    bool clearPackage = false,
  }) {
    final selectedEffect = effect ?? this.effect;
    final selectedId = clearPackage ? null : packageId ?? this.packageId;
    final safeIntensity = intensity?.clamp(0, 100);
    return ReadAloudBackgroundSettings(
      kind: kind ?? this.kind,
      effect: selectedEffect,
      fireStyle: fireStyle ?? this.fireStyle,
      fluidStyle: fluidStyle ?? this.fluidStyle,
      colorMode: colorMode ?? this.colorMode,
      customColor: customColor ?? this.customColor,
      flameIntensity:
          safeIntensity != null && selectedEffect == ReadAloudMotionEffect.flame
          ? safeIntensity
          : flameIntensity,
      fluidIntensity:
          safeIntensity != null && selectedEffect == ReadAloudMotionEffect.fluid
          ? safeIntensity
          : fluidIntensity,
      catsIntensity:
          safeIntensity != null && selectedEffect == ReadAloudMotionEffect.cats
          ? safeIntensity
          : catsIntensity,
      sakuraIntensity:
          safeIntensity != null &&
              selectedEffect == ReadAloudMotionEffect.sakura
          ? safeIntensity
          : sakuraIntensity,
      rainNightIntensity:
          safeIntensity != null &&
              selectedEffect == ReadAloudMotionEffect.rainNight
          ? safeIntensity
          : rainNightIntensity,
      packageId: selectedId,
      packageIntensities: Map.unmodifiable({
        ...this.packageIntensities,
        if (packageIntensities != null)
          for (final entry in packageIntensities.entries)
            entry.key: entry.value.clamp(0, 100),
        if (selectedEffect == ReadAloudMotionEffect.package &&
            selectedId != null &&
            safeIntensity != null)
          selectedId: safeIntensity,
      }),
    );
  }

  factory ReadAloudBackgroundSettings.fromJson(Map raw) {
    final colors = raw['customColor'];
    return ReadAloudBackgroundSettings(
      kind: _enum(
        ReadAloudBackgroundKind.values,
        raw['kind'],
        ReadAloudBackgroundKind.softLight,
      ),
      effect: _enum(
        ReadAloudMotionEffect.values,
        raw['effect'],
        ReadAloudMotionEffect.flame,
      ),
      fireStyle: _enum(
        ReadAloudFireStyle.values,
        raw['fireStyle'],
        ReadAloudFireStyle.godfire,
      ),
      fluidStyle: _enum(
        ReadAloudFluidStyle.values,
        raw['fluidStyle'],
        ReadAloudFluidStyle.smoke,
      ),
      colorMode: _enum(
        ReadAloudColorMode.values,
        raw['colorMode'],
        ReadAloudColorMode.cover,
      ),
      customColor: colors is int
          ? (colors & 0x00ffffff) | 0xff000000
          : 0xffd13a27,
      flameIntensity: _percent(raw['flameIntensity'], 40),
      fluidIntensity: _percent(raw['fluidIntensity'], 100),
      catsIntensity: _percent(raw['catsIntensity'], 100),
      sakuraIntensity: _percent(raw['sakuraIntensity'], 100),
      rainNightIntensity: _percent(raw['rainNightIntensity'], 100),
      packageId: raw['packageId'] is String ? raw['packageId'] as String : null,
      packageIntensities: Map.unmodifiable({
        if (raw['packageIntensities'] is Map)
          for (final entry in (raw['packageIntensities'] as Map).entries)
            if (entry.key is String)
              entry.key as String: _percent(entry.value, 100),
      }),
    );
  }

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'effect': effect.name,
    'fireStyle': fireStyle.name,
    'fluidStyle': fluidStyle.name,
    'colorMode': colorMode.name,
    'customColor': customColor,
    'flameIntensity': flameIntensity,
    'fluidIntensity': fluidIntensity,
    'catsIntensity': catsIntensity,
    'sakuraIntensity': sakuraIntensity,
    'rainNightIntensity': rainNightIntensity,
    'packageId': packageId,
    'packageIntensities': packageIntensities,
  };
}

/// The four editable value types in the upstream effect-theme-api descriptor.
@immutable
class ReadAloudEffectParameter {
  const ReadAloudEffectParameter._({
    required this.key,
    required this.label,
    required this.type,
    required this.defaultValue,
    required this.options,
    this.minimum,
    this.maximum,
    this.step,
  });

  final String key, label, type, defaultValue;
  final double? minimum, maximum, step;
  final List<({String value, String label})> options;

  factory ReadAloudEffectParameter.fromJson(Map raw) {
    final key = raw['key'];
    final label = raw['label'];
    final type = raw['type'];
    final defaultValue = raw['defaultValue'];
    if (key is! String ||
        !RegExp(r'^[a-zA-Z][a-zA-Z0-9_.-]{0,63}$').hasMatch(key) ||
        label is! String ||
        label.isEmpty ||
        label.length > 80 ||
        type is! String ||
        !const {'range', 'choice', 'boolean', 'color'}.contains(type) ||
        defaultValue is! String) {
      throw const FormatException('特效包参数名称、类型或默认值无效');
    }
    double? finite(String field) {
      final value = raw[field];
      return value is num && value.isFinite ? value.toDouble() : null;
    }

    final minimum = finite('min'),
        maximum = finite('max'),
        step = finite('step');
    if (type == 'range' &&
        (minimum == null ||
            maximum == null ||
            minimum > maximum ||
            !(maximum - minimum).isFinite ||
            raw['step'] != null && (step == null || step <= 0))) {
      throw const FormatException('特效包参数范围无效');
    }
    final rawOptions = raw['options'] ?? const [];
    if (rawOptions is! List || rawOptions.length > 32) {
      throw const FormatException('特效包选项无效');
    }
    final options = <({String value, String label})>[];
    final seen = <String>{};
    for (final option in rawOptions) {
      if (option is! Map ||
          option['value'] is! String ||
          option['label'] is! String) {
        throw const FormatException('特效包选项无效');
      }
      final value = option['value'] as String,
          label = option['label'] as String;
      if (value.isEmpty ||
          value.length > 80 ||
          label.isEmpty ||
          label.length > 80 ||
          !seen.add(value)) {
        throw const FormatException('特效包选项重复或无效');
      }
      options.add((value: value, label: label));
    }
    final result = ReadAloudEffectParameter._(
      key: key,
      label: label,
      type: type,
      defaultValue: defaultValue,
      minimum: minimum,
      maximum: maximum,
      step: step,
      options: List.unmodifiable(options),
    );
    if (!result.accepts(defaultValue)) throw const FormatException('特效包默认参数无效');
    return result;
  }

  bool accepts(String value) {
    if (value.length > 256) return false;
    final number = double.tryParse(value);
    return switch (type) {
      'range' =>
        number != null &&
            number.isFinite &&
            number >= minimum! &&
            number <= maximum!,
      'choice' => options.any((option) => option.value == value),
      'color' => RegExp(
        r'^#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$',
      ).hasMatch(value),
      'boolean' => value == 'true' || value == 'false',
      _ => false,
    };
  }

  String snap(double value) {
    if (type != 'range' || !value.isFinite) return defaultValue;
    final min = minimum!, max = maximum!;
    var number = value.clamp(min, max).toDouble();
    if (step case final increment?) {
      final count = (number - min) / increment;
      if (count.isFinite) {
        number = (min + count.roundToDouble() * increment)
            .clamp(min, max)
            .toDouble();
      }
    }
    // Round floating-point noise without losing the schema's supported range.
    final formatted = double.parse(number.toStringAsPrecision(12));
    number = formatted.clamp(min, max).toDouble();
    return number == number.roundToDouble()
        ? number.toStringAsFixed(0)
        : number.toString();
  }
}

List<ReadAloudEffectParameter> _effectParameters(
  List<Map<String, dynamic>> schema,
) {
  if (schema.length > 32) throw const FormatException('特效包参数过多');
  final result = schema.map(ReadAloudEffectParameter.fromJson).toList();
  if (result.map((parameter) => parameter.key).toSet().length !=
      result.length) {
    throw const FormatException('特效包参数重复');
  }
  return List.unmodifiable(result);
}

List<Map<String, dynamic>> _effectSchema(Object? value) {
  if (value == null) return const [];
  if (value is! List ||
      value.length > 32 ||
      value.any(
        (item) => item is! Map || item.keys.any((key) => key is! String),
      )) {
    throw const FormatException('特效包参数格式无效');
  }
  final schema = List<Map<String, dynamic>>.unmodifiable([
    for (final item in value) Map<String, dynamic>.unmodifiable(item as Map),
  ]);
  _effectParameters(schema);
  return schema;
}

({String mode, int? lightSeed, int? darkSeed}) _effectPlayerPalette(
  Object? mode,
  Object? colors,
) {
  if (mode != null && mode != 'cover' && mode != 'theme') {
    throw const FormatException('特效包播放器配色无效');
  }
  if (colors != null && colors is! Map) {
    throw const FormatException('特效包主题颜色无效');
  }
  int? seed(Object? value) {
    if (value == null) return null;
    if (value is! int || value < -0x80000000 || value > 0xffffffff) {
      throw const FormatException('特效包主题种子颜色无效');
    }
    return (value & 0x00ffffff) | 0xff000000;
  }

  final values = colors as Map?;
  final light = seed(values?['lightSeed']);
  final dark = seed(values?['darkSeed']);
  if (mode == 'theme' && (light == null || dark == null)) {
    throw const FormatException('特效包主题配色缺少浅色或深色种子');
  }
  return (mode: mode as String? ?? 'cover', lightSeed: light, darkSeed: dark);
}

/// Import and parameter editing only inspect data. Execution needs consent for
/// this exact ZIP digest and the native isolated renderer's separate approval.
@immutable
class ReadAloudEffectPackage {
  const ReadAloudEffectPackage({
    required this.id,
    required this.name,
    required this.archivePath,
    required this.sha256,
    required this.entryClass,
    required this.previewPath,
    required this.fallbackPath,
    this.author = '',
    this.versionName = '',
    this.parameterSchema = const [],
    this.playerPalette = 'cover',
    this.lightSeed,
    this.darkSeed,
    this._values = const {},
    this.approvedSha256,
  });

  final String id,
      name,
      archivePath,
      sha256,
      entryClass,
      previewPath,
      fallbackPath;
  final String author, versionName;
  final List<Map<String, dynamic>> parameterSchema;
  final String playerPalette;
  final int? lightSeed, darkSeed;
  final Map<String, String> _values;
  final String? approvedSha256;

  List<ReadAloudEffectParameter> get parameters =>
      _effectParameters(parameterSchema);
  Map<String, String> get defaultValues => Map.unmodifiable({
    for (final parameter in parameters) parameter.key: parameter.defaultValue,
  });
  Map<String, String> get values => Map.unmodifiable({
    for (final parameter in parameters)
      parameter.key:
          _values[parameter.key] != null &&
              parameter.accepts(_values[parameter.key]!)
          ? _values[parameter.key]!
          : parameter.defaultValue,
  });
  bool get runApproved =>
      approvedSha256 == sha256 && RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256);

  int? playerSeed({required bool dark}) =>
      playerPalette == 'theme' ? (dark ? darkSeed : lightSeed) : null;

  ReadAloudEffectPackage copyWith({
    Map<String, String>? values,
    String? approvedSha256,
    bool clearApproval = false,
  }) => ReadAloudEffectPackage(
    id: id,
    name: name,
    archivePath: archivePath,
    sha256: sha256,
    entryClass: entryClass,
    previewPath: previewPath,
    fallbackPath: fallbackPath,
    author: author,
    versionName: versionName,
    parameterSchema: parameterSchema,
    playerPalette: playerPalette,
    lightSeed: lightSeed,
    darkSeed: darkSeed,
    values: values ?? _values,
    approvedSha256: clearApproval
        ? null
        : approvedSha256 ?? this.approvedSha256,
  );

  static const runtimeStatus = '默认显示静态备用图，尚未启用外部代码；仅支持 Android API 30+ 隔离渲染';

  factory ReadAloudEffectPackage.fromJson(Map raw) {
    final palette = _effectPlayerPalette(raw['playerPalette'], raw['colors']);
    return ReadAloudEffectPackage(
      id: raw['id'] as String,
      name: raw['name'] as String,
      archivePath: raw['archivePath'] as String,
      sha256: raw['sha256'] as String,
      entryClass: raw['entryClass'] as String,
      previewPath: raw['previewPath'] as String,
      fallbackPath: raw['fallbackPath'] as String,
      author: raw['author'] as String? ?? '',
      versionName: raw['versionName'] as String? ?? '',
      parameterSchema: _effectSchema(raw['parameterSchema']),
      playerPalette: palette.mode,
      lightSeed: palette.lightSeed,
      darkSeed: palette.darkSeed,
      values: Map<String, String>.from(raw['values'] as Map? ?? const {}),
      approvedSha256: raw['approvedSha256'] is String
          ? raw['approvedSha256'] as String
          : null,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'archivePath': archivePath,
    'sha256': sha256,
    'entryClass': entryClass,
    'previewPath': previewPath,
    'fallbackPath': fallbackPath,
    'author': author,
    'versionName': versionName,
    'parameterSchema': parameterSchema,
    'playerPalette': playerPalette,
    if (lightSeed != null || darkSeed != null)
      'colors': {'lightSeed': lightSeed, 'darkSeed': darkSeed},
    'values': values,
    'approvedSha256': runApproved ? sha256 : null,
  };
}

class ReadAloudBackgroundStore extends ChangeNotifier {
  ReadAloudBackgroundStore({
    Future<SharedPreferences> Function()? preferences,
    Future<Directory> Function()? directory,
    Future<bool> Function()? runtimeAvailable,
    Future<void> Function(ReadAloudEffectPackage, bool)? runtimeApproval,
  }) : _preferences = preferences ?? SharedPreferences.getInstance,
       _directory = directory ?? getApplicationSupportDirectory,
       _runtimeAvailable = runtimeAvailable ?? _nativeRuntimeAvailable,
       _runtimeApproval = runtimeApproval ?? _nativeRuntimeApproval;

  static final instance = ReadAloudBackgroundStore();
  static const preferenceKey = 'read_aloud_background_v1';
  final Future<SharedPreferences> Function() _preferences;
  final Future<Directory> Function() _directory;
  final Future<bool> Function() _runtimeAvailable;
  final Future<void> Function(ReadAloudEffectPackage, bool) _runtimeApproval;
  static const _effectChannel = MethodChannel('fqapp/read_aloud_effect');
  Future<void>? _loading;
  Future<void> _writes = Future<void>.value();
  ReadAloudBackgroundSettings _value = const ReadAloudBackgroundSettings();
  ReadAloudBackgroundSettings _committed = const ReadAloudBackgroundSettings();
  List<ReadAloudEffectPackage> _packages = const [];
  final _packagePreviews = <String, Map<String, String>>{};
  String? loadWarning;

  ReadAloudBackgroundSettings get value => _value;
  List<ReadAloudEffectPackage> get packages => _packagePreviews.isEmpty
      ? _packages
      : List.unmodifiable([
          for (final package in _packages)
            _packagePreviews.containsKey(_packageKey(package))
                ? package.copyWith(
                    values: _packagePreviews[_packageKey(package)]!,
                  )
                : package,
        ]);
  ReadAloudEffectPackage? get selectedPackage =>
      packages.where((p) => p.id == _value.packageId).firstOrNull;

  /// Matches NG's palette source selection independently of execution consent.
  int? playerSeed({
    required bool dark,
    bool eink = false,
    ReadAloudBackgroundSettings? settings,
  }) {
    final selected = settings ?? _value;
    if (eink ||
        selected.kind != ReadAloudBackgroundKind.motion ||
        selected.effect != ReadAloudMotionEffect.package) {
      return null;
    }
    return packages
        .where((package) => package.id == selected.packageId)
        .firstOrNull
        ?.playerSeed(dark: dark);
  }

  static String _packageKey(ReadAloudEffectPackage package) =>
      jsonEncode([package.id, package.sha256]);

  static Future<bool> _nativeRuntimeAvailable() async {
    try {
      return await _effectChannel.invokeMethod<bool>('available') == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> _nativeRuntimeApproval(
    ReadAloudEffectPackage package,
    bool approved,
  ) async {
    try {
      final accepted = await _effectChannel.invokeMethod<bool>('setApproved', {
        'archivePath': package.archivePath,
        'sha256': package.sha256,
        'approved': approved,
      });
      if (accepted != true) throw StateError('设备未能保存特效运行授权');
    } on MissingPluginException {
      if (approved) rethrow;
    }
  }

  Future<bool> effectRuntimeAvailable() => _runtimeAvailable();

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final saved = (await _preferences()).getString(preferenceKey);
      if (saved == null) return;
      final raw = jsonDecode(saved);
      if (raw is! Map || raw['version'] != 1 || raw['settings'] is! Map) {
        throw const FormatException('背景设置格式不兼容');
      }
      _committed = ReadAloudBackgroundSettings.fromJson(raw['settings'] as Map);
      _packages = List.unmodifiable([
        for (final item in raw['packages'] as List? ?? const [])
          if (item is Map) ReadAloudEffectPackage.fromJson(item),
      ]);
      for (final package in _packages) {
        package.parameters;
      }
      if (_committed.effect == ReadAloudMotionEffect.package &&
          !_packages.any((p) => p.id == _committed.packageId)) {
        _committed = _committed.copyWith(
          effect: ReadAloudMotionEffect.flame,
          clearPackage: true,
        );
      }
      _value = _committed;
    } catch (_) {
      loadWarning = '背景设置读取失败，已使用柔光背景。';
    } finally {
      notifyListeners();
    }
  }

  void preview(ReadAloudBackgroundSettings next) {
    _value = next;
    notifyListeners();
  }

  void discardPreview() => preview(_committed);

  ReadAloudEffectPackage _requirePackage(ReadAloudEffectPackage expected) {
    final current = _packages
        .where((package) => package.id == expected.id)
        .firstOrNull;
    if (current == null ||
        current.sha256 != expected.sha256 ||
        current.archivePath != expected.archivePath) {
      throw StateError('特效包已替换或删除，请重新打开设置');
    }
    return current;
  }

  Map<String, String> _validatedValues(
    ReadAloudEffectPackage package,
    Map<String, String> values,
  ) {
    final parameters = {
      for (final parameter in package.parameters) parameter.key: parameter,
    };
    if (values.entries.any(
      (entry) => parameters[entry.key]?.accepts(entry.value) != true,
    )) {
      throw const FormatException('特效参数超出此包声明的范围');
    }
    return Map.unmodifiable({...package.defaultValues, ...values});
  }

  /// Publishes a complete data snapshot. This never grants execution consent.
  void previewPackageValues(
    ReadAloudEffectPackage expected,
    Map<String, String> values,
  ) {
    final current = _requirePackage(expected);
    _packagePreviews[_packageKey(current)] = _validatedValues(current, values);
    notifyListeners();
  }

  void discardPackagePreview(
    ReadAloudEffectPackage package, {
    Map<String, String>? expectedValues,
  }) {
    final key = _packageKey(package);
    if (expectedValues != null &&
        !mapEquals(_packagePreviews[key], expectedValues)) {
      return;
    }
    if (_packagePreviews.remove(key) != null) notifyListeners();
  }

  Future<void> savePackageValues(
    ReadAloudEffectPackage expected,
    Map<String, String> values, {
    int? intensity,
  }) => _enqueue(() async {
    await load();
    final current = _requirePackage(expected);
    final updated = current.copyWith(values: _validatedValues(current, values));
    final next = List<ReadAloudEffectPackage>.unmodifiable([
      for (final package in _packages)
        package.id == current.id ? updated : package,
    ]);
    final settings = intensity == null
        ? _committed
        : _committed.copyWith(packageIntensities: {current.id: intensity});
    await _persist(settings, next);
    _packages = next;
    _committed = _value = settings;
    _packagePreviews.remove(_packageKey(current));
    notifyListeners();
  });

  Future<void> _verifyArchive(ReadAloudEffectPackage package) async {
    final owned = path.normalize(
      path.absolute(path.join((await _directory()).path, 'read-aloud-effects')),
    );
    final archivePath = path.normalize(path.absolute(package.archivePath));
    if (!path.isWithin(owned, archivePath)) throw StateError('特效包不在应用私有目录中');
    final file = File(archivePath);
    if (!await file.exists() ||
        await file.length() > 64 * 1024 * 1024 ||
        (await sha256.bind(file.openRead()).first).toString() !=
            package.sha256) {
      throw StateError('特效包文件已变化，请重新导入并确认');
    }
  }

  Future<void> setPackageRunApproved(
    ReadAloudEffectPackage expected, {
    required bool approved,
  }) => _enqueue(() async {
    await load();
    final current = _requirePackage(expected);
    if (!approved) {
      await _revokeApproval(current);
      return;
    }
    if (current.runApproved) return;
    if (!await effectRuntimeAvailable()) {
      throw StateError('仅支持 Android API 30+ 隔离渲染，当前显示静态备用图');
    }
    await _verifyArchive(current);
    final approvedPackage = current.copyWith(approvedSha256: current.sha256);
    final next = List<ReadAloudEffectPackage>.unmodifiable([
      for (final package in _packages)
        package.id == current.id ? approvedPackage : package,
    ]);
    try {
      await _runtimeApproval(current, true);
      await _persist(_committed, next);
    } catch (_) {
      // Revoke a native approval if local persistence failed after consent.
      try {
        await _runtimeApproval(current, false);
      } catch (_) {}
      rethrow;
    }
    _packages = next;
    notifyListeners();
  });

  Future<void> _revokeApproval(ReadAloudEffectPackage current) async {
    final revoked = current.copyWith(clearApproval: true);
    final next = List<ReadAloudEffectPackage>.unmodifiable([
      for (final package in _packages)
        package.id == current.id ? revoked : package,
    ]);
    // Stop live rendering before waiting for native or storage operations.
    _packages = next;
    notifyListeners();
    Object? failure;
    try {
      await _runtimeApproval(current, false);
    } catch (error) {
      failure = error;
    }
    await _persist(_committed, next);
    if (failure != null) throw StateError('特效已停用，但设备授权撤销失败，请稍后重试');
  }

  Future<void> update(ReadAloudBackgroundSettings next) => _enqueue(() async {
    await load();
    await _persist(next, _packages);
    _committed = _value = next;
    notifyListeners();
  });

  Future<void> _enqueue(Future<void> Function() action) {
    final pending = _writes.then((_) => action());
    _writes = pending.catchError((Object _) {});
    return pending;
  }

  Future<void> _persist(
    ReadAloudBackgroundSettings value,
    List<ReadAloudEffectPackage> packages,
  ) async {
    final preferences = await _preferences();
    bool saved;
    try {
      saved = await preferences.setString(
        preferenceKey,
        jsonEncode({
          'version': 1,
          'settings': value.toJson(),
          'packages': [for (final p in packages) p.toJson()],
        }),
      );
    } catch (_) {
      await preferences.reload();
      rethrow;
    }
    if (!saved) {
      // The plugin changes its cache before persistence is acknowledged.
      // Restore durable data so another store cannot reload a failed preview.
      await preferences.reload();
      throw StateError('背景设置保存失败');
    }
  }

  Future<ReadAloudEffectPackage> importPackage(Uint8List bytes) async {
    if (bytes.isEmpty || bytes.length > 64 * 1024 * 1024) {
      throw const FormatException('请选择不超过 64 MB 的听书特效 ZIP');
    }
    final archive = ZipDecoder().decodeBytes(bytes, verify: true);
    final files = <String, ArchiveFile>{};
    var total = 0;
    if (archive.length > 1024) throw const FormatException('特效包文件过多');
    for (final entry in archive) {
      final name = entry.name.replaceAll('\\', '/');
      if (name.startsWith('/') ||
          name.contains(':') ||
          name.split('/').contains('..') ||
          files.containsKey(name)) {
        throw const FormatException('特效包包含无效或重复的路径');
      }
      total += entry.size;
      if (entry.size > 32 * 1024 * 1024 || total > 256 * 1024 * 1024) {
        throw const FormatException('特效包解压内容过大');
      }
      if (entry.isFile) files[name] = entry;
    }
    final manifest = files['manifest.json'];
    if (manifest == null || manifest.size > 512 * 1024) {
      throw const FormatException('特效包缺少有效的 manifest.json');
    }
    final raw = jsonDecode(utf8.decode(manifest.content as List<int>));
    if (raw is! Map ||
        raw['format'] != 'reading-ng-listening-effect' ||
        raw['version'] != 2) {
      throw const FormatException('请选择 Legado NG 独立听书特效包');
    }
    final theme = raw['theme'];
    final effect = theme is Map ? theme['effect'] : null;
    if (theme is! Map ||
        effect is! Map ||
        effect['apiVersion'] != 1 ||
        jsonEncode(effect['targets']) != '["player"]') {
      throw const FormatException('特效包接口或用途不兼容');
    }
    final id = theme['id'];
    final name = theme['name'];
    final entryClass = effect['entryClass'];
    if (id is! String ||
        !RegExp(r'^[a-z][A-Za-z0-9._-]{0,127}$').hasMatch(id) ||
        name is! String ||
        name.trim().isEmpty ||
        name.length > 120 ||
        entryClass is! String ||
        !RegExp(
          r'^(?:[A-Za-z_$][A-Za-z0-9_$]*\.)+[A-Za-z_$][A-Za-z0-9_$]*$',
        ).hasMatch(entryClass)) {
      throw const FormatException('特效包身份或入口无效');
    }
    final parameterSchema = _effectSchema(effect['parameterSchema']);
    final palette = _effectPlayerPalette(
      effect['playerPalette'],
      theme['colors'],
    );
    Uint8List image(Object? reference) {
      if (reference is! String || !files.containsKey(reference)) {
        throw const FormatException('特效包缺少预览或静态备用图');
      }
      final file = files[reference]!;
      if (file.size == 0 || file.size > 10 * 1024 * 1024) {
        throw const FormatException('特效包图片为空或过大');
      }
      final bytes = Uint8List.fromList(file.content as List<int>);
      final bounds = image_codec.findDecoderForData(bytes)?.startDecode(bytes);
      if (bounds == null ||
          bounds.width <= 0 ||
          bounds.height <= 0 ||
          bounds.width > 8192 ||
          bounds.height > 8192 ||
          bounds.width * bounds.height > 32 * 1024 * 1024) {
        throw const FormatException('特效包图片格式或尺寸无效');
      }
      return bytes;
    }

    final preview = image(effect['preview']);
    final fallback = image(raw['darkBackgroundAsset']);
    final fingerprint = sha256.convert(bytes).toString();
    final directory = Directory(
      path.join(
        (await _directory()).path,
        'read-aloud-effects',
        '$id-${fingerprint.substring(0, 16)}',
      ),
    );
    await directory.create(recursive: true);
    final zip = File(path.join(directory.path, 'package.zip'));
    final previewFile = File(path.join(directory.path, 'preview.img'));
    final fallbackFile = File(path.join(directory.path, 'fallback.img'));
    if (await zip.exists()) {
      if ((await sha256.bind(zip.openRead()).first).toString() != fingerprint) {
        throw const FormatException('已存在的特效包文件已变化，请先删除后重新导入');
      }
    } else {
      await zip.writeAsBytes(bytes, flush: true);
    }
    await previewFile.writeAsBytes(preview, flush: true);
    await fallbackFile.writeAsBytes(fallback, flush: true);
    final publication = theme['publication'];
    var result = ReadAloudEffectPackage(
      id: id,
      name: name.trim(),
      archivePath: zip.path,
      sha256: fingerprint,
      entryClass: entryClass,
      previewPath: previewFile.path,
      fallbackPath: fallbackFile.path,
      author: publication is Map ? publication['author']?.toString() ?? '' : '',
      versionName: publication is Map
          ? publication['versionName']?.toString() ?? ''
          : '',
      parameterSchema: parameterSchema,
      playerPalette: palette.mode,
      lightSeed: palette.lightSeed,
      darkSeed: palette.darkSeed,
      values: {
        if (theme['effectValues'] is Map)
          for (final entry in (theme['effectValues'] as Map).entries)
            entry.key.toString(): entry.value.toString(),
      },
    );
    await _enqueue(() async {
      await load();
      final previous = _packages
          .where((package) => package.id == id)
          .firstOrNull;
      if (previous?.sha256 == fingerprint &&
          previous?.archivePath == zip.path) {
        final installed = previous!;
        if (installed.playerPalette == result.playerPalette &&
            installed.lightSeed == result.lightSeed &&
            installed.darkSeed == result.darkSeed) {
          result = installed;
          return;
        }
        // Older installations did not retain palette metadata. Reinspection
        // of the identical archive preserves saved values and exact consent.
        result = result.copyWith(
          values: installed.values,
          approvedSha256: installed.approvedSha256,
        );
        final next = List<ReadAloudEffectPackage>.unmodifiable([
          for (final package in _packages) package.id == id ? result : package,
        ]);
        await _persist(_committed, next);
        _packages = next;
        notifyListeners();
        return;
      }
      if (previous != null) {
        await _revokeApproval(previous);
        _packagePreviews.remove(_packageKey(previous));
      }
      final next = List<ReadAloudEffectPackage>.unmodifiable([
        ..._packages.where((p) => p.id != id),
        result,
      ]);
      await _persist(_committed, next);
      _packages = next;
      notifyListeners();
    });
    return result;
  }

  Future<void> removePackage(String id) => _enqueue(() async {
    await load();
    final removed = _packages.where((p) => p.id == id).firstOrNull;
    if (removed == null) return;
    await _revokeApproval(removed);
    final next = List<ReadAloudEffectPackage>.unmodifiable(
      _packages.where((p) => p.id != id),
    );
    final settings = _committed.packageId == id
        ? _committed.copyWith(
            kind: ReadAloudBackgroundKind.softLight,
            effect: ReadAloudMotionEffect.flame,
            clearPackage: true,
          )
        : _committed;
    await _persist(settings, next);
    _committed = _value = settings;
    _packages = next;
    _packagePreviews.remove(_packageKey(removed));
    notifyListeners();
    final owned = path.join((await _directory()).path, 'read-aloud-effects');
    final folder = path.dirname(removed.archivePath);
    if (path.isWithin(path.normalize(owned), path.normalize(folder))) {
      final target = Directory(folder);
      if (await target.exists()) await target.delete(recursive: true);
    }
  });
}
