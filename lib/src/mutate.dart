import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'compile_check.dart';
import 'edn.dart';
import 'journal.dart';
import 'proc.dart';
import 'project.dart';
import 'sites.dart';
import 'units.dart';
import 'verdict.dart';
import 'workers.dart';

class MutateOptions {
  List<String> files = [];
  OperatorSet set = OperatorSet.dart;
  int workers = Workers.defaultCount();
  double timeoutFactor = 10;
  int minTimeoutMs = 2000;
  bool mutateAll = false;
  bool scan = false;
  bool compileCheck = true;
  Set<int>? lines;
  String? testCommand;
  List<String>? tests;
  int warning = 50;
  bool verbose = false;
}

/// Outcome of one site: `killed`, `nocompile` and `timeout` all count as
/// killed (mutator: a failing or hanging run kills); `survived`;
/// `noresult` (twice no verdict: a stuck run, or one killed from outside),
/// neither; `uncovered` (no test executes the line, so it is not run).
class Outcome {
  final Site site;
  final String status;
  final bool carried;
  final List<String> tests;
  final int ms;
  Outcome(this.site, this.status, {this.carried = false, this.tests = const [], this.ms = 0});

  bool get killed => killedStatuses.contains(status);
}

String _unitHash(Site s, String source) =>
    sha1.convert(utf8.encode(s.unit?.text ?? source)).toString().substring(0, 16);

Future<int> runMutate(MutateOptions o, {void Function(String) out = print}) async {
  // Tests named from here may be another package's: one that depends on the
  // file's own by path, as the app's tests run its domain package's rules.
  final named = o.tests?.where((t) => File(t).existsSync()).firstOrNull;
  final root = Project.rootOf(named ?? o.files.first);
  final project = Project.at(root);
  final rels = [for (final f in o.files) project.relative(f)];
  for (final rel in rels) {
    if (!project.holds(rel)) {
      throw FormatException('$rel is not in $root nor in a package it reaches by path, so its tests cannot run it');
    }
  }
  final owners = {for (final rel in rels) project.packageOf(rel)};
  final coverPackages = owners.length == 1 && owners.single == project.name ? null : (owners.toList()..sort());
  final parsed = <String, ParsedFile>{};
  final sites = <String, List<Site>>{};
  for (final rel in rels) {
    final source = File(p.join(root, rel)).readAsStringSync();
    parsed[rel] = parseFile(source, rel);
    sites[rel] = discoverSites(parsed[rel]!, set: o.set);
  }
  if (o.scan) {
    for (final rel in rels) {
      out(formatScan(rel, sites[rel]!, o.warning));
    }
    return 0;
  }

  final tests = o.tests == null
      ? ({for (final rel in rels) ...project.testsReaching(rel)}.toList()..sort())
      : [for (final t in o.tests!) File(t).existsSync() ? project.relative(t) : t];
  final workers = await Workers.prepare(project, o.workers);
  final (routing, failures) =
      await collectRouting(project, tests, workers, custom: o.testCommand, coverPackages: coverPackages, log: out);
  if (failures.isNotEmpty) {
    _failedInCopy(out, project, [for (final f in failures) (f.test, f.tail)]);
    return 2;
  }

  final check = o.compileCheck ? CompileCheck.forTrees(project.trees) : null;
  var lock = Future<void>.value();
  Future<bool> breaks(String abs, String mutated) {
    final c = Completer<bool>();
    lock = lock.then((_) async {
      try {
        c.complete(await check!.breaks(abs, mutated));
      } catch (_) {
        c.complete(false);
      }
    });
    return c.future;
  }

  var anySurvivor = false;
  var anyWithout = false;
  try {
    for (final rel in rels) {
      final file = parsed[rel]!;
      final source = file.source;
      final abs = p.join(root, rel);
      final journal = Journal.open(p.join(root, '.qualidade', 'mutate', '${rel.replaceAll('/', '__')}.jsonl'));
      final outcomes = <Outcome>[];
      final toRun = <(Site, List<String>)>[];
      for (final site in sites[rel]!) {
        final covering = routing.testsFor(site);
        if (covering.isEmpty) {
          outcomes.add(Outcome(site, 'uncovered'));
          continue;
        }
        if (o.lines != null && !o.lines!.contains(site.line)) continue;
        final prior = journal.records[site.id];
        final hash = _unitHash(site, source);
        if (shouldRun(prior, hash, currentRun: journal.run, resumed: journal.resumed, mutateAll: o.mutateAll)) {
          toRun.add((site, covering));
        } else {
          outcomes.add(Outcome(site, prior!.status, carried: true, tests: prior.tests, ms: prior.ms));
        }
      }
      final uncovered = outcomes.where((x) => x.status == 'uncovered').length;
      out('');
      out('Mutation run: $rel');
      out('Total mutation sites: ${sites[rel]!.length}  covered: ${sites[rel]!.length - uncovered}  uncovered: $uncovered');
      out('Carried from earlier runs: ${outcomes.length - uncovered}${journal.resumed ? ' (resuming an interrupted run)' : ''}'
          '  to run now: ${toRun.length}  workers: ${workers.dirs.length}');
      if (sites[rel]!.length > o.warning) out('Warning: ${sites[rel]!.length} mutation sites exceeds threshold ${o.warning}.');

      var budget = Duration.zero;
      if (toRun.isNotEmpty) {
        final used = {for (final (_, covering) in toRun) ...covering}.toList()..sort();
        final base = await _baseline(project, workers, used, o.testCommand, out);
        if (base == null) {
          journal.finish();
          return 2;
        }
        budget = Duration(milliseconds: math.max(o.minTimeoutMs, (base.inMilliseconds * o.timeoutFactor).round()));
        out('Baseline: ${used.length} test file${used.length == 1 ? '' : 's'} passed together in '
            '${(base.inMilliseconds / 1000).toStringAsFixed(1)}s in a working copy; a mutant may take ${budget.inSeconds}s');
      }

      var n = 0;
      await pool(toRun, workers.dirs.length, (job, lane) async {
        final (site, covering) = job;
        final mutated = site.apply(source);
        final watch = Stopwatch()..start();
        String status;
        if (check != null && await breaks(abs, mutated)) {
          status = 'nocompile';
        } else {
          final target = File(p.join(workers.dirs[lane], rel));
          final TestProgress progress;
          (status, progress, _) = await _judged(
              project,
              workers,
              lane,
              testCommand(project, covering, failFast: true, json: true, custom: o.testCommand),
              budget,
              write: () => target.writeAsStringSync(mutated),
              restore: () => target.writeAsStringSync(source),
              say: (why) => out('  $rel:${site.line} ${site.description}: $why'));
          if (o.verbose && status == 'killed') out(progress.failed.map((f) => '  $f').join('\n'));
        }
        final ms = watch.elapsedMilliseconds;
        journal.record(JournalRecord(id: site.id, status: status, hash: _unitHash(site, source), run: journal.run, ms: ms, tests: covering));
        outcomes.add(Outcome(site, status, tests: covering, ms: ms));
        n++;
        out('[$n/${toRun.length}] ${status.padRight(9)} $rel:${site.line}  ${site.category} ${site.description}  '
            '${_owner(site)}  ${covering.length} test${covering.length == 1 ? '' : 's'} ${(ms / 1000).toStringAsFixed(1)}s');
      });
      if (check != null) await check.restore(abs);
      journal.finish();
      outcomes.sort((a, b) => a.site.start.compareTo(b.site.start));
      out(formatMutationReport(rel, outcomes, source));
      writeMutationEdn(root, rel, file, outcomes);
      if (outcomes.any((x) => x.status == 'survived')) anySurvivor = true;
      if (outcomes.any((x) => x.status == 'noresult')) anyWithout = true;
    }
  } finally {
    await check?.dispose();
  }
  return anySurvivor ? 3 : (anyWithout ? 4 : 0);
}

/// A run's verdict. A run that gives none (stuck before any test ran, or
/// killed from outside) is run once more in a new copy of the package
/// before it is reported as no result.
Future<(String, TestProgress, RunResult)> _judged(
    Project project, Workers workers, int lane, List<String> cmd, Duration budget,
    {void Function()? write, void Function()? restore, required void Function(String) say}) async {
  for (var attempt = 1;; attempt++) {
    write?.call();
    final progress = TestProgress(workers.dirs[lane]);
    final r = await runTimed(cmd, workers.dirs[lane], budget, onLine: progress.add);
    restore?.call();
    final status = judge(r, progress);
    if (status != 'noresult' || attempt == 2) return (status, progress, r);
    say(r.timedOut
        ? 'no test ran in ${budget.inSeconds}s; again in a new copy'
        : 'the run exited ${r.exitCode} with no verdict; again in a new copy');
    await workers.renew(project, lane);
  }
}

/// The tests a file's mutants will use, run together on the code as written
/// in a working copy, as a mutant's run goes: how long they take is what a
/// mutant is measured against. Null, said why, when they give no pass.
Future<Duration?> _baseline(
    Project project, Workers workers, List<String> tests, String? custom, void Function(String) out) async {
  final (status, progress, r) = await _judged(
      project, workers, 0, testCommand(project, tests, json: true, custom: custom), coverageTimeout,
      say: (why) => out('  baseline: $why'));
  if (status == 'survived') return r.elapsed;
  if (status == 'killed') {
    _failedInCopy(out, project, [for (final f in progress.failed) (f, '')]);
  } else {
    out('Baseline gave no verdict within ${coverageTimeout.inSeconds}s: a run stuck before any test ran, '
        'one killed from outside, or a test that never ends.');
  }
  return null;
}

/// Tests run in qd's working copies, which hold the package and the
/// packages it reaches by path, alone.
void _failedInCopy(void Function(String) out, Project project, List<(String, String)> failures) {
  out("Baseline failed in qd's working copy, which holds ${project.trees.join(' and ')} alone: these tests fail "
      'there on the code as written, so no mutant can be judged by them. A test that reads a file outside the package '
      'fails only there; leave it out with --tests.');
  for (final (test, detail) in failures) {
    out('  $test');
    if (detail.isNotEmpty) out(detail);
  }
}

String _owner(Site s) {
  final u = s.unit;
  if (u == null) return '(top level)';
  final dot = u.namespace.lastIndexOf('.');
  final last = u.namespace.substring(dot + 1);
  final isType = last.isNotEmpty && last[0] == last[0].toUpperCase() && last[0] != '_';
  return isType && !u.name.startsWith('$last.') ? '$last.${u.name}' : u.name;
}

String formatScan(String rel, List<Site> sites, int warning) {
  final b = StringBuffer()
    ..writeln('Mutation scan: $rel')
    ..writeln('Total mutation sites: ${sites.length}');
  final byCat = <String, int>{};
  for (final s in sites) {
    byCat[s.category] = (byCat[s.category] ?? 0) + 1;
  }
  for (final e in byCat.entries.toList()..sort((a, b) => a.key.compareTo(b.key))) {
    b.writeln('  ${e.key.padRight(12)} ${e.value}');
  }
  if (sites.length > warning) b.writeln('Warning: ${sites.length} mutation sites exceeds threshold $warning.');
  return b.toString().trimRight();
}

String formatMutationReport(String rel, List<Outcome> outcomes, String source) {
  final lines = const LineSplitter().convert(source);
  int count(Iterable<Outcome> of, String status) => of.where((o) => o.status == status).length;
  final killed = outcomes.where((o) => o.killed).toList();
  final survived = outcomes.where((o) => o.status == 'survived').toList();
  final noResult = outcomes.where((o) => o.status == 'noresult').toList();
  final uncovered = outcomes.where((o) => o.status == 'uncovered').toList();
  final b = StringBuffer()
    ..writeln()
    ..writeln('Mutation Report  $rel')
    ..writeln('===============')
    ..writeln('Killed: ${killed.length} (by a test: ${count(killed, 'killed')}, '
        'does not compile: ${count(killed, 'nocompile')}, timeout: ${count(killed, 'timeout')})')
    ..writeln('Survived: ${survived.length}')
    ..writeln('No result: ${noResult.length}')
    ..writeln('Uncovered: ${uncovered.length}');
  final judged = killed.length + survived.length;
  if (judged > 0) b.writeln('Score killed/(killed+survived): ${(100 * killed.length / judged).toStringAsFixed(1)}%');
  b
    ..writeln()
    ..writeln('${'operator'.padRight(12)} ${'sites'.padLeft(5)} ${'killed'.padLeft(6)} ${'nocomp'.padLeft(6)} '
        '${'survived'.padLeft(8)} ${'noresult'.padLeft(8)} ${'uncov'.padLeft(5)}');
  final cats = outcomes.map((o) => o.site.category).toSet().toList()..sort();
  for (final c in cats) {
    final of = outcomes.where((o) => o.site.category == c);
    b.writeln('${c.padRight(12)} ${'${of.length}'.padLeft(5)} ${'${of.where((o) => o.killed).length}'.padLeft(6)} '
        '${'${count(of, 'nocompile')}'.padLeft(6)} ${'${count(of, 'survived')}'.padLeft(8)} '
        '${'${count(of, 'noresult')}'.padLeft(8)} ${'${count(of, 'uncovered')}'.padLeft(5)}');
  }
  void list(String title, List<Outcome> items) {
    if (items.isEmpty) return;
    b
      ..writeln()
      ..writeln(title);
    for (final o in items) {
      final s = o.site;
      b.writeln('  $rel:${s.line}  ${_owner(s)}  ${s.category} ${s.description}');
      b.writeln('      | ${lines[s.line - 1].trim()}');
    }
  }

  list('Survivors (a test passes with this change):', survived);
  list('No result (twice no verdict: stuck before any test ran, or killed from outside; run them again):', noResult);
  list('Uncovered (no test runs this line):', uncovered);
  return b.toString().trimRight();
}

/// `.metrics/mutate/<namespace>.edn`, mutator's snapshot that uml-viewer reads.
void writeMutationEdn(String root, String rel, ParsedFile file, List<Outcome> outcomes) {
  final byNs = <String, List<Unit>>{};
  for (final u in file.units) {
    byNs.putIfAbsent(u.namespace, () => []).add(u);
  }
  final stamp = DateTime.now().toIso8601String().split('.').first;
  for (final entry in byNs.entries) {
    final forms = <String>[];
    final results = <String>[];
    for (final u in entry.value) {
      final mine = outcomes.where((o) => identical(o.site.unit, u)).toList();
      final hash = sha1.convert(utf8.encode(u.text)).toString().substring(0, 16);
      forms.add('{:id ${ednString(u.formId)} :kind "${u.private ? 'defn-' : 'defn'}" :file ${ednString(rel)} '
          ':line ${u.startLine} :end-line ${u.endLine} :hash "$hash" '
          ':killed ${mine.where((o) => o.killed).length} :survived ${mine.where((o) => o.status == 'survived').length} '
          ':uncovered ${mine.where((o) => o.status == 'uncovered').length} :sites ${mine.length}}');
      for (final o in mine) {
        if (o.status == 'uncovered' || o.status == 'noresult') continue;
        results.add('${ednString(o.site.id)} ${o.killed ? ':killed' : ':survived'}');
      }
    }
    final text = '{:version 1 :tested-at "$stamp" :source ${ednString(rel)} :namespace ${ednString(entry.key)} '
        ':outcomes {${results.join(' ')}} :forms [${forms.join(' ')}]}\n';
    final path = File(p.join(root, '.metrics', 'mutate', '${entry.key}.edn'));
    path.parent.createSync(recursive: true);
    path.writeAsStringSync(text);
  }
}
