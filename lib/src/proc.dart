import 'dart:async';
import 'dart:convert';
import 'dart:io';

class RunResult {
  final int? exitCode;
  final Duration elapsed;
  final String tail;

  /// The `[E]` lines of a `dart test`/`flutter test` run: the tests that failed.
  final List<String> failed;

  RunResult(this.exitCode, this.elapsed, this.tail, this.failed);

  bool get timedOut => exitCode == null;
}

final _live = <int>{};

/// Runs [cmd] and kills its whole process tree when [timeout] passes:
/// `flutter test` leaves a `flutter_tester` child that a plain kill misses.
Future<RunResult> runTimed(List<String> cmd, String dir, Duration? timeout) async {
  final watch = Stopwatch()..start();
  final process = await Process.start(cmd.first, cmd.sublist(1), workingDirectory: dir);
  _live.add(process.pid);
  final out = <String>[];
  final failed = <String>[];
  void keep(String line) {
    if (line.contains('[E]') && failed.length < 20) failed.add(line);
    out.add(line);
    if (out.length > 60) out.removeAt(0);
  }

  final a = process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(keep);
  final b = process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(keep);
  int? code;
  if (timeout == null) {
    code = await process.exitCode;
  } else {
    code = await process.exitCode.timeout(timeout, onTimeout: () async {
      await killTree(process.pid);
      await process.exitCode;
      return -999999;
    });
    if (code == -999999) code = null;
  }
  await a.cancel();
  await b.cancel();
  _live.remove(process.pid);
  return RunResult(code, watch.elapsed, out.join('\n'), failed);
}

Future<void> killTree(int pid) async {
  final children = await Process.run('pgrep', ['-P', '$pid']);
  for (final line in (children.stdout as String).split('\n')) {
    final child = int.tryParse(line.trim());
    if (child != null) await killTree(child);
  }
  Process.killPid(pid, ProcessSignal.sigkill);
}

Future<void> killAll() async {
  for (final pid in [..._live]) {
    await killTree(pid);
  }
}
