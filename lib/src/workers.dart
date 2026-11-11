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

  static Future<Workers> prepare(Project project, int count, {String? base}) async {
    final home = base ??
        p.join(Directory.systemTemp.path, 'qualidade-dart-work',
            sha1.convert(utf8.encode(project.root)).toString().substring(0, 12));
    final dirs = [for (var i = 1; i <= count; i++) p.join(home, 'w$i')];
    await Future.wait(dirs.map((d) async {
      Directory(d).createSync(recursive: true);
      final r = await Process.run('rsync', [
        '-a',
        '--delete',
        '--exclude=/.qualidade',
        '--exclude=/.metrics',
        '--exclude=/build',
        '--exclude=/coverage',
        '--exclude=/.git',
        '${project.root}/',
        '$d/',
      ]);
      if (r.exitCode != 0) throw StateError('rsync into $d failed: ${r.stderr}');
    }));
    return Workers(dirs);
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

List<String> testCommand(Project project, List<String> tests,
    {String? coveragePath, bool failFast = false, String? custom}) {
  if (custom != null) {
    var cmd = custom.replaceAll('{coverage}', coveragePath ?? '');
    cmd = cmd.contains('{tests}') ? cmd.replaceAll('{tests}', tests.join(' ')) : '$cmd ${tests.join(' ')}';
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
    ...tests,
  ];
}

class CoverageFailure {
  final String test;
  final String tail;
  CoverageFailure(this.test, this.tail);
}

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
    final r = await runTimed(testCommand(project, [test], coveragePath: out, custom: custom), workers.dirs[lane], null);
    done++;
    if (r.exitCode != 0) {
      failures.add(CoverageFailure(test, r.failed.isEmpty ? r.tail : r.failed.join('\n')));
      log?.call('  [$done/${missing.length}] FAILED $test');
      return;
    }
    if (!File(out).existsSync()) File(out).writeAsStringSync('');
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
