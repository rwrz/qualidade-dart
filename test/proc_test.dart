import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:qualidade_dart/src/proc.dart';
import 'package:test/test.dart';

bool _alive(int pid) {
  final stat = Process.runSync('ps', ['-o', 'stat=', '-p', '$pid']).stdout.toString().trim();
  return stat.isNotEmpty && !stat.startsWith('Z');
}

void main() {
  late Directory dir;
  late File pids;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('qd_proc');
    pids = File(p.join(dir.path, 'pids'));
  });
  tearDown(() {
    if (pids.existsSync()) {
      for (final pid in pids.readAsLinesSync().map(int.tryParse).whereType<int>()) {
        Process.killPid(pid, ProcessSignal.sigkill);
      }
    }
    dir.deleteSync(recursive: true);
  });

  // `( … & )` leaves its sleep with launchd as its parent at once, as a
  // `flutter_tester` is left when the `flutter test` above it dies.
  const orphan = r'(sleep 60 & echo $! >> pids)';

  test('a run given up at its limit takes with it what it left to launchd', () async {
    final r = await runTimed(['/bin/sh', '-c', '$orphan; sleep 60'], dir.path, const Duration(seconds: 1));
    expect(r.timedOut, isTrue);
    expect(r.elapsed, lessThan(const Duration(seconds: 5)));
    final left = pids.readAsLinesSync().map(int.parse).toList();
    expect(left, hasLength(1));
    expect(left.where(_alive), isEmpty);
  });

  test('a run that ends takes with it what it left to launchd', () async {
    final r = await runTimed(['/bin/sh', '-c', orphan], dir.path, const Duration(seconds: 30));
    expect(r.exitCode, 0);
    final left = pids.readAsLinesSync().map(int.parse).toList();
    expect(left, hasLength(1));
    expect(left.where(_alive), isEmpty);
  });
}
