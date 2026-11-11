import 'package:qualidade_dart/src/bundle.dart';
import 'package:test/test.dart';

void main() {
  test('one entry imports each test and runs its main in a group of its name', () {
    final b = bundleSource(['test/features/a_test.dart', 'test/b_test.dart']);
    expect(b, contains("import 'features/a_test.dart' as t0;"));
    expect(b, contains("import 'b_test.dart' as t1;"));
    expect(b, contains("group('test/features/a_test.dart', () { t0.main(); });"));
    expect(b, contains("group('test/b_test.dart', () { t1.main(); });"));
    expect(bundlePath, 'test/qd_bundle_test.dart');
  });
}
