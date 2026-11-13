import 'dart:io';

import 'package:qualidade_dart/src/commands.dart';
import 'package:qualidade_dart/src/mutate.dart';
import 'package:qualidade_dart/src/proc.dart';
import 'package:qualidade_dart/src/sites.dart';

const usage = '''
Usage: qd <crap|mutate|dry> [options] [file-or-directory-or-fragment ...]

qd crap     CRAP per function: CC² × (1 − cov)³ + CC (crap4go's formula)
  --lcov FILE            read this LCOV instead of running tests
  --from-cache           merge the per-test coverage qd mutate cached
  --no-coverage          complexity only; coverage and CRAP are N/A
  --test-command CMD     replaces flutter/dart test; {tests} and {coverage} expand
  --threshold N          exit 2 when the worst score is above N

qd mutate   mutation testing, one file at a time (mutate4go/mutator)
  --scan                 count sites only, run nothing
  --operators dart|go    dart: mutator's C-family set plus ??, ?. and if/if-not
                         go: mutate4go's set exactly (default dart)
  --max-workers N        private copies run in parallel (default ${'min(4, cores/2)'})
  --timeout-factor N     a mutant may take N × the baseline: the file's tests
                         run together on the code as written (default 10)
  --lines 12,40          only sites on these lines
  --mutate-all           rerun killed mutants of unchanged functions too
  --tests a_test.dart,…  candidate tests instead of every test that imports the file
  --no-compile-check     run mutants that do not compile instead of resolving them first
  --test-command CMD     replaces flutter/dart test; {tests} expands, and a
                         mutant's run puts --reporter json before the tests
  --verbose              print the failing tests of killed mutants
  Exit 0 all killed, 2 baseline failed, 3 a mutant survived,
  4 a mutant gave no result (twice no verdict) and none survived.

qd dry      structural duplicates (dryer: Jaccard of fingerprints)
  --threshold N          default 0.82
  --min-lines N          default 4
  --min-nodes N          default 20
  --dry4go               dry4go's normalization: the called name drops too,
                         and bare atoms are not fingerprints
  --edn                  print the EDN instead of text

Writes .metrics/crap.edn, .metrics/dry.edn and .metrics/mutate/*.edn
(uml-viewer's format) and keeps caches and journals in .qualidade/.''';

Future<void> main(List<String> argv) async {
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help') {
    print(usage);
    exit(argv.isEmpty ? 1 : 0);
  }
  final cmd = argv.first;
  final args = argv.sublist(1);
  // Each test run is a process group of its own, out of reach of a signal
  // sent to qd's group (a ^C, a closed terminal): qd passes it on and goes.
  for (final (signal, code) in const [
    (ProcessSignal.sigint, 130),
    (ProcessSignal.sigterm, 143),
    (ProcessSignal.sighup, 129),
  ]) {
    signal.watch().listen((_) async {
      if (cmd == 'mutate') stderr.writeln('\nInterrupted: the journal keeps what finished; run the same command to resume.');
      await killAll();
      exit(code);
    });
  }
  try {
    final code = switch (cmd) {
      'crap' => await runCrap(_crap(args)),
      'mutate' => await runMutate(_mutate(args)),
      'dry' => runDry(_dry(args)),
      _ => throw FormatException('unknown command: $cmd'),
    };
    exit(code);
  } on FormatException catch (e) {
    stderr.writeln('${e.message}\n\n$usage');
    exit(1);
  }
}

String _value(List<String> args, int i, String flag) {
  if (i >= args.length) throw FormatException('$flag needs a value');
  return args[i];
}

CrapOptions _crap(List<String> a) {
  final o = CrapOptions();
  for (var i = 0; i < a.length; i++) {
    switch (a[i]) {
      case '--lcov':
        o.lcov = _value(a, ++i, '--lcov');
      case '--from-cache':
        o.fromCache = true;
      case '--no-coverage':
        o.noCoverage = true;
      case '--test-command':
        o.testCommand = _value(a, ++i, '--test-command');
      case '--threshold':
        o.threshold = double.parse(_value(a, ++i, '--threshold'));
      default:
        if (a[i].startsWith('--')) throw FormatException('unknown option: ${a[i]}');
        o.args.add(a[i]);
    }
  }
  return o;
}

MutateOptions _mutate(List<String> a) {
  final o = MutateOptions();
  for (var i = 0; i < a.length; i++) {
    switch (a[i]) {
      case '--scan':
        o.scan = true;
      case '--operators':
        final v = _value(a, ++i, '--operators');
        o.set = switch (v) {
          'go' => OperatorSet.go,
          'dart' => OperatorSet.dart,
          _ => throw FormatException('--operators is dart or go'),
        };
      case '--max-workers':
        o.workers = int.parse(_value(a, ++i, '--max-workers'));
        if (o.workers < 1) throw FormatException('--max-workers needs a positive integer');
      case '--timeout-factor':
        o.timeoutFactor = double.parse(_value(a, ++i, '--timeout-factor'));
      case '--lines':
        o.lines = _value(a, ++i, '--lines').split(',').map(int.parse).toSet();
      case '--mutate-all':
        o.mutateAll = true;
      case '--tests':
        o.tests = _value(a, ++i, '--tests').split(',');
      case '--no-compile-check':
        o.compileCheck = false;
      case '--test-command':
        o.testCommand = _value(a, ++i, '--test-command');
      case '--verbose':
        o.verbose = true;
      default:
        if (a[i].startsWith('--')) throw FormatException('unknown option: ${a[i]}');
        o.files.add(a[i]);
    }
  }
  if (o.files.isEmpty) throw FormatException('qd mutate needs a source file');
  return o;
}

DryOptions _dry(List<String> a) {
  final o = DryOptions();
  for (var i = 0; i < a.length; i++) {
    switch (a[i]) {
      case '--threshold':
        o.threshold = double.parse(_value(a, ++i, '--threshold'));
      case '--min-lines':
        o.minLines = int.parse(_value(a, ++i, '--min-lines'));
      case '--min-nodes':
        o.minNodes = int.parse(_value(a, ++i, '--min-nodes'));
      case '--dry4go':
        o.dry4go = true;
      case '--edn':
        o.edn = true;
      default:
        if (a[i].startsWith('--')) throw FormatException('unknown option: ${a[i]}');
        o.args.add(a[i]);
    }
  }
  return o;
}
