import 'package:qualidade_dart/src/sites.dart';
import 'package:qualidade_dart/src/units.dart';
import 'package:test/test.dart';

List<String> mutants(String source, {OperatorSet set = OperatorSet.dart}) {
  final parsed = parseFile(source, 'lib/a.dart');
  return discoverSites(parsed, set: set).map((s) => '${s.category} ${s.apply(source).trim()}').toList();
}

void main() {
  group('the mutate4java set, spelled in Dart', () {
    test('arithmetic, comparison, equality and logical swap their operator', () {
      expect(mutants('bool f(int a, int b) => a + b > a - b && a * b <= a / b || a == b;'), [
        'arithmetic bool f(int a, int b) => a - b > a - b && a * b <= a / b || a == b;',
        'comparison bool f(int a, int b) => a + b >= a - b && a * b <= a / b || a == b;',
        'arithmetic bool f(int a, int b) => a + b > a + b && a * b <= a / b || a == b;',
        'logical bool f(int a, int b) => a + b > a - b || a * b <= a / b || a == b;',
        'arithmetic bool f(int a, int b) => a + b > a - b && a / b <= a / b || a == b;',
        'comparison bool f(int a, int b) => a + b > a - b && a * b < a / b || a == b;',
        'arithmetic bool f(int a, int b) => a + b > a - b && a * b <= a * b || a == b;',
        'logical bool f(int a, int b) => a + b > a - b && a * b <= a / b && a == b;',
        'equality bool f(int a, int b) => a + b > a - b && a * b <= a / b || a != b;',
      ]);
    });

    test('true and false flip, 0 and 1 flip, other numbers stay', () {
      expect(mutants('int f(bool x) => x == true ? 0 : 1 + 2;'), [
        'equality int f(bool x) => x != true ? 0 : 1 + 2;',
        'boolean int f(bool x) => x == false ? 0 : 1 + 2;',
        'constant int f(bool x) => x == true ? 1 : 1 + 2;',
        'constant int f(bool x) => x == true ? 0 : 0 + 2;',
        'arithmetic int f(bool x) => x == true ? 0 : 1 - 2;',
      ]);
    });

    test('a prefix ! and a unary minus are deleted', () {
      expect(mutants('int f(bool c, int a) => !c ? -a : a;'), [
        'unary int f(bool c, int a) => c ? -a : a;',
        'unary int f(bool c, int a) => !c ? a : a;',
      ]);
    });
  });

  group('what Dart adds', () {
    test('?? keeps only the fallback; ?. asserts the receiver', () {
      expect(mutants('int f(String? s) => s?.trim().length ?? 0;'), [
        'null int f(String? s) => 0;',
        'null int f(String? s) => s!.trim().length ?? 0;',
        'constant int f(String? s) => s?.trim().length ?? 1;',
      ]);
      expect(mutants('Object? f(List<int>? l) => l?[0];'), [
        'null Object? f(List<int>? l) => l![0];',
        'constant Object? f(List<int>? l) => l?[1];',
      ]);
    });

    test('an if, a collection if, a ?: and a when guard are negated, as clj-mutate turns if into if-not', () {
      expect(mutants('''
List<int> f(bool a, Object o) {
  if (a) return [];
  return [if (a) 2, if (o case int n when n.isEven) n];
}'''), [
        'conditional List<int> f(bool a, Object o) {\n  if (!(a)) return [];\n  return [if (a) 2, if (o case int n when n.isEven) n];\n}',
        'conditional List<int> f(bool a, Object o) {\n  if (a) return [];\n  return [if (!(a)) 2, if (o case int n when n.isEven) n];\n}',
        'conditional List<int> f(bool a, Object o) {\n  if (a) return [];\n  return [if (a) 2, if (o case int n when !(n.isEven)) n];\n}',
      ]);
    });

    test('a condition that already has its own negation is not negated twice', () {
      final m = mutants('void f(bool a, int x) { if (!a) {} if (x == 1) {} }');
      expect(m.where((s) => s.startsWith('conditional')), isEmpty);
    });

    test('relational patterns and switch guards', () {
      expect(mutants("String f(int x) => switch (x) { < 0 => 'n', _ => 'p' };"), [
        "comparison String f(int x) => switch (x) { <= 0 => 'n', _ => 'p' };",
        "constant String f(int x) => switch (x) { < 1 => 'n', _ => 'p' };",
      ]);
    });

    test('metadata is not code that runs', () {
      expect(mutants('@Since(1)\nvoid f() {}'), isEmpty);
    });
  });

  group('the mutate4go set', () {
    test('drops / -> *, the unary deletions and the Dart additions', () {
      final m = mutants('int f(int a, int? b, bool c) { if (c) return a ~/ 2; return !c ? -a : (a / 1).round() + (b ?? 0); }',
          set: OperatorSet.go);
      expect(m.map((s) => s.split(' ').first).toSet(), {'constant', 'arithmetic'});
      expect(m.where((s) => s.contains('a * 1')), isEmpty);
    });
  });

  group('a site', () {
    test('knows its line, its unit, and an id that survives edits elsewhere', () {
      const source = 'int f(int a) {\n  return a + 1;\n}\n';
      final site = discoverSites(parseFile(source, 'lib/a.dart')).first;
      expect(site.line, 2);
      expect(site.unit!.name, 'f');
      final moved = discoverSites(parseFile('// a comment\n$source', 'lib/a.dart')).first;
      expect(moved.id, site.id);
      expect(moved.line, 3);
      expect(site.description, '`+` -> `-`');
    });
  });
}
