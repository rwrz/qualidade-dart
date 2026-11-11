import 'package:qualidade_dart/src/units.dart';
import 'package:test/test.dart';

void main() {
  group('unitsOf', () {
    test('top-level functions, methods, getters, setters and constructors with logic', () {
      const source = '''
int add(int a, int b) => a + b;

class Board {
  final int size;
  final int cells;
  const Board(this.size) : cells = 0;
  Board.square(int n) : size = n, cells = n * n;
  Board.empty();
  int get area => size * size;
  set width(int v) {}
  bool operator ==(Object o) => o is Board && o.size == size;
  int _hidden() { return 1; }
  void abstractOne();
}

mixin Walker { void walk() { print('x'); } }
enum Dir { up; bool get vertical => true; }
extension Twice on int { int twice() => this * 2; }
extension on String { int len() => length; }
extension type Meters(int v) { int doubled() => v * 2; }
''';
      final units = unitsOf(source, 'lib/game/board.dart');
      final names = units.map((u) => '${u.namespace}#${u.name}').toList();
      expect(names, [
        'game.board#add',
        'game.board.Board#Board',
        'game.board.Board#Board.square',
        'game.board.Board#area',
        'game.board.Board#width=',
        'game.board.Board#operator==',
        'game.board.Board#_hidden',
        'game.board.Walker#walk',
        'game.board.Dir#vertical',
        'game.board.Twice#twice',
        'game.board.extension#len',
        'game.board.Meters#doubled',
      ]);
      final hidden = units.firstWhere((u) => u.name == '_hidden');
      expect(hidden.private, isTrue);
      expect(hidden.formId, 'defn-/_hidden');
      expect(units.first.formId, 'defn/add');
      expect(units.first.startLine, 1);
      expect(units.first.endLine, 1);
      final square = units.firstWhere((u) => u.name == 'Board.square');
      expect(square.startLine, 7);
    });

    test('a nested function or lambda belongs to the function that holds it', () {
      const source = '''
int outer(List<int> xs) {
  int inner(int x) => x + 1;
  return xs.map((x) => inner(x)).length;
}
''';
      final units = unitsOf(source, 'lib/a.dart');
      expect(units.map((u) => u.name), ['outer']);
      expect(units.single.endLine, 4);
    });

    test('a file outside lib keeps its path as the module', () {
      final units = unitsOf('void main() {}\n', 'bin/tool.dart');
      expect(units.single.namespace, 'bin.tool');
    });
  });
}
