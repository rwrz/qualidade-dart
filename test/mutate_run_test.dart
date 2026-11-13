@Timeout(Duration(minutes: 2))
library;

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
}
