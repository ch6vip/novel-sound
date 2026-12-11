import 'package:material_ui/material_ui.dart';
import 'package:cupertino_ui/cupertino_ui.dart';

import 'app_style_tokens.dart';
import 'app_theme_style.dart';

/// Versioned, device-local theme data. Layout tokens come from [baseStyle].
/// Future capabilities belong in [extensions], never in executable code.
@immutable
class ThemeContrastIssue {
  const ThemeContrastIssue({
    required this.brightness,
    required this.surfaceLabel,
    required this.textLabel,
    required this.ratio,
  });

  final Brightness brightness;
  final String surfaceLabel;
  final String textLabel;
  final double ratio;

  String get brightnessLabel => brightness == Brightness.light ? '白天' : '夜间';

  String get description =>
      '$brightnessLabel · $surfaceLabel与$textLabel ${ratio.toStringAsFixed(2)}:1';
}

class ThemePackage {
  const ThemePackage({
    required this.id,
    required this.name,
    required this.baseStyle,
    required this.light,
    required this.dark,
    required this.radius,
    this.extensions = const {},
  });

  static const schemaVersion = 1;
  final String id;
  final String name;
  final AppThemeStyle baseStyle;
  final ThemeColors light;
  final ThemeColors dark;
  final double radius;

  /// Namespaces reserved for later phases: background, navigation, typography,
  /// covers and effects. Unknown JSON data survives editing and saving.
  final Map<String, dynamic> extensions;

  ThemeColors colors(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  ThemePackage copyWith({
    String? name,
    ThemeColors? light,
    ThemeColors? dark,
    double? radius,
    Map<String, dynamic>? extensions,
  }) => ThemePackage(
    id: id,
    name: name ?? this.name,
    baseStyle: baseStyle,
    light: light ?? this.light,
    dark: dark ?? this.dark,
    radius: radius ?? this.radius,
    extensions: extensions ?? this.extensions,
  );

  Map<String, dynamic> toJson() => {
    'version': schemaVersion,
    'id': id,
    'name': name,
    'baseStyle': baseStyle.name,
    'tokens': {
      'light': light.toJson(),
      'dark': dark.toJson(),
      'radius': radius,
    },
    'extensions': extensions,
  };

  static ThemePackage? fromJson(Object? raw) {
    if (raw is! Map || raw['version'] != schemaVersion) return null;
    final id = raw['id'];
    final name = raw['name'];
    final base = raw['baseStyle'];
    final tokens = raw['tokens'];
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        name.trim().isEmpty ||
        name.length > 40 ||
        tokens is! Map ||
        !AppThemeStyle.values.any((style) => style.name == base)) {
      return null;
    }
    final light = ThemeColors.fromJson(tokens['light']);
    final dark = ThemeColors.fromJson(tokens['dark']);
    final radius = tokens['radius'];
    if (light == null ||
        dark == null ||
        radius is! num ||
        !radius.isFinite ||
        radius < 0 ||
        radius > 32) {
      return null;
    }
    return ThemePackage(
      id: id,
      name: name.trim(),
      baseStyle: AppThemeStyle.fromStorage(base),
      light: light,
      dark: dark,
      radius: radius.toDouble(),
      extensions: raw['extensions'] is Map
          ? Map<String, dynamic>.from(raw['extensions'] as Map)
          : const {},
    );
  }

  List<ThemeContrastIssue> get contrastIssues => [
    for (final entry in [(Brightness.light, light), (Brightness.dark, dark)])
      for (final surface in [
        ('背景', entry.$2.background),
        ('卡片', entry.$2.card),
      ])
        for (final text in [('正文', entry.$2.text), ('次要文字', entry.$2.muted)])
          if (ThemeColors.contrast(surface.$2, text.$2) < 4.5)
            ThemeContrastIssue(
              brightness: entry.$1,
              surfaceLabel: surface.$1,
              textLabel: text.$1,
              ratio: ThemeColors.contrast(surface.$2, text.$2),
            ),
  ];

  List<String> get contrastWarnings => [
    for (final issue in contrastIssues) issue.description,
  ];

  /// Phase two and three presentation options.  They intentionally remain
  /// namespaced in the versioned package so older builds can preserve them.
  ThemePresentation presentation(Brightness brightness) =>
      ThemePresentation.fromJson(extensions, brightness: brightness);
}

/// Optional theme capabilities.  Keeping these as small value objects makes
/// the package forward compatible: unknown extension keys are retained by the
/// store and can be consumed by a later editor without migration code.
@immutable
class ThemeBackgroundSpec {
  const ThemeBackgroundSpec({this.path, this.blur = 0, this.dim = .16});
  final String? path;
  final double blur;
  final double dim;

  Map<String, dynamic> toJson() => {
    'path': path,
    'blur': blur.clamp(0, 24),
    'dim': dim.clamp(0, .85),
  };

  factory ThemeBackgroundSpec.fromJson(Object? raw) {
    if (raw is! Map) return const ThemeBackgroundSpec();
    final path = raw['path'];
    final blur = raw['blur'];
    final dim = raw['dim'];
    return ThemeBackgroundSpec(
      path: path is String && path.isNotEmpty ? path : null,
      blur: blur is num && blur.isFinite ? blur.toDouble().clamp(0, 24) : 0,
      dim: dim is num && dim.isFinite ? dim.toDouble().clamp(0, .85) : .16,
    );
  }
}

@immutable
class ThemeDockSpec {
  const ThemeDockSpec({
    this.floating = true,
    this.opacity = 1,
    this.position = 'center',
    this.bottomInset = 0,
  });
  final bool floating;
  final double opacity;
  final String position;
  final double bottomInset;

  Map<String, dynamic> toJson() => {
    'floating': floating,
    'opacity': opacity.clamp(.25, 1),
    'position': position,
    'bottomInset': bottomInset.clamp(0, 40),
  };

  factory ThemeDockSpec.fromJson(Object? raw) {
    if (raw is! Map) return const ThemeDockSpec();
    final position = raw['position'];
    return ThemeDockSpec(
      floating: raw['floating'] is bool ? raw['floating'] as bool : true,
      opacity: raw['opacity'] is num && (raw['opacity'] as num).isFinite
          ? (raw['opacity'] as num).toDouble().clamp(.25, 1)
          : 1,
      position: position == 'left' || position == 'right'
          ? position as String
          : 'center',
      bottomInset:
          raw['bottomInset'] is num && (raw['bottomInset'] as num).isFinite
          ? (raw['bottomInset'] as num).toDouble().clamp(0, 40)
          : 0,
    );
  }
}

@immutable
class ThemeNavigationSpec {
  const ThemeNavigationSpec({this.iconSet = 'outline'});
  static const iconSets = ['outline', 'filled', 'rounded'];
  final String iconSet;
  Map<String, dynamic> toJson() => {'iconSet': iconSet};
  factory ThemeNavigationSpec.fromJson(Object? raw) => ThemeNavigationSpec(
    iconSet: raw is Map && iconSets.contains(raw['iconSet'])
        ? raw['iconSet'] as String
        : 'outline',
  );
}

@immutable
class ThemeTypographySpec {
  const ThemeTypographySpec({this.fontFamily = 'system'});
  static const fontFamilies = ['system', 'serif', 'Home Serif', 'monospace'];
  final String fontFamily;
  String? get resolvedFontFamily => fontFamily == 'system' ? null : fontFamily;

  ThemeData apply(ThemeData base) {
    final family = resolvedFontFamily;
    if (family == null) return base;
    TextStyle? withFont(TextStyle? style) =>
        style?.copyWith(fontFamily: family);
    return base.copyWith(
      textTheme: base.textTheme.apply(fontFamily: family),
      primaryTextTheme: base.primaryTextTheme.apply(fontFamily: family),
      appBarTheme: base.appBarTheme.copyWith(
        titleTextStyle: withFont(base.appBarTheme.titleTextStyle),
        toolbarTextStyle: withFont(base.appBarTheme.toolbarTextStyle),
      ),
      dialogTheme: base.dialogTheme.copyWith(
        titleTextStyle: withFont(base.dialogTheme.titleTextStyle),
        contentTextStyle: withFont(base.dialogTheme.contentTextStyle),
      ),
      listTileTheme: base.listTileTheme.copyWith(
        titleTextStyle: withFont(base.listTileTheme.titleTextStyle),
        subtitleTextStyle: withFont(base.listTileTheme.subtitleTextStyle),
      ),
    );
  }

  Map<String, dynamic> toJson() => {'fontFamily': fontFamily};
  factory ThemeTypographySpec.fromJson(Object? raw) => ThemeTypographySpec(
    fontFamily: raw is Map && fontFamilies.contains(raw['fontFamily'])
        ? raw['fontFamily'] as String
        : 'system',
  );
}

@immutable
class ThemeCoverSpec {
  const ThemeCoverSpec({this.shape = 'rounded', this.overlay = false});
  static const shapes = ['rounded', 'square', 'oval'];
  final String shape;
  final bool overlay;
  Map<String, dynamic> toJson() => {'shape': shape, 'overlay': overlay};
  factory ThemeCoverSpec.fromJson(Object? raw) => ThemeCoverSpec(
    shape: raw is Map && shapes.contains(raw['shape'])
        ? raw['shape'] as String
        : 'rounded',
    overlay: raw is Map && raw['overlay'] is bool
        ? raw['overlay'] as bool
        : false,
  );
}

@immutable
class ThemeEffectsSpec {
  const ThemeEffectsSpec({this.mode = 'none', this.gradient = false});
  static const modes = ['none', 'gradient', 'aurora'];
  final String mode;
  final bool gradient;
  String get resolvedMode => modes.contains(mode)
      ? mode
      : gradient
      ? 'gradient'
      : 'none';
  Map<String, dynamic> toJson() => {
    'mode': resolvedMode,
    'gradient': resolvedMode != 'none',
  };
  factory ThemeEffectsSpec.fromJson(Object? raw) {
    final map = raw is Map ? raw : const <String, dynamic>{};
    final mode = map['mode'];
    final legacyGradient = map['gradient'] == true;
    final resolved = modes.contains(mode)
        ? mode as String
        : legacyGradient
        ? 'gradient'
        : 'none';
    return ThemeEffectsSpec(
      mode: resolved,
      gradient: legacyGradient || resolved != 'none',
    );
  }
}

@immutable
class ThemePresentation extends ThemeExtension<ThemePresentation> {
  const ThemePresentation({
    this.dayBackground = const ThemeBackgroundSpec(),
    this.nightBackground = const ThemeBackgroundSpec(),
    this.dock = const ThemeDockSpec(),
    this.navigation = const ThemeNavigationSpec(),
    this.typography = const ThemeTypographySpec(),
    this.covers = const ThemeCoverSpec(),
    this.effects = const ThemeEffectsSpec(),
  });
  final ThemeBackgroundSpec dayBackground;
  final ThemeBackgroundSpec nightBackground;
  final ThemeDockSpec dock;
  final ThemeNavigationSpec navigation;
  final ThemeTypographySpec typography;
  final ThemeCoverSpec covers;
  final ThemeEffectsSpec effects;

  ThemeBackgroundSpec background(Brightness brightness) =>
      brightness == Brightness.dark ? nightBackground : dayBackground;

  static ThemePresentation fromJson(
    Map<String, dynamic> raw, {
    Brightness brightness = Brightness.light,
  }) {
    final value = raw['presentation'];
    final map = value is Map
        ? Map<String, dynamic>.from(value)
        : const <String, dynamic>{};
    return ThemePresentation(
      dayBackground: ThemeBackgroundSpec.fromJson(map['dayBackground']),
      nightBackground: ThemeBackgroundSpec.fromJson(map['nightBackground']),
      dock: ThemeDockSpec.fromJson(map['dock']),
      navigation: ThemeNavigationSpec.fromJson(map['navigation']),
      typography: ThemeTypographySpec.fromJson(map['typography']),
      covers: ThemeCoverSpec.fromJson(map['covers']),
      effects: ThemeEffectsSpec.fromJson(map['effects']),
    );
  }

  Map<String, dynamic> toJson() => {
    'dayBackground': dayBackground.toJson(),
    'nightBackground': nightBackground.toJson(),
    'dock': dock.toJson(),
    'navigation': navigation.toJson(),
    'typography': typography.toJson(),
    'covers': covers.toJson(),
    'effects': effects.toJson(),
  };

  /// Edits known fields without erasing future keys in nested namespaces.
  Map<String, dynamic> mergeExtensions(Map<String, dynamic> existing) {
    Map<String, dynamic> merge(Map old, Map<String, dynamic> next) => {
      for (final entry in old.entries)
        if (entry.key is String) entry.key as String: entry.value,
      for (final entry in next.entries)
        entry.key: entry.value is Map && old[entry.key] is Map
            ? merge(
                old[entry.key] as Map,
                Map<String, dynamic>.from(entry.value as Map),
              )
            : entry.value,
    };
    return merge(existing, {'presentation': toJson()});
  }

  @override
  ThemePresentation copyWith({
    ThemeBackgroundSpec? dayBackground,
    ThemeBackgroundSpec? nightBackground,
    ThemeDockSpec? dock,
    ThemeNavigationSpec? navigation,
    ThemeTypographySpec? typography,
    ThemeCoverSpec? covers,
    ThemeEffectsSpec? effects,
  }) => ThemePresentation(
    dayBackground: dayBackground ?? this.dayBackground,
    nightBackground: nightBackground ?? this.nightBackground,
    dock: dock ?? this.dock,
    navigation: navigation ?? this.navigation,
    typography: typography ?? this.typography,
    covers: covers ?? this.covers,
    effects: effects ?? this.effects,
  );

  @override
  ThemePresentation lerp(ThemePresentation? other, double t) =>
      other == null ? this : (t < .5 ? this : other);
}

@immutable
class ThemeColors extends ThemeExtension<ThemeColors> {
  const ThemeColors({
    required this.accent,
    required this.background,
    required this.card,
    required this.text,
    required this.muted,
  });

  final Color accent;
  final Color background;
  final Color card;
  final Color text;
  final Color muted;

  static ThemeColors? of(BuildContext context) =>
      Theme.of(context).extension<ThemeColors>();

  factory ThemeColors.fromTheme(ThemeData theme) => ThemeColors(
    accent: theme.colorScheme.primary,
    background: theme.scaffoldBackgroundColor,
    card: theme.colorScheme.surface,
    text: theme.colorScheme.onSurface,
    muted: theme.colorScheme.onSurfaceVariant,
  );

  @override
  ThemeColors copyWith({
    Color? accent,
    Color? background,
    Color? card,
    Color? text,
    Color? muted,
  }) => ThemeColors(
    accent: accent ?? this.accent,
    background: background ?? this.background,
    card: card ?? this.card,
    text: text ?? this.text,
    muted: muted ?? this.muted,
  );

  @override
  ThemeColors lerp(ThemeColors? other, double t) => other == null
      ? this
      : ThemeColors(
          accent: Color.lerp(accent, other.accent, t)!,
          background: Color.lerp(background, other.background, t)!,
          card: Color.lerp(card, other.card, t)!,
          text: Color.lerp(text, other.text, t)!,
          muted: Color.lerp(muted, other.muted, t)!,
        );

  Map<String, dynamic> toJson() => {
    'accent': accent.toARGB32(),
    'background': background.toARGB32(),
    'card': card.toARGB32(),
    'text': text.toARGB32(),
    'muted': muted.toARGB32(),
  };

  static ThemeColors? fromJson(Object? raw) {
    if (raw is! Map) return null;
    const keys = ['accent', 'background', 'card', 'text', 'muted'];
    if (!keys.every(
      (key) =>
          raw[key] is int &&
          (raw[key] as int) >= 0xff000000 &&
          (raw[key] as int) <= 0xffffffff,
    )) {
      return null;
    }
    return ThemeColors(
      accent: Color(raw['accent'] as int),
      background: Color(raw['background'] as int),
      card: Color(raw['card'] as int),
      text: Color(raw['text'] as int),
      muted: Color(raw['muted'] as int),
    );
  }

  static double contrast(Color a, Color b) {
    final first = a.computeLuminance();
    final second = b.computeLuminance();
    return (first > second
        ? (first + .05) / (second + .05)
        : (second + .05) / (first + .05));
  }

  Color get onAccent =>
      contrast(accent, Colors.white) >= contrast(accent, Colors.black)
      ? Colors.white
      : Colors.black;
  Color get line => Color.alphaBlend(text.withValues(alpha: .16), card);

  ThemeData apply(ThemeData base, {double? radius}) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius ?? 16),
      side: BorderSide(color: line, width: .6),
    );
    final scheme = base.colorScheme.copyWith(
      primary: accent,
      onPrimary: onAccent,
      secondary: accent,
      onSecondary: onAccent,
      primaryContainer: Color.alphaBlend(accent.withValues(alpha: .14), card),
      onPrimaryContainer: text,
      secondaryContainer: Color.alphaBlend(accent.withValues(alpha: .14), card),
      onSecondaryContainer: text,
      surface: card,
      onSurface: text,
      onSurfaceVariant: muted,
      surfaceDim: background,
      surfaceBright: card,
      surfaceContainerLowest: background,
      surfaceContainerLow: card,
      surfaceContainer: card,
      surfaceContainerHigh: Color.alphaBlend(text.withValues(alpha: .04), card),
      surfaceContainerHighest: Color.alphaBlend(
        text.withValues(alpha: .08),
        card,
      ),
      outline: muted,
      outlineVariant: line,
      surfaceTint: Colors.transparent,
    );
    return base.copyWith(
      extensions: [
        ...base.extensions.values.where(
          (e) => e is! ThemeColors && e is! AppStyleTokens,
        ),
        this,
        (base.extension<AppStyleTokens>() ?? const AppStyleTokens.archive())
            .copyWith(panelRadius: radius),
      ],
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      primaryColor: accent,
      dividerColor: line,
      cupertinoOverrideTheme: CupertinoThemeData(
        brightness: base.brightness,
        primaryColor: accent,
        primaryContrastingColor: onAccent,
        scaffoldBackgroundColor: background,
        barBackgroundColor: card,
      ),
      textTheme: base.textTheme.apply(bodyColor: text, displayColor: text),
      iconTheme: base.iconTheme.copyWith(color: text),
      appBarTheme: base.appBarTheme.copyWith(
        backgroundColor: background,
        foregroundColor: text,
        titleTextStyle: base.appBarTheme.titleTextStyle?.copyWith(color: text),
        iconTheme: base.appBarTheme.iconTheme?.copyWith(color: text),
      ),
      cardTheme: base.cardTheme.copyWith(color: card, shape: shape),
      dialogTheme: base.dialogTheme.copyWith(
        backgroundColor: card,
        shape: shape,
        titleTextStyle: base.dialogTheme.titleTextStyle?.copyWith(color: text),
        contentTextStyle: base.dialogTheme.contentTextStyle?.copyWith(
          color: muted,
        ),
      ),
      bottomSheetTheme: base.bottomSheetTheme.copyWith(
        backgroundColor: card,
        modalBackgroundColor: card,
        shape: shape,
      ),
      popupMenuTheme: base.popupMenuTheme.copyWith(color: card, shape: shape),
      dividerTheme: base.dividerTheme.copyWith(color: line),
      listTileTheme: base.listTileTheme.copyWith(
        textColor: text,
        iconColor: muted,
        titleTextStyle: base.listTileTheme.titleTextStyle?.copyWith(
          color: text,
        ),
        subtitleTextStyle: base.listTileTheme.subtitleTextStyle?.copyWith(
          color: muted,
        ),
      ),
      inputDecorationTheme: base.inputDecorationTheme.copyWith(fillColor: card),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: card,
        selectedColor: scheme.primaryContainer,
        secondarySelectedColor: scheme.primaryContainer,
        labelStyle: (base.chipTheme.labelStyle ?? const TextStyle()).copyWith(
          color: text,
        ),
      ),
    );
  }
}
