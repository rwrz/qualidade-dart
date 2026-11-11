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
  final Map<String, Set<String>> _edges = {};
  final Map<String, String> _contents = {};

  Project._(this.root, this.name, this.isFlutter);

  static Project at(String root) {
    final pubspec = File(p.join(root, 'pubspec.yaml')).readAsStringSync();
    final name = RegExp(r'^name:\s*([A-Za-z0-9_]+)', multiLine: true).firstMatch(pubspec)?.group(1) ?? '';
    final flutter = RegExp(r'sdk:\s*flutter\b').hasMatch(pubspec);
    final project = Project._(p.normalize(p.absolute(root)), name, flutter);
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

  String relative(String path) => p.posix.joinAll(p.split(p.relative(p.absolute(path), from: root)));

  List<String> get testFiles =>
      _contents.keys.where((f) => f.startsWith('test/') && f.endsWith('_test.dart')).toList()..sort();

  List<String> get libFiles => _contents.keys.where((f) => f.startsWith('lib/')).toList()..sort();

  static final _directive = RegExp(r'''^\s*(?:import|export|part)\s+((?:[^;]|\n)*?);''', multiLine: true);
  static final _uri = RegExp(r'''['"]([^'"]+)['"]''');

  void _scan() {
    for (final top in ['lib', 'test', 'bin']) {
      final dir = Directory(p.join(root, top));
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
      final prefix = 'package:$name/';
      if (!uri.startsWith(prefix)) return null;
      return 'lib/${uri.substring(prefix.length)}';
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
