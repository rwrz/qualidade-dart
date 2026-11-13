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
  final List<String> dirs;
  Workers(this.dirs);

  static int defaultCount() => math.max(1, math.min(4, Platform.numberOfProcessors ~/ 2));

  /// Where the copies of the package at [root] live.
  static String homeFor(String root) => p.join(Directory.systemTemp.path, 'qualidade-dart-work',
      sha1.convert(utf8.encode(p.normalize(p.absolute(root)))).toString().substring(0, 12));

  static Future<Workers> prepare(Project project, int count, {String? base}) async {
    final home = base ?? homeFor(project.root);
    final dirs = [for (var i = 1; i <= count; i++) p.join(home, 'w$i')];
    await Future.wait(dirs.map((d) => _copy(project, d)));
    return Workers(dirs);
  }

  static Future<void> _copy(Project project, String dir) async {
    Directory(dir).createSync(recursive: true);
    final r = await Process.run('rsync', [
      '-a',
      '--delete',
      '--exclude=/.qualidade',
      '--exclude=/.metrics',
      '--exclude=/build',
      '--exclude=/coverage',
      '--exclude=/.git',
      '${project.root}/',
      '$dir/',
    ]);
    if (r.exitCode != 0) throw StateError('rsync into $dir failed: ${r.stderr}');
  }

  /// A new copy for [lane]: what a stuck run left in the old one (its kernel
  /// cache under `build/`, its `.dart_tool`) goes with it.
  Future<void> renew(Project project, int lane) async {
    Directory(dirs[lane]).deleteSync(recursive: true);
    await _copy(project, dirs[lane]);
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
/// before the tests.
List<String> testCommand(Project project, List<String> tests,
    {String? coveragePath, bool failFast = false, bool json = false, String? custom}) {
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
  void Function(String)? log,
}) async {
  final cache = Directory(p.join(project.root, '.qualidade', 'coverage'))..createSync(recursive: true);
  String key(String test) {
    final variant = sha1.convert(utf8.encode('${project.closureHash(test)}|branch|${custom ?? ''}')).toString().substring(0, 16);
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
    final cmd = testCommand(project, [test], coveragePath: out, custom: custom);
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
