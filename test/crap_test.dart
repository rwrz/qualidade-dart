import 'package:qualidade_dart/src/crap.dart';
import 'package:qualidade_dart/src/lcov.dart';
import 'package:test/test.dart';

void main() {
  group('score', () {
    test('is the crap4go formula CC^2 * (1 - cov)^3 + CC', () {
      expect(crapScore(5, 100), 5);
      expect(crapScore(5, 0), 30);
      expect(crapScore(12, 45), closeTo(12 * 12 * 0.55 * 0.55 * 0.55 + 12, 1e-9));
      expect(crapScore(3, null), isNull);
    });
  });

  group('lcov', () {
    const report = '''
SF:lib/a.dart
DA:1,1
DA:2,0
DA:3,4
DA:10,0
end_of_record
SF:/abs/project/lib/deep/b.dart
DA:5,1
BRDA:5,0,0,1
BRDA:5,0,1,0
end_of_record
''';

    test('a function scores the share of its hit lines', () {
      final cov = Lcov.parse(report);
      expect(cov.percentFor('lib/a.dart', 1, 3), closeTo(200 / 3, 1e-9));
      expect(cov.percentFor('lib/a.dart', 10, 12), 0);
    });

    test('a range without coverable lines scores 0, as crapper does', () {
      final cov = Lcov.parse(report);
      expect(cov.percentFor('lib/a.dart', 20, 30), 0);
    });

    test('a file the report does not mention scores 0', () {
      final cov = Lcov.parse(report);
      expect(cov.percentFor('lib/missing.dart', 1, 3), 0);
    });

    test('branch records win over line hits inside a function', () {
      final cov = Lcov.parse(report);
      expect(cov.percentFor('lib/deep/b.dart', 1, 9), 50);
    });

    test('paths match by suffix', () {
      final cov = Lcov.parse(report);
      expect(cov.fileFor('/other/root/lib/a.dart'), isNotNull);
      expect(cov.fileFor('deep/b.dart'), isNotNull);
      expect(cov.fileFor('lib/b.dart'), isNull);
    });

    test('a line is hit, missed, or not coverable', () {
      final file = Lcov.parse(report).fileFor('lib/a.dart')!;
      expect(file.hits(1), 1);
      expect(file.hits(2), 0);
      expect(file.hits(4), isNull);
    });
  });

  group('report', () {
    test('worst score first, unscored last, and the snapshot uml-viewer reads', () {
      final entries = sortEntries([
        CrapEntry(name: 'b', namespace: 'm', complexity: 2, coverage: 100, file: 'lib/m.dart', line: 3),
        CrapEntry(name: 'a', namespace: 'm', complexity: 4, coverage: 0, file: 'lib/m.dart', line: 1),
        CrapEntry(name: 'c', namespace: 'm', complexity: 9, coverage: null, file: 'lib/m.dart', line: 9),
      ]);
      expect(entries.map((e) => e.name), ['a', 'b', 'c']);
      final edn = renderCrapEdn(entries);
      expect(edn, contains('{:name "a", :namespace "m", :complexity 4, :coverage 0.0, :crap 20.0}'));
      expect(edn, contains(':coverage nil, :crap nil'));
      final text = formatCrapReport(entries);
      expect(text, contains('lib/m.dart:1'));
      expect(text, contains('20.0'));
    });
  });
}
