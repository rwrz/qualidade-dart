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
    test('a run whose tests pass survives, one whose test fails is killed by it, '
        'and --verbose names the test that killed it', () async {
      pkg = FakePackage.create();
      final (passes, _) = await pkg.mutate(line: 1, verbose: true);
      expect(passes, 3);
      expect(pkg.output, contains('Survived: 1'));
      expect(pkg.lines, isNot(contains('  test/a_test.dart: a test')));
      pkg.lines.clear();
      final (fails, _) = await pkg.mutate(line: 2, verbose: true);
      expect(fails, 0);
      expect(pkg.output, contains('Killed: 1 (by a test: 1, does not compile: 0, timeout: 0)'));
      expect(pkg.lines.where((l) => l == '  test/a_test.dart: a test'), hasLength(1));
    });

    test('a test that failed kills the mutant even when the tool then crashes without a verdict, '
        'as flutter test --fail-fast does', () async {
      pkg = FakePackage.create();
      final (code, _) = await pkg.mutate(line: 9);
      expect(code, 0);
      expect(pkg.output, contains('Killed: 1 (by a test: 1, does not compile: 0, timeout: 0)'));
      expect(pkg.attempts('failFast'), 1);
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
      expect(pkg.lines, contains('  lib/a.dart:3 `true` -> `false`: no test ran in 2s; again in a new copy'));
      expect(code, 4);
      expect(pkg.attempts('stall'), 2);
    });

    test('the snapshot uml-viewer reads has a mutant with no result neither killed nor survived', () async {
      pkg = FakePackage.create();
      await pkg.mutate(only: {2, 3});
      final outcomes = RegExp(r':outcomes \{([^}]*)\}').firstMatch(pkg.edn)!.group(1)!;
      expect(':killed'.allMatches(outcomes), hasLength(1));
      expect(outcomes, isNot(contains(':survived')));
    });

    test('stuck the first time: the run in a new copy gives the verdict', () async {
      pkg = FakePackage.create();
      final (code, _) = await pkg.mutate(line: 7);
      expect(pkg.attempts('once'), 2);
      expect(pkg.output, contains('Killed: 1 (by a test: 1, does not compile: 0, timeout: 0)'));
      expect(code, 0);
      // Without --verbose, the test that killed it is not named.
      expect(pkg.lines, isNot(contains('  test/a_test.dart: a test')));
    });

    test('flutter test sent SIGTERM exits 0 without a verdict: no result, not a survivor', () async {
      pkg = FakePackage.create();
      final (code, _) = await pkg.mutate(line: 4);
      expect(pkg.output, contains('Survived: 0'));
      expect(pkg.output, contains('No result: 1'));
      expect(pkg.lines, contains('  lib/a.dart:4 `true` -> `false`: the run exited 0 with no verdict; again in a new copy'));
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

    test('a mutant slower than the baseline, but within factor × the baseline, is judged, not cut', () async {
      pkg = FakePackage.create(baselineSeconds: 0.5);
      final (code, _) = await pkg.mutate(line: 8);
      expect(code, 3);
      expect(pkg.output, contains('Survived: 1'));
      final said = RegExp(r'^Baseline: 1 test file passed together in (\d+\.\d)s in a working copy; '
              r'a mutant may take (\d+)s$')
          .firstMatch(pkg.lines.firstWhere((l) => l.startsWith('Baseline')))!;
      final base = double.parse(said.group(1)!);
      expect(base, inInclusiveRange(0.5, 2.0));
      expect(int.parse(said.group(2)!), closeTo(base * 10, 1));
    });

    test('a test that fails in the working copy, as one reading a file next to the package does, '
        'stops the run before any mutant and is named', () async {
      pkg = FakePackage.create(readsOutside: true);
      final (code, _) = await pkg.mutate(line: 2);
      expect(code, 2);
      expect(pkg.output, contains('working copy'));
      expect(pkg.lines.last, '  test/a_test.dart: reads the vectors next to the package');
      expect(pkg.attempts('fails'), 0);
    });

    test('a test whose coverage run fails stops the run, with the line that says which test failed', () async {
      pkg = FakePackage.create(failsAlone: true);
      final (code, _) = await pkg.mutate(line: 2);
      expect(code, 2);
      expect(pkg.output, contains('working copy'));
      expect(pkg.lines, containsAllInOrder(['  test/a_test.dart', '00:01 +0 -1: fails when run alone [E]']));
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

  group('a package that depends on another by path', () {
    test('its working copy holds the package it depends on, where pub looks for it', () async {
      pkg = FakePackage.create(withDep: true);
      final (code, _) = await pkg.mutate(only: {1, 2});
      expect(pkg.output, contains('Killed: 1 (by a test: 1, does not compile: 0, timeout: 0)'));
      expect(pkg.output, contains('Survived: 1'));
      expect(code, 3);
    });

    test('a file of the package depended on is mutated under the tests of the one that depends on it, '
        'named with --tests, and is never edited in place', () async {
      pkg = FakePackage.create(withDep: true);
      final dep = File(p.join(pkg.home.path, 'dep/lib/a.dart'));
      final (code, _) =
          await pkg.mutate(only: {1, 2}, file: '../dep/lib/a.dart', tests: [p.join(pkg.root, 'test/a_test.dart')]);
      expect(pkg.output, contains('Mutation run: ../dep/lib/a.dart'));
      // The test is named from its package, as it runs in the copy.
      expect(pkg.lines, contains(matches(RegExp(r'^  \[1/1\] \S+s test/a_test\.dart$'))));
      expect(pkg.output, contains('Killed: 1 (by a test: 1, does not compile: 0, timeout: 0)'));
      expect(pkg.output, contains('Survived: 1'));
      expect(code, 3);
      expect(dep.readAsStringSync(), fakeSource);
    });

    test('a coverage run is reused while the test command is the same, and taken again when it changes', () async {
      pkg = FakePackage.create();
      await pkg.mutate(line: 2);
      expect(pkg.lines.first, contains('0 cached, collecting 1'));
      pkg.lines.clear();
      await pkg.mutate(line: 2);
      expect(pkg.lines.first, contains('1 cached, collecting 0'));
      pkg.lines.clear();
      await pkg.mutate(line: 2, extra: ' --other');
      expect(pkg.lines.first, contains('0 cached, collecting 1'));
    });

    test('a file in no package the tests reach by path is refused before anything runs', () async {
      pkg = FakePackage.create();
      final stray = File(p.join(pkg.home.path, 'stray/lib/a.dart'))..createSync(recursive: true);
      stray.writeAsStringSync(fakeSource);
      File(p.join(pkg.home.path, 'stray/pubspec.yaml')).writeAsStringSync('name: stray\n');
      await expectLater(
          pkg.mutate(line: 2, file: '../stray/lib/a.dart', tests: [p.join(pkg.root, 'test/a_test.dart')]),
          throwsA(isA<FormatException>()
              .having((e) => e.message, 'message', contains('../stray/lib/a.dart is not in ${pkg.root}'))));
      expect(pkg.attempts('fails'), 0);
      expect(stray.readAsStringSync(), fakeSource);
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
