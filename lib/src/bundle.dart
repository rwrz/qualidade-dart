/// One test entry that runs several test files, so a mutant pays one
/// compile of the shared imports instead of one per file (butcher's "test
/// entries"). It sits at test/, so a golden path relative to a test file in
/// a subdirectory would resolve differently: leave it off for golden suites.
const bundlePath = 'test/qd_bundle_test.dart';

String bundleSource(List<String> tests, {bool flutter = false}) {
  final b = StringBuffer()
    ..writeln(flutter ? "import 'package:flutter_test/flutter_test.dart';" : "import 'package:test/test.dart';");
  for (var i = 0; i < tests.length; i++) {
    b.writeln("import '${tests[i].substring('test/'.length)}' as t$i;");
  }
  b.writeln('void main() {');
  for (var i = 0; i < tests.length; i++) {
    b.writeln("  group('${tests[i]}', () { t$i.main(); });");
  }
  b.writeln('}');
  return b.toString();
}
