import 'dart:io';

import 'package:path/path.dart' as p;

import 'crap.dart';
import 'dry.dart';
import 'lcov.dart';
import 'proc.dart';
import 'project.dart';
import 'units.dart';
import 'workers.dart';

bool _generated(String rel) =>
    rel.endsWith('.g.dart') || rel.endsWith('.freezed.dart') || rel.endsWith('.mocks.dart') || rel.endsWith('.pb.dart');

/// Source files the arguments name: a file, a directory, or (crap4go's
/// module filter) a path fragment. No argument means all of `lib/`.
List<String> selectSources(Project project, List<String> args) {
  final all = project.libFiles.where((f) => !_generated(f)).toList();
  if (args.isEmpty) return all;
  final out = <String>{};
  for (final a in args) {
    final abs = p.normalize(p.absolute(a));
    if (File(abs).existsSync()) {
      out.add(project.relative(abs));
    } else if (Directory(abs).existsSync()) {
      final rel = project.relative(abs);
      out.addAll(all.where((f) => f.startsWith(rel == '.' ? '' : '$rel/')));
    } else {
      out.addAll(all.where((f) => f.contains(a)));
    }
  }
  return out.toList()..sort();
}

class CrapOptions {
  List<String> args = [];
  String? lcov;
  bool noCoverage = false;
  bool fromCache = false;
  String? testCommand;
  double? threshold;
}

Future<int> runCrap(CrapOptions o, {void Function(String) out = print}) async {
  final project = Project.at(Project.rootOf(o.args.isEmpty ? '.' : o.args.first));
  final files = selectSources(project, o.args);
  Lcov? cov;
  if (o.lcov != null) {
    cov = Lcov.load(o.lcov!) ?? (throw StateError('no LCOV at ${o.lcov}'));
  } else if (!o.noCoverage) {
    final tests = {for (final f in files) ...project.testsReaching(f)}.toList()..sort();
    if (o.fromCache) {
      final workers = Workers([]);
      final (routing, _) = await collectRouting(project, tests, workers, custom: o.testCommand);
      cov = Lcov({});
      for (final entry in routing.byTest.values) {
        for (final f in entry.$1.files.values) {
          final into = cov.files.putIfAbsent(f.path, () => FileCoverage(f.path));
          f.lines.forEach((l, h) => into.lines[l] = (into.lines[l] ?? 0) + h);
        }
      }
    } else {
      // Only a test that imports a file can execute it, so the tests that
      // reach the selected files give the same coverage as the whole suite.
      final path = p.join(project.root, '.qualidade', 'crap', 'lcov.info');
      Directory(p.dirname(path)).createSync(recursive: true);
      if (File(path).existsSync()) File(path).deleteSync();
      out('Coverage: running ${tests.length} tests that reach ${files.length} files');
      final r = await runTimed(testCommand(project, tests, coveragePath: path, custom: o.testCommand), project.root, null);
      if (r.exitCode != 0) {
        out('Tests failed (exit ${r.exitCode}); coverage is what ran:\n${r.failed.isEmpty ? r.tail : r.failed.join('\n')}');
      }
      cov = Lcov.load(path) ?? Lcov({});
    }
  }
  final entries = <CrapEntry>[];
  for (final f in files) {
    for (final u in unitsOf(File(p.join(project.root, f)).readAsStringSync(), f)) {
      entries.add(CrapEntry(
        name: u.name,
        namespace: u.namespace,
        complexity: u.complexity,
        coverage: cov?.percentFor(f, u.startLine, u.endLine),
        file: f,
        line: u.startLine,
      ));
    }
  }
  final sorted = sortEntries(entries);
  out(formatCrapReport(sorted));
  final edn = File(p.join(project.root, '.metrics', 'crap.edn'));
  edn.parent.createSync(recursive: true);
  edn.writeAsStringSync(renderCrapEdn(sorted));
  final worst = sorted.isEmpty ? null : sorted.first.crap;
  if (o.threshold != null && worst != null && worst > o.threshold!) return 2;
  return 0;
}

class DryOptions {
  List<String> args = [];
  double threshold = 0.82;
  int minLines = 4;
  int minNodes = 20;
  bool dry4go = false;
  bool edn = false;
}

int runDry(DryOptions o, {void Function(String) out = print}) {
  final project = Project.at(Project.rootOf(o.args.isEmpty ? '.' : o.args.first));
  final files = selectSources(project, o.args);
  final entries = <DryEntry>[];
  for (final f in files) {
    entries.addAll(dryEntries(File(p.join(project.root, f)).readAsStringSync(), f,
        minLines: o.minLines, minNodes: o.minNodes, dry4go: o.dry4go));
  }
  final found = findDuplicates(entries, threshold: o.threshold);
  final edn = renderDryEdn(found);
  final path = File(p.join(project.root, '.metrics', 'dry.edn'));
  path.parent.createSync(recursive: true);
  path.writeAsStringSync(edn);
  out(o.edn ? edn : formatDryText(found).trimRight());
  return 0;
}
