import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'proc.dart';

/// What a run said through `--reporter json`: the tests still running, the
/// ones that failed, and the runner's verdict, if it reached one.
class TestProgress {
  /// The copy the run is in, as the runner prints it: `/var/folders` is a
  /// link to `/private/var/folders`, and the runner prints the latter.
  final String _dir;
  final _suites = <int, String>{};
  final _names = <int, String>{};
  final _running = <int>{};
  final failed = <String>[];
  bool? success;

  /// A `flutter_tester` died by a signal: killed from outside, or a crash
  /// of the engine, which no mutant of Dart code causes.
  bool crashed = false;

  TestProgress(String dir) : _dir = Directory(dir).resolveSymbolicLinksSync();

  static final _crash = RegExp(r'Shell subprocess (crashed|terminated)');

  void add(String line) {
    if (!line.startsWith('{')) return;
    final Object? event;
    try {
      event = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (event is! Map) return;
    switch (event['type']) {
      case 'suite':
        final suite = event['suite'] as Map;
        final path = '${suite['path']}';
        _suites[suite['id'] as int] = p.isWithin(_dir, path) ? p.relative(path, from: _dir) : path;
      case 'testStart':
        final test = event['test'] as Map;
        final id = test['id'] as int;
        _names[id] = '${_suites[test['suiteID']] ?? '?'}: ${test['name']}';
        // Loading a suite is a test in no group: no test of it runs yet.
        if ((test['groupIDs'] as List).isNotEmpty) _running.add(id);
      case 'error':
        if (_crash.hasMatch('${event['error']}')) crashed = true;
      case 'testDone':
        final id = event['testID'] as int;
        _running.remove(id);
        // A hidden test is a suite's load that did not fail.
        if (event['result'] != 'success') failed.add(_names[id] ?? 'test $id');
      case 'done':
        success = event['success'] as bool?;
    }
  }

  bool get testRunning => _running.isNotEmpty;
}

/// `survived`, `killed`, `timeout` (a test was still running at the limit,
/// which kills, as in mutator) or `noresult`. Only the runner's own verdict
/// counts: `flutter test` sent SIGTERM exits 0, and one stuck before any
/// test ran says nothing about the mutant. A test the runner said failed is
/// a verdict even with no `done`: under `--fail-fast` the flutter tool
/// crashes right after the first failure ("LiveTest.run() may not be called
/// for a closed test") and never says `done`.
String judge(RunResult r, TestProgress progress) {
  if (r.timedOut) return progress.testRunning ? 'timeout' : 'noresult';
  if (progress.crashed) return 'noresult';
  if (progress.success == true && r.exitCode == 0) return 'survived';
  if (progress.success == false || progress.failed.isNotEmpty) return 'killed';
  return 'noresult';
}
