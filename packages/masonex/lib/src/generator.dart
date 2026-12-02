import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, FileSystemEntity, Process;
import 'dart:isolate';

import 'package:checked_yaml/checked_yaml.dart';
import 'package:collection/collection.dart';
import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart' as ansi;
import 'package:masonex/masonex.dart';
import 'package:masonex/src/ai/integration.dart';
import 'package:masonex/src/placeholder/preprocessor.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:pool/pool.dart';

part 'hooks.dart';

// This is intentionally a getter instead of a constant since nested hook
// execution depends on being able to detect the runtime dynamically.
// ignore: prefer_const_constructors, do_not_use_environment
bool get _isAotCompiled => bool.fromEnvironment('dart.vm.product');

final _descriptorPool = Pool(32);
final _partialRegExp = RegExp(r'\{\{~\s(.+)\s\}\}');
final _fileRegExp = RegExp(r'{{%\s?([a-zA-Z]+)\s?%}}');
final _delimiterRegExp = RegExp('{{([^;,=]*?)}}');
final _loopKeyRegExp = RegExp('{{#(.*?)}}');
final _loopValueReplaceRegExp = RegExp('({{{.*?}}})');
final _lambdas = RegExp(
  '''(camelCase|constantCase|dotCase|headerCase|lowerCase|pascalCase|paramCase|pathCase|sentenceCase|snakeCase|titleCase|upperCase)''',
);

RegExp _loopRegExp([String name = '.*?']) {
  return RegExp('({{#$name}}.*?{{{.*?}}}.*?{{/$name}})');
}

/// Strips a trailing template-marker extension (`.mustache` or `.masonex`)
/// from a rendered destination path. The convention `foo.dart.mustache`
/// (or `foo.dart.masonex`) lets brick authors signal "raw template, don't
/// lint as Dart"; the rendered output is `foo.dart`.
String _stripMustacheExt(String renderedPath) {
  const suffixes = ['.mustache', '.masonex'];
  for (final suffix in suffixes) {
    if (renderedPath.endsWith(suffix)) {
      return renderedPath.substring(0, renderedPath.length - suffix.length);
    }
  }
  return renderedPath;
}

RegExp _loopValueRegExp([String name = '.*?']) {
  return RegExp('{{#$name}}.*?{{{(.*?)}}}.*?{{/$name}}');
}

RegExp _loopInnerRegExp([String name = '.*?']) {
  return RegExp('{{#$name}}(.*?{{{.*?}}}.*?){{/$name}}');
}

/// {@template masonex_generator}
/// A [MasonexGenerator] which extends [Generator] and
/// exposes the ability to create a [Generator] from a
/// [Brick].
/// {@endtemplate}
class MasonexGenerator extends Generator {
  /// {@macro masonex_generator}
  MasonexGenerator(
    String id,
    String description, {
    List<TemplateFile?> files = const <TemplateFile>[],
    GeneratorHooks hooks = const GeneratorHooks(),
    this.vars = const <String>[],
    this.inFileGenerations = const <String, Map<String, String>>{},
  }) : super(id, description, hooks) {
    for (final file in files) {
      addTemplateFile(file);
    }
  }

  /// Factory which creates a [MasonexGenerator] based on
  /// a local [MasonexBundle].
  static Future<MasonexGenerator> fromBundle(MasonexBundle bundle) async {
    final bytes = await Isolate.run(
      () => utf8.encode(json.encode(bundle.toJson())),
    );
    final hash = sha1.convert(bytes).toString();
    final target = Directory(
      p.join(BricksJson.bundled.path, '${bundle.name}_${bundle.version}_$hash'),
    );
    if (!target.existsSync()) unpackBundle(bundle, target);
    return MasonexGenerator._fromBrick(target.path);
  }

  /// Factory which creates a [MasonexGenerator] based on
  /// a [GitPath] for a remote [BrickYaml] file.
  static Future<MasonexGenerator> fromBrick(Brick brick) async {
    final path = brick.location.path != null
        ? brick.location.path!
        : (await BricksJson.temp().add(brick)).path;
    return MasonexGenerator._fromBrick(path);
  }

  static Future<MasonexGenerator> _fromBrick(String path) async {
    final file = File(p.join(path, BrickYaml.file));
    final brickYaml = checkedYamlDecode(
      file.readAsStringSync(),
      (m) => BrickYaml.fromJson(m!),
    ).copyWith(path: file.path);
    final brickDirectory = Directory(p.join(path, BrickYaml.dir));
    final brickFiles = brickDirectory.existsSync()
        ? brickDirectory.listSync(recursive: true).whereType<File>().map((
            file,
          ) {
            return () async {
              final resource = await _descriptorPool.request();
              try {
                final content = await File(file.path).readAsBytes();
                final relativePath = file.path.substring(
                  file.path.indexOf(BrickYaml.dir) + 1 + BrickYaml.dir.length,
                );
                return TemplateFile.fromBytes(relativePath, content);
              } on Exception {
                return null;
              } finally {
                resource.release();
              }
            }();
          })
        : <Future<TemplateFile?>>[];

    return MasonexGenerator(
      brickYaml.name,
      brickYaml.description,
      vars: brickYaml.vars.keys.toList(),
      inFileGenerations: brickYaml.inFileGenerations,
      files: await Future.wait(brickFiles),
      hooks: await GeneratorHooks.fromBrickYaml(brickYaml),
    );
  }

  /// Optional list of variables which will be used to populate
  /// the corresponding mustache variables within the template.
  final List<String> vars;

  @override
  final Map<String, Map<String, String>> inFileGenerations;
}

/// The status of a generated file.
enum GeneratedFileStatus {
  /// File was newly created.
  created,

  /// File already existed and previous contents were overwritten.
  overwritten,

  /// Appended to an existing file.
  appended,

  /// Prepended to an existing file.
  prepended,

  /// Merged with an existing file.
  merged,

  /// File was temporary and was deleted after generation.
  temporary,

  /// File already existed and previous contents were left unmodified.
  skipped,

  /// File already exists and contents were identical.
  identical,

  /// File generation was skipped because a condition was not met.
  conditionNotMet,
}

/// {@template generated_file}
/// A file generated by a [Generator] which includes the file [path]
/// and [status].
/// {@endtemplate}
class GeneratedFile {
  const GeneratedFile._({required this.path, required this.status});

  /// {@macro generated_file}
  const GeneratedFile.created({required String path})
    : this._(path: path, status: GeneratedFileStatus.created);

  /// {@macro generated_file}
  const GeneratedFile.overwritten({required String path})
    : this._(path: path, status: GeneratedFileStatus.overwritten);

  /// {@macro generated_file}
  const GeneratedFile.appended({required String path})
    : this._(path: path, status: GeneratedFileStatus.appended);

  /// {@macro generated_file}
  const GeneratedFile.prepended({required String path})
    : this._(path: path, status: GeneratedFileStatus.prepended);

  /// {@macro generated_file}
  const GeneratedFile.merged({required String path})
    : this._(path: path, status: GeneratedFileStatus.merged);

  /// {@macro generated_file}
  const GeneratedFile.temporary({required String path})
    : this._(path: path, status: GeneratedFileStatus.temporary);

  /// {@macro generated_file}
  const GeneratedFile.skipped({required String path})
    : this._(path: path, status: GeneratedFileStatus.skipped);

  /// {@macro generated_file}
  const GeneratedFile.identical({required String path})
    : this._(path: path, status: GeneratedFileStatus.identical);

  /// {@macro generated_file}
  const GeneratedFile.conditionNotMet({required String path})
    : this._(path: path, status: GeneratedFileStatus.conditionNotMet);

  /// The file path.
  final String path;

  /// The [status] of the generated file.
  final GeneratedFileStatus status;
}

/// {@template generator}
/// An abstract class which both defines a template generator and can generate a
/// user project based on this template.
/// {@endtemplate}
abstract class Generator implements Comparable<Generator> {
  /// {@macro generator}
  Generator(this.id, this.description, [this.hooks = const GeneratorHooks()]);

  /// Unique identifier for the generator.
  final String id;

  /// Description of the generator.
  final String description;

  /// Hooks associated with the generator.
  final GeneratorHooks hooks;

  /// List of [TemplateFile] which will be used to generate files.
  final List<TemplateFile> files = [];

  /// Map of partial files which will be used as includes.
  ///
  /// Contains a Map of partial file path to partial file content.
  final Map<String, List<int>> partials = {};

  /// In-file generations supported by this generator.
  Map<String, Map<String, String>> get inFileGenerations => const {};

  /// Add a new template file.
  void addTemplateFile(TemplateFile? file) {
    if (file == null) return;
    final match = _partialRegExp.firstMatch(file.path);
    if (match != null) {
      partials[match.group(1)!] = file.content;
    } else {
      files.add(file);
    }
  }

  /// Generates files based on the provided [GeneratorTarget] and [vars].
  /// Returns a list of [GeneratedFile].
  ///
  /// When [aiOptions] is non-null, every template file is rendered through
  /// the masonex AI pre-resolution pass. The generator augments the supplied
  /// options with the per-file relative path before each render.
  Future<List<GeneratedFile>> generate(
    GeneratorTarget target, {
    Map<String, dynamic> vars = const <String, dynamic>{},
    FileConflictResolution? fileConflictResolution,
    Logger? logger,
    AiRenderOptions? aiOptions,
  }) async {
    final overwriteRule = fileConflictResolution?.toOverwriteRule();
    final generatedFiles = <GeneratedFile>[];
    final templateFiles = [...files];

    // Handle *iterator* prefix
    final resolvedFiles = <_FileWithVars>[];
    for (final file in templateFiles) {
      final fileName = p.basename(file.path);
      if (fileName.startsWith('*')) {
        final parts = fileName.split('*');
        if (parts.length >= 3) {
          final variableName = parts[1];
          final remainingName = parts.sublist(2).join('*');
          final iterable = vars[variableName];
          if (iterable is Iterable) {
            for (final item in iterable) {
              final itemVars = {...vars, 'item': item};
              final newPathSegments = p.split(file.path);
              newPathSegments[newPathSegments.length - 1] = remainingName;
              final newPath = p.joinAll(newPathSegments);

              resolvedFiles.add(
                _FileWithVars(
                  TemplateFile.fromBytes(newPath, file.content),
                  itemVars,
                ),
              );
            }
            continue;
          }
        }
      }
      resolvedFiles.add(_FileWithVars(file, vars));
    }

    await Future.forEach<_FileWithVars>(resolvedFiles, (
      _FileWithVars fileWithVars,
    ) async {
      final file = fileWithVars.file;
      final fileVars = fileWithVars.vars;
      final fileMatch = _fileRegExp.firstMatch(file.path);

      if (fileMatch != null) {
        final resultFile = await _fetch(fileVars[fileMatch[1]] as String);
        if (resultFile.path.isEmpty) return;
        final generatedFile = await target.createFile(
          p.basename(resultFile.path),
          resultFile.content,
          logger: logger,
          overwriteRule: overwriteRule,
        );
        generatedFiles.add(generatedFile);
      } else {
        final resultFiles = await file.runSubstitution(
          Map<String, dynamic>.of(fileVars),
          Map<String, List<int>>.of(partials),
          onMissingVariable: logger != null
              ? (variable) => logger.prompt('Enter value for $variable')
              : null,
          aiOptions: aiOptions,
        );
        final root = RegExp(r'\w:\\|\w:\/');
        final separator = RegExp(r'\/|\\');
        final rootOrSeparator = RegExp('$root|$separator');
        final wasRoot = file.path.startsWith(rootOrSeparator);

        for (final file in resultFiles) {
          final isRoot = file.path.startsWith(rootOrSeparator);
          if (!wasRoot && isRoot) continue;
          if (file.path.isEmpty) continue;
          if (file.path.split(separator).contains('')) continue;

          var fileName = p.basename(file.path);
          var rule = overwriteRule;

          // Handle conditional directory segments: ?variable?/dir/
          // Each path segment may carry a conditional prefix; if any
          // condition is not met the whole file is skipped.
          final dirSegments = p.split(p.dirname(file.path));
          var conditionMet = true;
          final strippedDirSegments = <String>[];
          for (final segment in dirSegments) {
            var strippedSegment = segment;
            while (strippedSegment.startsWith('?')) {
              final parts = strippedSegment.split('?');
              if (parts.length < 3) break;
              final variableName = parts[1];
              final value = fileVars[variableName];
              final isTrue =
                  value == true ||
                  (value is Iterable && value.isNotEmpty) ||
                  (value is String && value.isNotEmpty && value != 'false');
              if (!isTrue) {
                conditionMet = false;
                break;
              }
              strippedSegment = parts.sublist(2).join('?');
            }
            if (!conditionMet) break;
            strippedDirSegments.add(strippedSegment);
          }
          if (!conditionMet) {
            generatedFiles.add(
              GeneratedFile.conditionNotMet(path: file.path),
            );
            return;
          }
          final strippedDirPath = p.joinAll(strippedDirSegments);

          // Handle prefixes: *iterator*, ?conditional?, >>>overwrite rules
          while (true) {
            // Handle iterators: *variable*
            if (fileName.startsWith('*')) {
              final parts = fileName.split('*');
              if (parts.length >= 3) {
                // Iterator is handled by runSubstitution, so we just remove
                // the prefix and let the generator proceed with substitution.
                // However, we need to know the rule for all substituted files.
                // Re-parsing iterators here is mostly to strip the prefix for
                // recursion.
                fileName = parts.sublist(2).join('*');
                continue;
              }
            }

            // Handle conditional filenames: ?variable?
            if (fileName.startsWith('?')) {
              final parts = fileName.split('?');
              if (parts.length >= 3) {
                final variableName = parts[1];
                final value = fileVars[variableName];
                final isTrue =
                    value == true ||
                    (value is Iterable && value.isNotEmpty) ||
                    (value is String && value.isNotEmpty && value != 'false');
                if (!isTrue) {
                  generatedFiles.add(
                    GeneratedFile.conditionNotMet(
                      path: p.normalize(p.join(p.dirname(file.path), fileName)),
                    ),
                  );
                  return;
                }
                fileName = parts.sublist(2).join('?');
                continue;
              }
            }

            // Handle overwrite rules: >>>, >>, <<, >, !, ~
            var isPrefixed = true;
            if (fileName.startsWith('>>>')) {
              rule = OverwriteRule.alwaysMerge;
              fileName = fileName.substring(3);
            } else if (fileName.startsWith('>>')) {
              rule = OverwriteRule.alwaysAppend;
              fileName = fileName.substring(2);
            } else if (fileName.startsWith('<<')) {
              rule = OverwriteRule.alwaysPrepend;
              fileName = fileName.substring(2);
            } else if (fileName.startsWith('>')) {
              rule = OverwriteRule.alwaysOverwrite;
              fileName = fileName.substring(1);
            } else if (fileName.startsWith('!')) {
              rule = OverwriteRule.ifNotExists;
              fileName = fileName.substring(1);
            } else if (fileName.startsWith('~')) {
              rule = OverwriteRule.temporary;
              fileName = fileName.substring(1);
            } else {
              isPrefixed = false;
            }

            if (isPrefixed) continue;
            break;
          }

          // Handle in-file generation: %id%
          if (fileName.startsWith('%')) {
            final idMatch = RegExp('%((.+?)|(.*?))%').firstMatch(fileName);
            if (idMatch != null) {
              final id = idMatch.group(1)!;
              for (final entry in inFileGenerations.entries) {
                final targetPath = entry.key;
                final generations = entry.value;
                if (generations.containsKey(id)) {
                  final template = generations[id]!;
                  final snippetContent = utf8.decode(file.content);
                  final destinationFile = target is DirectoryGeneratorTarget
                      ? File(p.join(target.dir.path, targetPath))
                      : null;

                  if (destinationFile != null && destinationFile.existsSync()) {
                    var content = destinationFile.readAsStringSync();
                    final markers = [
                      "// @GenerateBefore('$id')",
                      '// @GenerateBefore("$id")',
                      "@GenerateBefore('$id')",
                      '@GenerateBefore("$id")',
                    ];
                    final afterMarkers = [
                      "// @GenerateAfter('$id')",
                      '// @GenerateAfter("$id")',
                      "@GenerateAfter('$id')",
                      '@GenerateAfter("$id")',
                    ];

                    var found = false;
                    for (final marker in markers) {
                      if (content.contains(marker)) {
                        content = content.replaceFirst(
                          marker,
                          '\n// $template\n$snippetContent\n\n$marker',
                        );
                        found = true;
                        break;
                      }
                    }

                    if (!found) {
                      for (final marker in afterMarkers) {
                        if (content.contains(marker)) {
                          content = content.replaceFirst(
                            marker,
                            '$marker\n// $template\n$snippetContent\n',
                          );
                          break;
                        }
                      }
                    }

                    destinationFile.writeAsStringSync(content);
                    logger?.delayed(
                      '  ${ansi.lightBlue.wrap('injected')} $targetPath',
                    );
                  }
                }
              }
            }
            continue;
          }

          final finalPath = p.normalize(p.join(strippedDirPath, fileName));
          final templateFile = TemplateFile.fromBytes(finalPath, file.content);
          final substitutedFiles = await templateFile.runSubstitution(
            Map<String, dynamic>.of(fileVars),
            Map<String, List<int>>.of(partials),
            onMissingVariable: logger != null
                ? (variable) => logger.prompt('Enter value for $variable')
                : null,
            aiOptions: aiOptions,
          );
          for (final f in substitutedFiles) {
            final generatedFile = await target.createFile(
              f.path,
              f.content,
              logger: logger,
              overwriteRule: rule,
            );
            generatedFiles.add(generatedFile);
          }
        }
      }
    });

    // Clean up temporary files
    for (final file in generatedFiles) {
      if (file.status == GeneratedFileStatus.temporary) {
        final f = File(
          p.join(
            target is DirectoryGeneratorTarget ? target.dir.path : '',
            file.path,
          ),
        );
        if (f.existsSync()) f.deleteSync(recursive: true);
      }
    }

    return generatedFiles;
  }

  @override
  int compareTo(Generator other) =>
      id.toLowerCase().compareTo(other.id.toLowerCase());

  @override
  String toString() => '[$id: $description]';

  Future<FileContents> _fetch(String path) async {
    final file = File(path);
    final isLocal = file.existsSync();
    if (isLocal) {
      final target = p.join(Directory.current.path, p.basename(file.path));
      final bytes = await file.readAsBytes();
      return FileContents(target, bytes);
    } else {
      final uri = Uri.parse(path);
      final target = p.join(Directory.current.path, p.basename(uri.path));
      final response = await http.Client().get(uri);
      return FileContents(target, response.bodyBytes);
    }
  }
}

/// File conflict resolution strategies used during
/// the generation process.
enum FileConflictResolution {
  /// Always prompt the user for each file conflict.
  prompt,

  /// Always overwrite conflicting files.
  overwrite,

  /// Always skip conflicting files.
  skip,

  /// Always append conflicting files.
  append,
}

/// The overwrite rule when generating code and a conflict occurs.
enum OverwriteRule {
  /// Always overwrite the existing file.
  alwaysOverwrite,

  /// Always skip overwriting the existing file.
  alwaysSkip,

  /// Always append the existing file.
  alwaysAppend,

  /// Always prepend the existing file.
  alwaysPrepend,

  /// Always merge the existing file.
  alwaysMerge,

  /// Only generate if the file does not exist.
  ifNotExists,

  /// The file is temporary and should be deleted after generation.
  temporary,

  /// Overwrite one time.
  overwriteOnce,

  /// Do not overwrite one time.
  skipOnce,

  /// Append one time
  appendOnce,

  /// Merge one time
  mergeOnce,

  /// Prepend one time.
  prependOnce,
}

/// {@template directory_generator_target}
/// A [GeneratorTarget] based on a provided [Directory].
/// {@endtemplate}
class DirectoryGeneratorTarget extends GeneratorTarget {
  /// {@macro directory_generator_target}
  DirectoryGeneratorTarget(this.dir) {
    dir.createSync(recursive: true);
  }

  /// The target [Directory].
  final Directory dir;

  OverwriteRule? _overwriteRule;

  @override
  Future<GeneratedFile> createFile(
    String path,
    List<int> contents, {
    Logger? logger,
    OverwriteRule? overwriteRule,
  }) async {
    final file = File(p.join(dir.path, path));
    final filePath = ansi.darkGray.wrap(p.relative(file.path));
    final fileExists = file.existsSync();

    // Use passed rule, or target's global rule
    var effectiveRule = overwriteRule ?? _overwriteRule;

    if (!fileExists) {
      final isTemp = effectiveRule == OverwriteRule.temporary;
      await file
          .create(recursive: true)
          .then<File>((_) => file.writeAsBytes(contents))
          .whenComplete(() {
            final label = isTemp
                ? ansi.darkGray.wrap('temporary')
                : ansi.green.wrap('created');
            logger?.delayed('  $label $filePath');
          });
      return isTemp
          ? GeneratedFile.temporary(path: file.path)
          : GeneratedFile.created(path: file.path);
    }

    final existingContents = file.readAsBytesSync();

    if (const ListEquality<int>().equals(existingContents, contents)) {
      logger?.delayed('  ${ansi.lightGray.wrap('identical')} $filePath');
      return GeneratedFile.identical(path: file.path);
    }

    final shouldPrompt =
        logger != null &&
        (effectiveRule != OverwriteRule.alwaysOverwrite &&
            effectiveRule != OverwriteRule.alwaysSkip &&
            effectiveRule != OverwriteRule.alwaysAppend &&
            effectiveRule != OverwriteRule.alwaysMerge &&
            effectiveRule != OverwriteRule.alwaysPrepend &&
            effectiveRule != OverwriteRule.ifNotExists);

    if (shouldPrompt) {
      final conflict = ansi.red.wrap(ansi.styleBold.wrap('conflict'));
      logger.info('$conflict $filePath');
      final response = logger.prompt(
        ansi.lightYellow.wrap('Overwrite ${p.basename(file.path)}? (Yyna)'),
      );
      effectiveRule = response.toOverwriteRule();
      // If user chose "Always", update the target's global rule
      if (response == 'Y' || response == 'N') {
        _overwriteRule = effectiveRule;
      }
    }

    switch (effectiveRule) {
      case OverwriteRule.alwaysSkip:
      case OverwriteRule.skipOnce:
      case OverwriteRule.ifNotExists:
        logger?.delayed('  ${ansi.yellow.wrap('skipped')} $filePath');
        return GeneratedFile.skipped(path: file.path);
      case OverwriteRule.alwaysOverwrite:
      case OverwriteRule.overwriteOnce:
      case OverwriteRule.appendOnce:
      case OverwriteRule.alwaysAppend:
      case OverwriteRule.alwaysMerge:
      case OverwriteRule.mergeOnce:
      case OverwriteRule.alwaysPrepend:
      case OverwriteRule.prependOnce:
      case OverwriteRule.temporary:
      case null:
        final status =
            effectiveRule == OverwriteRule.alwaysAppend ||
                effectiveRule == OverwriteRule.appendOnce
            ? GeneratedFileStatus.appended
            : effectiveRule == OverwriteRule.alwaysMerge ||
                  effectiveRule == OverwriteRule.mergeOnce
            ? GeneratedFileStatus.merged
            : effectiveRule == OverwriteRule.alwaysPrepend ||
                  effectiveRule == OverwriteRule.prependOnce
            ? GeneratedFileStatus.prepended
            : effectiveRule == OverwriteRule.temporary
            ? GeneratedFileStatus.temporary
            : GeneratedFileStatus.overwritten;

        var finalContents = contents;
        if (status == GeneratedFileStatus.appended) {
          finalContents = [...existingContents, ...contents];
        } else if (status == GeneratedFileStatus.prepended) {
          finalContents = [...contents, ...existingContents];
        } else if (status == GeneratedFileStatus.merged) {
          final merger = Merger.fromPath(file.path);
          finalContents = merger.merge(existingContents, contents);
        }

        await file
            .create(recursive: true)
            .then<File>((_) => file.writeAsBytes(finalContents))
            .whenComplete(() {
              final label = status == GeneratedFileStatus.appended
                  ? ansi.lightBlue.wrap('appended')
                  : status == GeneratedFileStatus.prepended
                  ? ansi.lightBlue.wrap('prepended')
                  : status == GeneratedFileStatus.merged
                  ? ansi.lightBlue.wrap('merged')
                  : status == GeneratedFileStatus.temporary
                  ? ansi.darkGray.wrap('temporary')
                  : ansi.red.wrap('overwritten');
              logger?.delayed('  $label $filePath');
            });

        return status == GeneratedFileStatus.appended
            ? GeneratedFile.appended(path: file.path)
            : status == GeneratedFileStatus.prepended
            ? GeneratedFile.prepended(path: file.path)
            : status == GeneratedFileStatus.merged
            ? GeneratedFile.merged(path: file.path)
            : status == GeneratedFileStatus.temporary
            ? GeneratedFile.temporary(path: file.path)
            : GeneratedFile.overwritten(path: file.path);
    }
  }
}

/// A target for a [Generator].
/// This class knows how to create files given a path and contents.
///
/// See also:
///
/// * [DirectoryGeneratorTarget], a [GeneratorTarget] based on a provided
/// [Directory].
// ignore: one_member_abstracts
abstract class GeneratorTarget {
  /// Create a file at the given path with the given contents.
  Future<GeneratedFile> createFile(
    String path,
    List<int> contents, {
    Logger? logger,
    OverwriteRule? overwriteRule,
  });
}

/// {@template template_file}
/// This class represents a file in a generator template.
/// The contents should be text and may contain mustache
/// variables that can be substituted (`{{myVar}}`).
/// {@endtemplate}
class TemplateFile {
  /// {@macro template_file}
  TemplateFile(String path, String content)
    : this.fromBytes(path, utf8.encode(content));

  /// {@macro template_file}
  TemplateFile.fromBytes(this.path, this.content);

  /// The template file path.
  final String path;

  /// The template file content.
  final List<int> content;

  /// Performs a substitution on the [path] based on the incoming [parameters].
  Future<Set<FileContents>> runSubstitution(
    Map<String, dynamic> parameters,
    Map<String, List<int>> partials, {
    FutureOr<String> Function(String variable)? onMissingVariable,
    AiRenderOptions? aiOptions,
  }) async {
    var filePath = path.replaceAll(r'\', '/');
    if (_loopRegExp().hasMatch(filePath)) {
      final matches = _loopKeyRegExp.allMatches(filePath);

      for (final match in matches) {
        final key = match.group(1);
        if (key == null || _lambdas.hasMatch(key)) continue;
        if (parameters[key] is! Iterable) continue;
        final value = _loopValueRegExp(key).firstMatch(filePath)![1];
        if (value == '.') {
          filePath = filePath.replaceFirst(_loopRegExp(key), '{{$key}}');
        } else {
          final inner = _loopInnerRegExp(key).firstMatch(filePath)![1];
          final target = inner!.replaceFirst(
            _loopValueReplaceRegExp,
            '{{$key.$value}}',
          );
          filePath = filePath.replaceFirst(_loopRegExp(key), target);
        }
      }

      final fileContents = <FileContents>{};
      final filteredParameters = {...parameters}
        ..removeWhere((key, value) => value is List && value.isEmpty);
      final filteredParameterKeys = [
        ...filteredParameters.keys.where(
          (key) => filteredParameters[key] is List,
        ),
      ];

      final permutations = _Permutations<dynamic>([
        ...filteredParameters.entries
            .where((entry) => entry.value is List)
            .map((entry) => entry.value as List),
      ]).generate();
      for (final permutation in permutations) {
        final param = Map<String, dynamic>.of(parameters);
        for (var i = 0; i < permutation.length; i++) {
          param.addAll(<String, dynamic>{
            filteredParameterKeys[i]: permutation[i],
          });
        }
        final newPath = await filePath.render(
          param,
          onMissingVariable: onMissingVariable,
        );
        final newContents = await TemplateFile(newPath, utf8.decode(content))
            ._createContent(
              parameters..addAll(param),
              partials,
              onMissingVariable: onMissingVariable,
              aiOptions: aiOptions?.copyWith(relativePath: path),
            );
        fileContents.add(FileContents(_stripMustacheExt(newPath), newContents));
      }

      return fileContents;
    } else {
      final newPath = await filePath.render(
        parameters,
        onMissingVariable: onMissingVariable,
      );
      final newContents = await _createContent(
        parameters,
        partials,
        onMissingVariable: onMissingVariable,
        aiOptions: aiOptions?.copyWith(relativePath: path),
      );
      return {FileContents(_stripMustacheExt(newPath), newContents)};
    }
  }

  Future<List<int>> _createContent(
    Map<String, dynamic> vars,
    Map<String, List<int>> partials, {
    FutureOr<String> Function(String variable)? onMissingVariable,
    AiRenderOptions? aiOptions,
  }) async {
    try {
      var decoded = utf8.decode(content);
      if (path.endsWith('.dart')) {
        decoded = preprocessPlaceholderDart(decoded);
      }
      if (!decoded.contains(_delimiterRegExp)) return content;
      return await decoded.renderBytes(
        vars,
        partialsResolver: (missingPartial) {
          final partialName = missingPartial.partialName;
          final content = partials[partialName];
          return content != null ? utf8.decode(content) : null;
        },
        onMissingVariable: onMissingVariable,
        aiOptions: aiOptions,
      );
    } on Exception {
      return content;
    }
  }
}

/// {@template file_contents}
/// A representation of the contents for a specific file.
/// {@endtemplate}
@immutable
class FileContents {
  /// {@macro file_contents}
  const FileContents(this.path, this.content);

  /// The file path.
  final String path;

  /// The contents of the file.
  final List<int> content;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    final listEquals = const DeepCollectionEquality().equals;

    return other is FileContents &&
        other.path == path &&
        listEquals(other.content, content);
  }

  @override
  int get hashCode => path.hashCode ^ content.length.hashCode;
}

class _Permutations<T> {
  _Permutations(this.elements);
  final List<List<T>> elements;

  List<List<T>> generate() {
    final perms = <List<T>>[];
    _generatePermutations(elements, perms, 0, []);
    return perms;
  }

  void _generatePermutations(
    List<List<T>> lists,
    List<List<T>> result,
    int depth,
    List<T> current,
  ) {
    if (depth == lists.length) {
      result.add(current);
      return;
    }

    for (var i = 0; i < lists[depth].length; i++) {
      _generatePermutations(lists, result, depth + 1, [
        ...current,
        lists[depth][i],
      ]);
    }
  }
}

class _FileWithVars {
  const _FileWithVars(this.file, this.vars);
  final TemplateFile file;
  final Map<String, dynamic> vars;
}

extension on FileConflictResolution {
  OverwriteRule? toOverwriteRule() {
    switch (this) {
      case FileConflictResolution.overwrite:
        return OverwriteRule.alwaysOverwrite;
      case FileConflictResolution.skip:
        return OverwriteRule.alwaysSkip;
      case FileConflictResolution.append:
        return OverwriteRule.alwaysAppend;
      case FileConflictResolution.prompt:
        return null;
    }
  }
}

extension on String {
  OverwriteRule toOverwriteRule() {
    switch (this) {
      case 'n':
        return OverwriteRule.skipOnce;
      case 'a':
        return OverwriteRule.appendOnce;
      case 'o':
        return OverwriteRule.overwriteOnce;
      case 'Y':
        return OverwriteRule.alwaysOverwrite;
      case 'y':
      default:
        return OverwriteRule.overwriteOnce;
    }
  }
}

extension on HookFile {
  Directory get directory => File(path).parent;

  Directory get buildDirectory {
    return Directory(
      p.join(
        directory.path,
        'build',
        'hooks',
        p.basenameWithoutExtension(path),
      ),
    );
  }

  File intermediate(String checksum) {
    return File(
      p.join(
        buildDirectory.path,
        '${p.basenameWithoutExtension(path)}_$checksum.dart',
      ),
    );
  }

  File module(String checksum) {
    final extension = _isAotCompiled ? 'aot' : 'dill';
    return File(
      p.join(
        buildDirectory.path,
        '${p.basenameWithoutExtension(path)}_$checksum.$extension',
      ),
    );
  }
}
