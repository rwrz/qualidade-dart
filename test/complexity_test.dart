import 'package:qualidade_dart/src/units.dart';
import 'package:test/test.dart';

int cc(String body) {
  final units = unitsOf('$body\n', 'lib/a.dart');
  return units.single.complexity;
}

void main() {
  group('cyclomatic complexity (crap4java rules, plus ?? and ?. as crapper does for TypeScript)', () {
    test('a straight function is 1', () {
      expect(cc('int f(int a) { return a + 1; }'), 1);
    });

    test('if, loops and catch add one each; else and finally do not', () {
      expect(cc('''
void f(List<int> xs) {
  if (xs.isEmpty) { return; } else { print(1); }
  for (var i = 0; i < 3; i++) {}
  for (final x in xs) {}
  while (xs.isEmpty) {}
  do {} while (xs.isEmpty);
  try { print(2); } on StateError catch (e) {} catch (e) {} finally {}
}'''), 1 + 1 + 2 + 2 + 2);
    });

    test('each switch label counts, default included, as Java and Go count them', () {
      expect(cc('''
int f(int x) {
  switch (x) {
    case 1:
      return 1;
    case 2:
    case 3:
      return 2;
    default:
      return 3;
  }
}'''), 5);
    });

    test('a switch expression counts each case, and a when guard adds one', () {
      expect(cc('''
String f(Object o) => switch (o) {
  int n when n > 0 => 'pos',
  int() => 'int',
  _ => 'other',
};'''), 1 + 3 + 1);
    });

    test('pattern switch statement cases and if-case with guard', () {
      expect(cc('''
void f(Object o) {
  switch (o) {
    case int n when n > 1:
      print(n);
    case String _:
      print(o);
  }
  if (o case int n when n > 2) print(n);
}'''), 1 + 2 + 1 + 1 + 1);
    });

    test('?:, &&, ||, ?? and each ?. add one', () {
      expect(cc('''
int f(String? s, bool a, bool b) {
  final x = a && b || a ? 1 : 0;
  return (s?.length ?? 0) + (s?.trim().length ?? x);
}'''), 1 + 3 + 2 + 2);
    });

    test('collection if and collection for are branches of a build method', () {
      expect(cc('''
List<int> f(bool a, List<int> xs) => [
  if (a) 1 else 2,
  for (final x in xs) x,
];'''), 3);
    });

    test('a pattern alternative is one label, like a Go case with two values', () {
      expect(cc('''
int f(int x) {
  switch (x) {
    case 1 || 2:
      return 1;
  }
  return 0;
}'''), 2);
    });

    test('lambdas and local functions count toward the function that holds them', () {
      expect(cc('''
int f(List<int> xs) {
  bool odd(int x) => x.isOdd && x > 0;
  return xs.where((x) => x > 1 ? odd(x) : false).length;
}'''), 1 + 1 + 1);
    });

    test('a constructor initializer list counts', () {
      final units = unitsOf('''
class A {
  final int v;
  A(int? x) : v = x ?? 0;
}
''', 'lib/a.dart');
      expect(units.single.complexity, 2);
    });
  });
}
