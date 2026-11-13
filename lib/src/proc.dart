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

/// Process groups of the runs still going, for an interrupt to kill.
final _live = <int>{};

/// The shell starts the command as a job (`set -m`), in a process group of
/// its own, and says which. `flutter test` starts `frontend_server` and
/// `flutter_tester`; one whose parent dies goes to launchd, out of reach of
/// a walk down from the parent's pid, but it keeps the group. The command
/// writes its errors on fd 3; the shell's own job notices ("Done", "Killed")
/// go nowhere.
const _asGroup = r'exec 3>&2 2>/dev/null; set -m; "$@" 2>&3 3>&- & echo "qd-group $!" >&3; wait $!';
final _groupLine = RegExp(r'^qd-group (\d+)$');

/// Runs [cmd] and kills its whole process group when [timeout] passes, and
/// again when it ends, so nothing it started outlives it.
Future<RunResult> runTimed(List<String> cmd, String dir, Duration? timeout,
    {void Function(String line)? onLine}) async {
  final watch = Stopwatch()..start();
  final process = await Process.start('/bin/sh', ['-c', _asGroup, 'sh', ...cmd], workingDirectory: dir);
  int? group;
  final out = <String>[];
  final failed = <String>[];
  void keep(String line) {
    final g = _groupLine.firstMatch(line);
    if (g != null && group == null) {
      group = int.parse(g.group(1)!);
      _live.add(group!);
      return;
    }
    onLine?.call(line);
    if (line.contains('[E]') && failed.length < 20) failed.add(line);
    out.add(line);
    if (out.length > 60) out.removeAt(0);
  }

  final read = [Completer<void>(), Completer<void>()];
  final a = process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(keep, onDone: read[0].complete);
  final b = process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(keep, onDone: read[1].complete);
  var gaveUp = false;
  final code = await (timeout == null
      ? process.exitCode
      : process.exitCode.timeout(timeout, onTimeout: () {
          gaveUp = true;
          _kill(group);
          return process.exitCode;
        }));
  _kill(group);
  _live.remove(group);
  // The exit can come before the last lines are read; a pipe some process
  // outside the group still holds must not keep the run open.
  await Future.wait([for (final r in read) r.future]).timeout(const Duration(seconds: 10), onTimeout: () => const []);
  await a.cancel();
  await b.cancel();
  return RunResult(gaveUp ? null : code, watch.elapsed, out.join('\n'), failed);
}

/// A negative pid names the process group.
void _kill(int? group) {
  if (group != null) Process.killPid(-group, ProcessSignal.sigkill);
}

Future<void> killAll() async {
  for (final g in [..._live]) {
    _kill(g);
  }
}
