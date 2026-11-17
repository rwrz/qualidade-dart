import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:qualidade_dart/src/mutate.dart';
import 'package:qualidade_dart/src/workers.dart';

/// One mutation site per line: `true` turned `false`. The fake test command
/// reads which of them the copy it runs in holds.
const fakeSource = '''
bool passes() => true;
bool fails() => true;
bool stall() => true;
bool term() => true;
bool crash() => true;
bool hang() => true;
bool once() => true;
bool slow() => true;
bool failFast() => true;
''';

/// Stands in for `flutter test`. It acts as the mutant in the copy would
/// make a real run act: `stall` sits loading forever with a child and an
/// orphan, as `flutter test` did holding the native-asset locks; `term` is
/// sent SIGTERM, to which `flutter test` answers exit 0; `crash` loses its
/// `flutter_tester`; `hang` is a test that never ends; `once` is stuck only
/// the first time, and fails in a fresh copy; `slow` passes after 3 s; `failFast`
/// has a test fail and then the tool crash before it says `done`, as `flutter
/// test --fail-fast` does ("LiveTest.run() may not be called for a closed test"). A
/// test file that reads `../outside.txt` fails where that file is missing;
/// one that says `stuck` sits loading whatever the copy holds; one that says
/// `alone` fails its coverage run. As `flutter test` does, it says what a
/// test did in JSON only when asked for `--reporter json`. The mutated file
/// is `$log/source`, from the package; with `$log/needs-dep`, a copy with no
/// `../dep` fails as `dart test` does when pub cannot find a path package.
const _fakeScript = r'''#!/bin/sh
log="$QD_FAKE_LOG"
cov=""
# The mutated file, from the package the tests run in.
src=lib/a.dart
if [ -e "$log/source" ]; then src=$(cat "$log/source"); fi
if [ -e "$log/needs-dep" ] && [ ! -e ../dep/pubspec.yaml ]; then
  echo "Because fake depends on dep from path which doesn't exist (could not find package dep at \"../dep\"), version solving failed."
  exit 65
fi
json=""
for a in "$@"; do case "$a" in --cov=*) cov="${a#--cov=}" ;; esac; done
case " $* " in *" --reporter json "*) json=1 ;; esac
if [ -n "$cov" ]; then
  sleep "$(cat "$log/coverage-seconds")"
  if grep -q 'alone' test/a_test.dart; then
    if [ -n "$json" ]; then echo '{"success":false,"type":"done"}'; else echo '00:01 +0 -1: fails when run alone [E]'; fi
    exit 1
  fi
  printf 'SF:%s\nDA:1,1\nDA:2,1\nDA:3,1\nDA:4,1\nDA:5,1\nDA:6,1\nDA:7,1\nDA:8,1\nDA:9,1\nend_of_record\n' "$src" > "$cov"
  echo '00:01 +1: All tests passed!'
  exit 0
fi
if [ -z "$json" ]; then echo '00:01 +1: All tests passed!'; exit 0; fi
has() { grep -q "$1() => false" "$src"; }
say() { printf '%s\n' "$1"; }
for n in passes fails stall term crash hang once slow failFast; do if has $n; then echo $n >> "$log/attempts"; fi; done
grep -q '() => false' "$src" || sleep "$(cat "$log/baseline-seconds")"
stuck() { (sleep 120 & echo $! >> "$log/pids"); sleep 120 & echo $! >> "$log/pids"; wait; }
real() {
  say '{"testID":1,"result":"success","hidden":true,"type":"testDone"}'
  say '{"test":{"id":2,"name":"'"$1"'","suiteID":0,"groupIDs":[1]},"type":"testStart"}'
}
pass() {
  real 'a test'
  say '{"testID":2,"result":"success","hidden":false,"type":"testDone"}'
  say '{"success":true,"type":"done"}'
  exit 0
}
fail() {
  real "$1"
  say '{"testID":2,"error":"'"$2"'","isFailure":true,"type":"error"}'
  say '{"testID":2,"result":"failure","hidden":false,"type":"testDone"}'
  say '{"success":false,"type":"done"}'
  exit 1
}
say '{"type":"start"}'
say '{"suite":{"id":0,"path":"'"$PWD"'/test/a_test.dart"},"type":"suite"}'
say '{"test":{"id":1,"name":"loading test/a_test.dart","suiteID":0,"groupIDs":[]},"type":"testStart"}'
if grep -q 'outside.txt' test/a_test.dart && [ ! -e ../outside.txt ]; then
  fail 'reads the vectors next to the package' 'PathNotFoundException: ../outside.txt'
fi
if grep -q 'stuck' test/a_test.dart; then echo baseline >> "$log/attempts"; stuck; fi
if has stall; then stuck; fi
if has once && [ ! -e "$log/once" ]; then touch "$log/once" .stale; stuck; fi
if has once && [ -e .stale ]; then pass; fi
if has once; then fail 'a test' 'Expected: true'; fi
if has term; then trap 'exit 0' TERM; kill -TERM $$; sleep 5; exit 0; fi
if has hang; then real 'a test'; sleep 120 & echo $! >> "$log/pids"; wait; fi
if has crash; then fail 'a test' 'Shell subprocess crashed with SIGTERM (-15).'; fi
if has fails; then fail 'a test' 'Expected: true'; fi
if has failFast; then
  real 'a test'
  say '{"testID":2,"error":"Expected: true","isFailure":true,"type":"error"}'
  say '{"testID":2,"result":"failure","hidden":false,"type":"testDone"}'
  say 'Oops; flutter has exited unexpectedly: "Bad state: LiveTest.run() may not be called for a closed test.".'
  exit 1
fi
if has slow; then sleep 3; fi
pass
''';

/// A package in a temporary directory, with `outside.txt` next to it, and
/// the fake test command.
class FakePackage {
  final Directory home;
  final String root;
  final String log;
  final String script;
  final lines = <String>[];

  FakePackage._(this.home, this.root, this.log, this.script);

  static FakePackage create({
    double coverageSeconds = 0,
    double baselineSeconds = 0,
    bool readsOutside = false,
    bool stuck = false,
    bool failsAlone = false,
    bool withDep = false,
  }) {
    final home = Directory.systemTemp.createTempSync('qd_fake');
    final root = p.join(home.path, 'pkg');
    final log = p.join(home.path, 'log');
    final script = p.join(home.path, 'fake-test');
    Directory(log).createSync(recursive: true);
    File(p.join(log, 'coverage-seconds')).writeAsStringSync('$coverageSeconds');
    File(p.join(log, 'baseline-seconds')).writeAsStringSync('$baselineSeconds');
    File(p.join(log, 'pids')).writeAsStringSync('');
    void write(String rel, String text) {
      final f = File(p.join(root, rel));
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(text);
    }

    write('pubspec.yaml', 'name: fake\n');
    write('lib/a.dart', fakeSource);
    if (withDep) {
      // `dep` next to the package, as menu_engine's `path: ../profiles_domain`;
      // the fake fails as pub does when the copy has no `../dep`.
      write('pubspec.yaml', 'name: fake\ndependencies:\n  dep:\n    path: ../dep\n');
      write('.dart_tool/package_config.json', '{"configVersion": 2, "packages": ['
          '{"name": "fake", "rootUri": "../", "packageUri": "lib/"}, '
          '{"name": "dep", "rootUri": "../../dep", "packageUri": "lib/"}]}');
      write('../dep/pubspec.yaml', 'name: dep\n');
      write('../dep/lib/a.dart', fakeSource);
      File(p.join(log, 'needs-dep')).writeAsStringSync('');
    }
    write(
        'test/a_test.dart',
        "import 'package:fake/a.dart';\n"
            "${readsOutside ? "// reads File('../outside.txt')\n" : ''}"
            "${stuck ? '// stuck\n' : ''}"
            "${failsAlone ? '// fails alone\n' : ''}"
            'void main() {}\n');
    File(p.join(home.path, 'outside.txt')).writeAsStringSync('vectors\n');
    File(script).writeAsStringSync(_fakeScript.replaceFirst(r'log="$QD_FAKE_LOG"', 'log="$log"'));
    Process.runSync('chmod', ['+x', script]);
    return FakePackage._(home, root, log, script);
  }

  /// `qd mutate lib/a.dart --lines … --max-workers 1`, run as the CLI runs it.
  ///
  /// [file] is relative to the package; [tests], when given, are named as
  /// from the directory qd is run in; [extra] goes at the end of the test
  /// command.
  Future<(int, Duration)> mutate(
      {int? line,
      Set<int>? only,
      bool verbose = false,
      String file = 'lib/a.dart',
      List<String>? tests,
      String extra = ''}) async {
    File(p.join(log, 'source')).writeAsStringSync(file);
    final o = MutateOptions()
      ..files = [p.join(root, file)]
      ..tests = tests
      ..lines = only ?? {line!}
      ..workers = 1
      ..compileCheck = false
      ..verbose = verbose
      ..testCommand = '$script --cov={coverage}$extra';
    final watch = Stopwatch()..start();
    final code = await runMutate(o, out: lines.add);
    return (code, watch.elapsed);
  }

  String get output => lines.join('\n');

  /// The `.metrics/mutate/*.edn` qd wrote: the one namespace of lib/a.dart.
  String get edn => Directory(p.join(root, '.metrics', 'mutate')).listSync().whereType<File>().single.readAsStringSync();

  /// How many times the fake ran with the mutant [name] in the copy.
  int attempts(String name) {
    final f = File(p.join(log, 'attempts'));
    return f.existsSync() ? f.readAsLinesSync().where((l) => l == name).length : 0;
  }

  /// The pids the fake started and wrote down, alive or not.
  List<int> get started => File(p.join(log, 'pids')).readAsLinesSync().map(int.tryParse).whereType<int>().toList();

  /// The pids the fake left behind it that are still alive.
  List<int> alive() {
    final pids = started;
    return [
      for (final pid in pids)
        if (Process.runSync('ps', ['-o', 'stat=', '-p', '$pid']).stdout.toString().trim() case final s
            when s.isNotEmpty && !s.startsWith('Z'))
          pid
    ];
  }

  void dispose() {
    for (final pid in alive()) {
      Process.killPid(pid, ProcessSignal.sigkill);
    }
    final work = Directory(Workers.homeFor(root));
    if (work.existsSync()) work.deleteSync(recursive: true);
    home.deleteSync(recursive: true);
  }
}
