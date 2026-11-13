@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:qualidade_dart/src/workers.dart';
import 'package:test/test.dart';

import 'support/fake_package.dart';

void main() {
  late FakePackage pkg;
  tearDown(() => pkg.dispose());

  group('a mutant is judged by what the test runner says', () {
    test('a run whose tests pass survives, one whose test fails is killed by it', () async {
      pkg = FakePackage.create();
      final (passes, _) = await pkg.mutate(line: 1);
      expect(passes, 3);
      expect(pkg.output, contains('Survived: 1'));
      pkg.lines.clear();
      final (fails, _) = await pkg.mutate(line: 2);
      expect(fails, 0);
      expect(pkg.output, contains('Killed: 1 (by a test: 1, does not compile: 0, timeout: 0)'));
    });

    test('a test still running at the time limit is a timeout, which kills, and is not run again', () async {
      pkg = FakePackage.create();
      final (code, _) = await pkg.mutate(line: 6);
      expect(code, 0);
      expect(pkg.output, contains('Killed: 1 (by a test: 0, does not compile: 0, timeout: 1)'));
      expect(pkg.attempts('hang'), 1);
      expect(pkg.alive(), isEmpty);
    });
  });

  group('a run with no verdict is no result, never killed nor survived', () {
    test('stuck before any test ran: given up at the limit with all it started, '
        'run once more in a new copy, and reported as no result', () async {
      pkg = FakePackage.create();
      final (code, _) = await pkg.mutate(line: 3);
      // The orphan the stuck run left with launchd as its parent too.
      expect(pkg.alive(), isEmpty);
      expect(pkg.output, contains('Killed: 0 '));
      expect(pkg.output, contains('No result: 1'));
      expect(pkg.output, contains('lib/a.dart:3  stall'));
      expect(code, 4);
      expect(pkg.attempts('stall'), 2);
    });

    test('stuck the first time: the run in a new copy gives the verdict', () async {
      pkg = FakePackage.create();
      final (code, _) = await pkg.mutate(line: 7);
      expect(pkg.attempts('once'), 2);
      expect(pkg.output, contains('Killed: 1 (by a test: 1, does not compile: 0, timeout: 0)'));
      expect(code, 0);
    });

    test('flutter test sent SIGTERM exits 0 without a verdict: no result, not a survivor', () async {
      pkg = FakePackage.create();
      final (code, _) = await pkg.mutate(line: 4);
      expect(pkg.output, contains('Survived: 0'));
      expect(pkg.output, contains('No result: 1'));
      expect(code, 4);
    });

    test('a test process that crashed is no result, not a kill', () async {
      pkg = FakePackage.create();
      final (code, _) = await pkg.mutate(line: 5);
      expect(pkg.output, contains('Killed: 0 '));
      expect(pkg.output, contains('No result: 1'));
      expect(code, 4);
    });
  });

  group('the baseline: the tests of the run, together, on the code as written, in a working copy', () {
    test('a mutant may take factor × the baseline, not factor × the coverage runs of its tests', () async {
      pkg = FakePackage.create(coverageSeconds: 3);
      final (code, took) = await pkg.mutate(line: 6);
      expect(code, 0);
      expect(pkg.output, contains('Killed: 1 (by a test: 0, does not compile: 0, timeout: 1)'));
      // 10 × 3 s of coverage would give the hanging test 30 s; the tests
      // take well under a second together, so the 2 s floor holds.
      expect(took, lessThan(const Duration(seconds: 12)));
    });

    test('a test that fails in the working copy, as one reading a file next to the package does, '
        'stops the run before any mutant and is named', () async {
      pkg = FakePackage.create(readsOutside: true);
      final (code, _) = await pkg.mutate(line: 2);
      expect(code, 2);
      expect(pkg.output, contains('working copy'));
      expect(pkg.lines, contains('  test/a_test.dart: reads the vectors next to the package'));
      expect(pkg.attempts('fails'), 0);
    });

    test('a baseline with no verdict twice stops the run', () async {
      final was = coverageTimeout;
      coverageTimeout = const Duration(seconds: 2);
      addTearDown(() => coverageTimeout = was);
      pkg = FakePackage.create(stuck: true);
      final (code, _) = await pkg.mutate(line: 2);
      expect(code, 2);
      expect(pkg.output, contains('Baseline gave no verdict'));
      expect(pkg.attempts('baseline'), 2);
      expect(pkg.attempts('fails'), 0);
      expect(pkg.alive(), isEmpty);
    });
  });

  test('qd sent SIGTERM takes with it the runs it started, which are not in its process group', () async {
    pkg = FakePackage.create();
    final qd = await Process.start(Platform.resolvedExecutable, [
      p.absolute('bin/qd.dart'),
      'mutate',
      p.join(pkg.root, 'lib/a.dart'),
      '--lines',
      '3',
      '--max-workers',
      '1',
      '--no-compile-check',
      '--test-command',
      '${pkg.script} --cov={coverage}',
    ]);
    unawaited(qd.stdout.drain<void>());
    unawaited(qd.stderr.drain<void>());
    while (pkg.started.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    qd.kill(ProcessSignal.sigterm);
    expect(await qd.exitCode, 143);
    expect(pkg.alive(), isEmpty);
  });
}
