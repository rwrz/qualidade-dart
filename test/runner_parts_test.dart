import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:qualidade_dart/src/journal.dart';
import 'package:qualidade_dart/src/lcov.dart';
import 'package:qualidade_dart/src/proc.dart';
import 'package:qualidade_dart/src/project.dart';
import 'package:qualidade_dart/src/routing.dart';
import 'package:qualidade_dart/src/sites.dart';
import 'package:qualidade_dart/src/units.dart';
import 'package:qualidade_dart/src/verdict.dart';
import 'package:qualidade_dart/src/workers.dart';
import 'package:test/test.dart';

void main() {
  group('the tests that can reach a file', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('qd_project');
      void write(String rel, String text) {
        final f = File(p.join(root.path, rel));
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(text);
      }

      write('pubspec.yaml', 'name: shop\ndependencies:\n  flutter:\n    sdk: flutter\n');
      write('lib/a.dart', "import 'b.dart';\n");
      write('lib/b.dart', "export 'package:shop/c.dart';\n");
      write('lib/c.dart', "part 'c_part.dart';\n");
      write('lib/c_part.dart', "part of 'c.dart';\n");
      write('lib/d.dart', '');
      write('test/a_test.dart', "import 'package:shop/a.dart';\n");
      write('test/d_test.dart', "import 'package:shop/d.dart';\nimport 'helpers.dart';\n");
      write('test/helpers.dart', "import 'package:shop/c.dart' if (dart.library.io) 'package:shop/b.dart';\n");
      write('test/none_test.dart', "import 'package:other/x.dart';\n");
    });
    tearDown(() => root.deleteSync(recursive: true));

    test('follows imports, exports, parts and conditional imports', () {
      final project = Project.at(root.path);
      expect(project.name, 'shop');
      expect(project.isFlutter, isTrue);
      expect(project.testsReaching('lib/c.dart'), ['test/a_test.dart', 'test/d_test.dart']);
      expect(project.testsReaching('lib/c_part.dart'), ['test/a_test.dart', 'test/d_test.dart']);
      expect(project.testsReaching('lib/d.dart'), ['test/d_test.dart']);
      expect(project.testsReaching('lib/a.dart'), ['test/a_test.dart']);
    });

    test('the closure hash changes when a file the test reaches changes', () {
      final project = Project.at(root.path);
      final before = project.closureHash('test/a_test.dart');
      expect(project.closureHash('test/a_test.dart'), before);
      File(p.join(root.path, 'lib/c.dart')).writeAsStringSync("part 'c_part.dart';\n// edit\n");
      final afterEdit = Project.at(root.path).closureHash('test/a_test.dart');
      expect(afterEdit, isNot(before));
      File(p.join(root.path, 'lib/d.dart')).writeAsStringSync('// unrelated\n');
      expect(Project.at(root.path).closureHash('test/a_test.dart'), afterEdit);
    });

    test('what flutter test is asked: a coverage run in its own words, a mutant run in JSON, failing fast', () {
      final project = Project.at(root.path);
      expect(testCommand(project, ['test/a_test.dart'], coveragePath: 'c.lcov'), [
        'flutter', 'test', '--no-pub', '--coverage', '--coverage-path=c.lcov', '--branch-coverage', 'test/a_test.dart', //
      ]);
      expect(testCommand(project, ['test/a_test.dart', 'test/d_test.dart'], failFast: true, json: true), [
        'flutter', 'test', '--no-pub', '--fail-fast', '--reporter', 'json', 'test/a_test.dart', 'test/d_test.dart', //
      ]);
      expect(testCommand(project, ['t_test.dart'], json: true, custom: 'run {tests} --after'),
          ['/bin/sh', '-c', 'run --reporter json t_test.dart --after']);
    });
  });

  group('a package the tests reach by path', () {
    late Directory home;
    late String app;
    setUp(() {
      home = Directory.systemTemp.createTempSync('qd_paths');
      app = p.join(home.path, 'app');
      void write(String rel, String text) {
        final f = File(p.join(home.path, rel));
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(text);
      }

      write('app/pubspec.yaml', 'name: app\ndependencies:\n  rules:\n    path: ../rules\n');
      // As pub writes it: a path package relative to `.dart_tool/`, a hosted one as a file: URI.
      write('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/"},
  {"name": "rules", "rootUri": "../../rules", "packageUri": "lib/"},
  {"name": "inner", "rootUri": "../packages/inner", "packageUri": "lib/"},
  {"name": "path", "rootUri": "file://${home.path}/cache/path-1.9.1", "packageUri": "lib/"}
]}''');
      write('rules/pubspec.yaml', 'name: rules\n');
      write('rules/lib/rules.dart', "import 'src/price.dart';\n");
      write('rules/lib/src/price.dart', 'int price() => 1;\n');
      write('app/packages/inner/pubspec.yaml', 'name: inner\n');
      write('app/packages/inner/lib/inner.dart', '');
      write('cache/path-1.9.1/lib/path.dart', '');
      write('app/test/rules_test.dart', "import 'package:rules/rules.dart';\nimport 'package:path/path.dart';\n");
      write('app/test/inner_test.dart', "import 'package:inner/inner.dart';\n");
    });
    tearDown(() => home.deleteSync(recursive: true));

    test('a test reaches the files of a package it imports by path, and its coverage cache follows them', () {
      final project = Project.at(app);
      expect(project.testsReaching(p.join(home.path, 'rules/lib/src/price.dart')), ['test/rules_test.dart']);
      expect(project.testsReaching(p.join(app, 'packages/inner/lib/inner.dart')), ['test/inner_test.dart']);
      final before = project.closureHash('test/rules_test.dart');
      File(p.join(home.path, 'rules/lib/src/price.dart')).writeAsStringSync('int price() => 2;\n');
      expect(Project.at(app).closureHash('test/rules_test.dart'), isNot(before));
    });

    test('a coverage run of a file in another package asks the runner to report that package', () {
      final project = Project.at(app);
      expect(project.coverPackagesFor(['lib/a.dart']), isNull);
      expect(project.coverPackagesFor(['bin/tool.dart']), isNull);
      expect(project.coverPackagesFor(['../rules/lib/src/price.dart']), ['rules']);
      expect(project.coverPackagesFor(['packages/inner/lib/inner.dart', 'lib/a.dart']), ['app', 'inner']);
      expect(testCommand(project, ['test/rules_test.dart'], coveragePath: 'c.lcov', coverPackages: ['rules']), [
        'dart', 'test', '--coverage-path=c.lcov', '--branch-coverage', '--coverage-package=^(rules)\$', //
        'test/rules_test.dart',
      ]);
    });

    test('each working copy holds its own copy of a package reached by path outside the package', () async {
      final project = Project.at(app);
      expect(project.trees, [app, p.join(home.path, 'rules')]);
      final workers = await Workers.prepare(project, 2);
      addTearDown(() => Directory(Workers.homeFor(app)).deleteSync(recursive: true));
      expect(workers.dirs, hasLength(2));
      File price(String dir) => File(p.join(dir, '../rules/lib/src/price.dart'));
      price(workers.dirs[0]).writeAsStringSync('int price() => 3;\n');
      expect(price(workers.dirs[1]).readAsStringSync(), 'int price() => 1;\n');
      expect(price(app).readAsStringSync(), 'int price() => 1;\n');
      expect(File(p.join(workers.dirs[1], 'packages/inner/lib/inner.dart')).existsSync(), isTrue);
    });
  });

  test('a run that said all passed but exited non-zero is no verdict; one that said a test failed is killed', () {
    TestProgress said(List<String> events) {
      final progress = TestProgress(Directory.systemTemp.path);
      events.forEach(progress.add);
      return progress;
    }

    const start = '{"test":{"id":2,"name":"t","suiteID":0,"groupIDs":[1]},"type":"testStart"}';
    final passed = said([start, '{"testID":2,"result":"success","type":"testDone"}', '{"success":true,"type":"done"}']);
    expect(judge(RunResult(1, Duration.zero, '', []), passed), 'noresult');
    expect(judge(RunResult(0, Duration.zero, '', []), passed), 'survived');
    final failed = said([start, '{"testID":2,"result":"failure","type":"testDone"}']);
    expect(judge(RunResult(1, Duration.zero, '', []), failed), 'killed');
  });

  group('routing a site to the tests that cover it', () {
    const source = '''
int f(int a) {
  final b = a +
      1;
  return b;
}
''';
    final parsed = parseFile(source, 'lib/a.dart');
    final sites = discoverSites(parsed);

    test('a site on a hit line goes to every test that hit it, cheapest first', () {
      final routing = Routing({
        'test/slow_test.dart': (Lcov.parse('SF:lib/a.dart\nDA:2,1\nDA:4,1\nend_of_record\n'), 9000),
        'test/fast_test.dart': (Lcov.parse('SF:lib/a.dart\nDA:2,3\nend_of_record\n'), 2000),
        'test/miss_test.dart': (Lcov.parse('SF:lib/a.dart\nDA:2,0\nend_of_record\n'), 100),
      });
      final plus = sites.firstWhere((s) => s.original == '+');
      expect(routing.testsFor(plus), ['test/fast_test.dart', 'test/slow_test.dart']);
    });

    test('a site on a line with no record takes the line of the statement that holds it', () {
      final routing = Routing({
        'test/t_test.dart': (Lcov.parse('SF:lib/a.dart\nDA:2,1\nend_of_record\n'), 10),
      });
      final one = sites.firstWhere((s) => s.original == '1');
      expect(one.line, 3);
      expect(routing.testsFor(one), ['test/t_test.dart']);
    });

    test('a site in a branch the VM gives no line record takes the branch entry', () {
      // Dart's VM records no line for `return 30;` or `off = 1;`; with
      // --branch-coverage it records whether each block was entered.
      const src = '''
int f(int w, bool a, bool b) {
  var off = 0;
  if (a) {
    if (b) {
      off = 0;
    }
    off = 1;
  }
  if (w > 10) {
    return w * 3;
  }
  return off;
}
''';
      final ss = discoverSites(parseFile(src, 'lib/a.dart'));
      final routing = Routing({
        't_test.dart': (
          Lcov.parse('SF:lib/a.dart\nDA:1,1\nDA:3,1\nDA:4,1\nDA:9,1\nDA:10,0\n'
              'BRDA:1,0,0,1\nBRDA:3,0,0,1\nBRDA:4,0,0,0\nBRDA:9,0,0,0\nend_of_record\n'),
          10
        ),
      });
      Site at(int line, String original) => ss.firstWhere((s) => s.line == line && s.original == original);
      expect(routing.testsFor(at(5, '0')), isEmpty);
      expect(routing.testsFor(at(7, '1')), ['t_test.dart']);
      expect(routing.testsFor(at(10, '*')), isEmpty);
    });

    test('a site no test reaches is uncovered', () {
      final routing = Routing({
        'test/t_test.dart': (Lcov.parse('SF:lib/a.dart\nDA:2,0\nDA:4,0\nend_of_record\n'), 10),
      });
      expect(routing.testsFor(sites.first), isEmpty);
    });
  });

  group('what a run selects (mutator: killed stays killed while its unit is unchanged)', () {
    final record = (String status, String hash, String run) => JournalRecord(id: 'x', status: status, hash: hash, run: run);

    test('a new run reruns survivors and changed units, and carries the killed', () {
      expect(shouldRun(record('killed', 'h', 'r1'), 'h', currentRun: 'r2', resumed: false, mutateAll: false), isFalse);
      expect(shouldRun(record('nocompile', 'h', 'r1'), 'h', currentRun: 'r2', resumed: false, mutateAll: false), isFalse);
      expect(shouldRun(record('survived', 'h', 'r1'), 'h', currentRun: 'r2', resumed: false, mutateAll: false), isTrue);
      expect(shouldRun(record('timeout', 'h', 'r1'), 'h', currentRun: 'r2', resumed: false, mutateAll: false), isFalse);
      expect(shouldRun(record('noresult', 'h', 'r1'), 'h', currentRun: 'r2', resumed: false, mutateAll: false), isTrue);
      expect(shouldRun(record('killed', 'old', 'r1'), 'h', currentRun: 'r2', resumed: false, mutateAll: false), isTrue);
      expect(shouldRun(null, 'h', currentRun: 'r2', resumed: false, mutateAll: false), isTrue);
      expect(shouldRun(record('killed', 'h', 'r1'), 'h', currentRun: 'r2', resumed: false, mutateAll: true), isTrue);
    });

    test('a resumed run does not repeat what it already did, survivors included', () {
      expect(shouldRun(record('survived', 'h', 'r2'), 'h', currentRun: 'r2', resumed: true, mutateAll: false), isFalse);
      expect(shouldRun(record('survived', 'h', 'r1'), 'h', currentRun: 'r2', resumed: true, mutateAll: false), isTrue);
    });

    test('the journal remembers an unfinished run and resumes it', () {
      final dir = Directory.systemTemp.createTempSync('qd_journal');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = p.join(dir.path, 'j.jsonl');
      final j1 = Journal.open(path);
      expect(j1.resumed, isFalse);
      j1.record(JournalRecord(id: 'a', status: 'killed', hash: 'h', run: j1.run));
      final j2 = Journal.open(path);
      expect(j2.resumed, isTrue);
      expect(j2.run, j1.run);
      expect(j2.records['a']!.status, 'killed');
      j2.finish();
      final j3 = Journal.open(path);
      expect(j3.resumed, isFalse);
      expect(j3.run, isNot(j1.run));
      expect(j3.records['a']!.status, 'killed');
    });
  });
}
