import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'lcov.dart';
import 'proc.dart';
import 'project.dart';
import 'routing.dart';

/// Private copies of the project. Mutants are written there, never in the
/// tree being measured, so an interrupted run leaves nothing to restore.
class Workers {
  /// The package in each copy: where its tests run.
  final List<String> dirs;

  /// What each copy holds: the package and the packages it reaches by path
  /// outside it, at the places they hold relative to each other, since pub
  /// and `package_config.json` name them by relative path.
  final List<String> _lanes;

  Workers(this.dirs, [List<String>? lanes]) : _lanes = lanes ?? dirs;

  static int defaultCount() => math.max(1, math.min(4, Platform.numberOfProcessors ~/ 2));

  /// Where the copies of the package at [root] live.
  static String homeFor(String root) => p.join(Directory.systemTemp.path, 'qualidade-dart-work',
      sha1.convert(utf8.encode(p.normalize(p.absolute(root)))).toString().substring(0, 12));

  static Future<Workers> prepare(Project project, int count) async {
    final home = homeFor(project.root);
    final lanes = [for (var i = 1; i <= count; i++) p.join(home, 'w$i')];
    await Future.wait(lanes.map((d) => _copy(project, d)));
    final at = p.relative(project.root, from: _base(project));
    return Workers([for (final lane in lanes) p.normalize(p.join(lane, at))], lanes);
  }

  /// The nearest directory that holds every tree a copy needs.
  static String _base(Project project) {
    var base = project.root;
    for (final tree in project.trees) {
      while (base != tree && !p.isWithin(base, tree)) {
        base = p.dirname(base);
      }
    }
    return base;
  }

  static Future<void> _copy(Project project, String lane) async {
    final base = _base(project);
    for (final tree in project.trees) {
      final dir = p.normalize(p.join(lane, p.relative(tree, from: base)));
      Directory(dir).createSync(recursive: true);
      final r = await Process.run('rsync', [
        '-a',
        '--delete',
        '--exclude=/.qualidade',
        '--exclude=/.metrics',
        '--exclude=/build',
        '--exclude=/coverage',
        '--exclude=/.git',
        '$tree/',
        '$dir/',
      ]);
      if (r.exitCode != 0) throw StateError('rsync into $dir failed: ${r.stderr}');
    }
  }

  /// A new copy for [lane]: what a stuck run left in the old one (its kernel
  /// cache under `build/`, its `.dart_tool`) goes with it.
  Future<void> renew(Project project, int lane) async {
    Directory(_lanes[lane]).deleteSync(recursive: true);
    await _copy(project, _lanes[lane]);
  }
}

/// Runs [job] over [items] with one lane per worker; lane `i` owns `dirs[i]`.
Future<void> pool<T>(List<T> items, int lanes, Future<void> Function(T item, int lane) job) async {
  var next = 0;
  Future<void> lane(int i) async {
    while (next < items.length) {
      final item = items[next++];
      await job(item, i);
    }
  }

  await Future.wait([for (var i = 0; i < math.min(lanes, items.length); i++) lane(i)]);
}

/// [json] asks for the runner's JSON reporter, the only place it says
/// whether it reached a verdict; with [custom], `--reporter json` goes right
/// before the tests. [coverPackages] names the packages to report coverage
/// of when it is not the one the tests are in: by default the runner reports
/// only that one.
List<String> testCommand(Project project, List<String> tests,
    {String? coveragePath, bool failFast = false, bool json = false, String? custom, List<String>? coverPackages}) {
  if (custom != null) {
    var cmd = custom.replaceAll('{coverage}', coveragePath ?? '');
    final args = [if (json) '--reporter json', ...tests].join(' ');
    cmd = cmd.contains('{tests}') ? cmd.replaceAll('{tests}', args) : '$cmd $args';
    return ['/bin/sh', '-c', cmd];
  }
  return [
    if (project.isFlutter) ...['flutter', 'test', '--no-pub'] else ...['dart', 'test'],
    if (coveragePath != null && project.isFlutter) '--coverage',
    if (coveragePath != null) '--coverage-path=$coveragePath',
    // Dart's VM gives no line record to `return 30;`; branch records say
    // whether its block ran.
    if (coveragePath != null) '--branch-coverage',
    if (coveragePath != null && coverPackages != null) '--coverage-package=^(${coverPackages.join('|')})\$',
    if (failFast) '--fail-fast',
    if (json) ...['--reporter', 'json'],
    ...tests,
  ];
}

class CoverageFailure {
  final String test;
  final String tail;
  CoverageFailure(this.test, this.tail);
}

/// A coverage run longer than this is treated as stuck.
Duration coverageTimeout = const Duration(minutes: 8);

/// Per-test LCOV, cached under the hash of everything the test reaches.
/// Each test is run alone so a line knows which tests execute it.
Future<(Routing, List<CoverageFailure>)> collectRouting(
  Project project,
  List<String> tests,
  Workers workers, {
  String? custom,
  List<String>? coverPackages,
  void Function(String)? log,
}) async {
  final cache = Directory(p.join(project.root, '.qualidade', 'coverage'))..createSync(recursive: true);
  String key(String test) {
    final packages = coverPackages == null ? '' : '|${coverPackages.join(',')}';
    final variant =
        sha1.convert(utf8.encode('${project.closureHash(test)}|branch|${custom ?? ''}$packages')).toString().substring(0, 16);
    return p.join(cache.path, '${test.replaceAll('/', '__')}.$variant');
  }

  final missing = tests.where((t) => !File('${key(t)}.json').existsSync()).toList();
  log?.call('Coverage: ${tests.length} tests reach the files; ${tests.length - missing.length} cached, '
      'collecting ${missing.length} on ${workers.dirs.length} workers');
  final failures = <CoverageFailure>[];
  final watch = Stopwatch()..start();
  var done = 0;
  await pool(missing, workers.dirs.length, (test, lane) async {
    final out = '${key(test)}.lcov';
    final cmd = testCommand(project, [test], coveragePath: out, custom: custom, coverPackages: coverPackages);
    var r = await runTimed(cmd, workers.dirs[lane], coverageTimeout);
    // A flutter test start once sat idle for minutes holding the native-asset
    // hook locks, then passed in 25s on its own; one retry covers that.
    if (r.timedOut) {
      log?.call('  timed out after ${coverageTimeout.inSeconds}s, retrying $test');
      r = await runTimed(cmd, workers.dirs[lane], coverageTimeout);
    }
    done++;
    if (r.exitCode != 0 || !File(out).existsSync()) {
      final why = r.timedOut ? 'timed out twice' : (r.failed.isEmpty ? r.tail : r.failed.join('\n'));
      failures.add(CoverageFailure(test, why));
      log?.call('  [$done/${missing.length}] FAILED $test');
      return;
    }
    File('${key(test)}.json').writeAsStringSync(jsonEncode({'test': test, 'ms': r.elapsed.inMilliseconds}));
    log?.call('  [$done/${missing.length}] ${(r.elapsed.inMilliseconds / 1000).toStringAsFixed(1)}s $test');
  });
  if (missing.isNotEmpty) log?.call('Coverage collected in ${(watch.elapsedMilliseconds / 1000).toStringAsFixed(0)}s');
  final byTest = <String, (Lcov, int)>{};
  for (final t in tests) {
    final meta = File('${key(t)}.json');
    if (!meta.existsSync()) continue;
    final ms = ((jsonDecode(meta.readAsStringSync()) as Map)['ms'] as num).toInt();
    byTest[t] = (Lcov.load('${key(t)}.lcov') ?? Lcov({}), ms);
  }
  return (Routing(byTest), failures);
}
