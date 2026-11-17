import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// A pub package: its name, whether it runs on `flutter test`, and the
/// import graph that says which tests can execute which library.
class Project {
  final String root;
  final String name;
  final bool isFlutter;

  /// The packages it reaches by path, its own `path:` and theirs, by name:
  /// an app's domain package, or menu_engine's `../profiles_domain`.
  final Map<String, String> pathPackages = {};

  /// Each package's `lib/`, relative to [root].
  final Map<String, String> _libs = {};
  final Map<String, Set<String>> _edges = {};
  final Map<String, String> _contents = {};

  Project._(this.root, this.name, this.isFlutter);

  static Project at(String root) {
    final pubspec = File(p.join(root, 'pubspec.yaml')).readAsStringSync();
    final name = RegExp(r'^name:\s*([A-Za-z0-9_]+)', multiLine: true).firstMatch(pubspec)?.group(1) ?? '';
    final flutter = RegExp(r'sdk:\s*flutter\b').hasMatch(pubspec);
    final project = Project._(p.normalize(p.absolute(root)), name, flutter);
    project._libs[name] = 'lib';
    project._readPackageConfig();
    project._scan();
    return project;
  }

  /// The nearest directory above [path] that holds a pubspec.yaml.
  static String rootOf(String path) {
    var dir = p.normalize(p.absolute(FileSystemEntity.isDirectorySync(path) ? path : p.dirname(path)));
    while (true) {
      if (File(p.join(dir, 'pubspec.yaml')).existsSync()) return dir;
      final up = p.dirname(dir);
      if (up == dir) throw StateError('no pubspec.yaml above $path');
      dir = up;
    }
  }

  /// Pub writes a path package's rootUri relative to `.dart_tool/`, and a
  /// hosted or SDK package's as a `file:` URI.
  void _readPackageConfig() {
    final config = File(p.join(root, '.dart_tool', 'package_config.json'));
    if (!config.existsSync()) return;
    final packages = (jsonDecode(config.readAsStringSync()) as Map)['packages'] as List;
    for (final entry in packages.cast<Map>()) {
      final uri = '${entry['rootUri']}';
      if (Uri.parse(uri).hasScheme) continue;
      final dir = p.normalize(p.join(root, '.dart_tool', uri));
      if (dir == root) continue;
      final pkg = '${entry['name']}';
      pathPackages[pkg] = dir;
      _libs[pkg] = relative(p.join(dir, 'lib'));
    }
  }

  String relative(String path) => p.posix.joinAll(p.split(p.relative(p.absolute(path), from: root)));

  /// The packages a coverage run must report when a file of [rels] is not in
  /// this one, since a runner reports only its own by default; else null.
  List<String>? coverPackagesFor(List<String> rels) {
    final owners = {
      for (final rel in rels) _libs.entries.where((e) => p.posix.isWithin(e.value, rel)).firstOrNull?.key ?? name,
    };
    return owners.difference({name}).isEmpty ? null : (owners.toList()..sort());
  }

  /// The directories a working copy needs: the package, and each package it
  /// reaches by path that is not inside it.
  List<String> get trees => [
        root,
        for (final dir in pathPackages.values) if (!p.isWithin(root, dir)) dir,
      ];

  /// Whether [rel] lies in the package or in one it reaches by path.
  bool holds(String rel) {
    final abs = p.normalize(p.join(root, rel));
    return trees.any((t) => p.isWithin(t, abs));
  }

  List<String> get testFiles =>
      _contents.keys.where((f) => f.startsWith('test/') && f.endsWith('_test.dart')).toList()..sort();

  List<String> get libFiles => _contents.keys.where((f) => f.startsWith('lib/')).toList()..sort();

  static final _directive = RegExp(r'''^\s*(?:import|export|part)\s+((?:[^;]|\n)*?);''', multiLine: true);
  static final _uri = RegExp(r'''['"]([^'"]+)['"]''');

  void _scan() {
    final dirs = [
      for (final top in ['lib', 'test', 'bin']) p.join(root, top),
      for (final pkg in pathPackages.keys) p.join(root, _libs[pkg]!),
    ];
    for (final dir in dirs.map(Directory.new)) {
      if (!dir.existsSync()) continue;
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final rel = relative(entity.path);
        final text = entity.readAsStringSync();
        _contents[rel] = text;
        final targets = <String>{};
        for (final m in _directive.allMatches(text)) {
          for (final u in _uri.allMatches(m.group(1)!)) {
            final resolved = _resolve(rel, u.group(1)!);
            if (resolved != null) targets.add(resolved);
          }
        }
        _edges[rel] = targets;
      }
    }
  }

  String? _resolve(String from, String uri) {
    if (uri.startsWith('dart:')) return null;
    if (uri.startsWith('package:')) {
      final slash = uri.indexOf('/');
      final lib = slash < 0 ? null : _libs[uri.substring('package:'.length, slash)];
      if (lib == null) return null;
      return p.posix.normalize(p.posix.join(lib, uri.substring(slash + 1)));
    }
    if (uri.contains(':')) return null;
    return p.posix.normalize(p.posix.join(p.posix.dirname(from), uri));
  }
  Set<String> closure(String file) {
    final seen = <String>{file};
    final stack = [file];
    while (stack.isNotEmpty) {
      final next = _edges[stack.removeLast()] ?? const {};
      for (final t in next) {
        if (seen.add(t)) stack.add(t);
      }
    }
    return seen;
  }

  /// Tests whose import closure holds [file]: the only tests that can run it.
  List<String> testsReaching(String file) {
    final target = relative(p.isAbsolute(file) ? file : p.join(root, file));
    return testFiles.where((t) => closure(t).contains(target)).toList();
  }

  /// Hash of every file a test reaches, so its coverage is reused only while
  /// none of them changed.
  String closureHash(String test) {
    final files = closure(test).toList()..sort();
    final sink = StringBuffer();
    for (final f in files) {
      sink
        ..write(f)
        ..write('\u0000')
        ..write(_contents[f] ?? '')
        ..write('\u0000');
    }
    return sha1.convert(utf8.encode(sink.toString())).toString();
  }
}
