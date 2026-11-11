import 'package:qualidade_dart/src/dry.dart';
import 'package:test/test.dart';

List<DryEntry> entries(String source, {bool dry4go = false}) =>
    dryEntries(source, 'lib/a.dart', minLines: 1, minNodes: 1, dry4go: dry4go);

double score(String source, {bool dry4go = false}) {
  final e = entries(source, dry4go: dry4go);
  expect(e, hasLength(2));
  return jaccard(e[0].fingerprints, e[1].fingerprints);
}

void main() {
  group('normalization (dryer: the call, the operator and the shape stay)', () {
    test('locals, parameters and the function name drop out', () {
      expect(score('''
List<int> alpha(List<int> xs) {
  final ys = filter(xs, odd);
  return map(ys, inc);
}
List<int> beta(List<int> items) {
  final kept = filter(items, even);
  return map(kept, dec);
}
'''), 1.0);
    });

    test('the called function or method stays', () {
      final s = score('''
int alpha(List<int> xs) {
  final ys = filter(xs, odd);
  return ys.length;
}
int beta(List<int> xs) {
  final ys = where(xs, odd);
  return ys.length;
}
''');
      expect(s, lessThan(1.0));
      expect(s, greaterThan(0.5));
    });

    test('a method call keeps its name; a field read does not', () {
      expect(score('''
int alpha(Order order) {
  return order.total + order.lines.fold(0, add);
}
int beta(Row row) {
  return row.amount + row.items.fold(1, add);
}
'''), 1.0);
      expect(score('''
int alpha(Order order) => order.lines.fold(0, add);
int beta(Order order) => order.lines.reduce(add);
'''), lessThan(1.0));
    });

    test('the operator stays', () {
      expect(score('''
int alpha(int a, int b) { return a + b; }
int beta(int a, int b) { return a - b; }
'''), lessThan(1.0));
    });

    test('dry4go mode drops the called name too', () {
      expect(score('''
int alpha(List<int> xs) {
  final ys = filter(xs, odd);
  return ys.length;
}
int beta(List<int> xs) {
  final ys = where(xs, odd);
  return ys.length;
}
''', dry4go: true), 1.0);
    });

    test('dry4go mode fingerprints subtrees only, so one changed leaf weighs more', () {
      const src = '''
int alpha(List<int> xs) {
  var n = 0;
  for (final x in xs) {
    if (x > 0) n = n + 1;
  }
  return n;
}
int beta(List<int> xs) {
  var n = 0;
  for (final x in xs) {
    if (x > 0) n = n + x;
  }
  return n;
}
''';
      expect(score(src, dry4go: true), lessThan(score(src)));
    });

    test('a constructor call keeps the type it builds', () {
      expect(score('''
Widget alpha(String t) { return Text(t); }
Widget beta(String t) { return Icon(t); }
'''), lessThan(1.0));
    });
  });

  group('pairs', () {
    test('pairs above the threshold, closest first, with the default filters', () {
      const source = '''
int alpha(List<int> xs) {
  var total = 0;
  for (final x in xs) {
    if (x.isOdd) total += x * 2;
  }
  return total;
}

int beta(List<int> items) {
  var sum = 0;
  for (final i in items) {
    if (i.isOdd) sum += i * 3;
  }
  return sum;
}

int small(int a) => a + 1;
''';
      final found = findDuplicates(dryEntries(source, 'lib/a.dart'), threshold: 0.82);
      expect(found, hasLength(1));
      expect(found.single.score, 1.0);
      expect(found.single.left.startLine, 1);
      expect(found.single.right.startLine, 9);
      final text = formatDryText(found);
      expect(text, contains('DUPLICATE score=1.00'));
      expect(text, contains('lib/a.dart:1-7  alpha'));
      expect(text, contains('lib/a.dart:9-15  beta'));
      final edn = renderDryEdn(found);
      expect(edn, contains(':language "dart"'));
      expect(edn, contains(':left {:file "lib/a.dart", :start-line 1, :end-line 7}'));
    });
  });
}
