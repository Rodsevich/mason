/// A Dart template generator which helps teams
/// generate files quickly and consistently.
///
/// ```sh
/// # Activate masonex
/// dart pub global activate masonex
///
/// # See usage
/// masonex --help
/// ```
///
/// Get started at [https://github.com/felangel/masonex](https://github.com/felangel/masonex) 🧱
library masonex;

export 'package:mason_logger/mason_logger.dart'
    hide
        AnsiCode,
        AnsiCodeType,
        ansiOutputEnabled,
        backgroundBlack,
        backgroundBlue,
        backgroundColors,
        backgroundCyan,
        backgroundDarkGray,
        backgroundDefault,
        backgroundGreen,
        backgroundLightBlue,
        backgroundLightCyan,
        backgroundLightGray,
        backgroundLightGreen,
        backgroundLightMagenta,
        backgroundLightRed,
        backgroundLightYellow,
        backgroundMagenta,
        backgroundRed,
        backgroundWhite,
        backgroundYellow,
        black,
        blue,
        cyan,
        darkGray,
        defaultForeground,
        foregroundColors,
        green,
        lightBlue,
        lightCyan,
        lightGray,
        lightGreen,
        lightMagenta,
        lightRed,
        lightYellow,
        magenta,
        overrideAnsiOutput,
        red,
        resetAll,
        resetBlink,
        resetBold,
        resetDim,
        resetItalic,
        resetReverse,
        resetUnderlined,
        styleBlink,
        styleBold,
        styleDim,
        styleItalic,
        styleReverse,
        styleUnderlined,
        styles,
        white,
        yellow;

export 'package:pub_semver/pub_semver.dart'
    show Version, VersionConstraint, VersionRange;

export 'src/annotations.dart';
export 'src/brick.dart' show Brick;
export 'src/brick_compatibility.dart' show isBrickCompatibleWithMasonex;
export 'src/brick_yaml.dart'
    show
        BrickEnvironment,
        BrickVariableProperties,
        BrickVariableType,
        BrickYaml;
export 'src/bricks_json.dart' show BricksJson, CachedBrick;
export 'src/bundler.dart' show createBundle, unpackBundle;
export 'src/exception.dart' show BrickNotFoundException, MasonexException;
export 'src/generator.dart'
    show
        DirectoryGeneratorTarget,
        FileConflictResolution,
        GeneratedFile,
        GeneratedFileStatus,
        GeneratorHooks,
        GeneratorTarget,
        HookContext,
        MasonexGenerator,
        OverwriteRule,
        TemplateFile;
export 'src/mason_bundle.dart' show MasonexBundle, MasonexBundledFile;
export 'src/mason_lock_json.dart' show MasonexLockJson;
export 'src/mason_yaml.dart' show BrickLocation, GitPath, MasonexYaml;
export 'src/merger.dart'
    show AppendMerger, DartRecursiveMerger, JsonMerger, Merger, YamlMerger;
export 'src/path.dart' show canonicalize;
export 'src/render.dart' show RenderTemplate;
export 'src/string_case_extensions.dart' show StringCaseExtensions;
export 'src/version.dart' show packageVersion;
export 'src/yaml_encode.dart' show MasonexYamlEncoder;
