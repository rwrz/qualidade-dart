import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/syntactic_entity.dart';
import 'package:analyzer/dart/ast/token.dart';

import 'edn.dart';
import 'units.dart';

/// A keyword of the normalized tree, printed the way Clojure prints one.
class _K {
  final String name;
  const _K(this.name);
}

const _symbol = _K('symbol');
const _literal = _K('literal');

/// dryer's operator list, plus the ones only Dart spells.
const _operators = {
  '+', '-', '*', '/', '%', '**', '==', '!=', '<', '>', '<=', '>=', '&&', '||', //
  '&', '|', '^', '<<', '>>', '>>>', '+=', '-=', '*=', '/=', '%=', '&=', '|=', '^=', //
  '<<=', '>>=', '>>>=', '!', '~', '++', '--', '??', '?.', '=', '=>', '?', //
  '~/', '~/=', '??=', '..', '?..', '...', '...?', '?[',
};

class DryEntry {
  final String file;
  final String name;
  final int startLine;
  final int endLine;
  final int nodes;
  final Set<String> fingerprints;

  DryEntry(this.file, this.name, this.startLine, this.endLine, this.nodes, this.fingerprints);
}

class Span {
  final String file;
  final String name;
  final int startLine;
  final int endLine;

  Span(this.file, this.name, this.startLine, this.endLine);
}

class Duplicate {
  final double score;
  final Span left;
  final Span right;
  final int leftNodes;
  final int rightNodes;

  Duplicate(this.score, this.left, this.right, this.leftNodes, this.rightNodes);
}

/// The units crapper scores, each reduced to dryer's fingerprint set.
/// [dry4go] is dry4go's normalization: the called name normalizes away
/// too, and only subtrees (not bare atoms) are fingerprints.
List<DryEntry> dryEntries(
  String source,
  String file, {
  int minLines = 4,
  int minNodes = 20,
  bool dry4go = false,
}) {
  final parsed = parseFile(source, file);
  final out = <DryEntry>[];
  for (final u in parsed.units) {
    final tree = _Normalizer(dry4go).norm(u.node);
    if (tree == null) continue;
    final nodes = _count(tree);
    if (u.endLine - u.startLine + 1 < minLines || nodes < minNodes) continue;
    out.add(DryEntry(file, '${_typeOf(u)}${u.name}', u.startLine, u.endLine, nodes, _fingerprints(tree, atoms: !dry4go)));
  }
  return out;
}

String _typeOf(Unit u) {
  final dot = u.namespace.lastIndexOf('.');
  final last = dot < 0 ? u.namespace : u.namespace.substring(dot + 1);
  if (last.isEmpty || last[0] != last[0].toUpperCase() || last[0] == '_' || u.name.startsWith('$last.')) {
    return '';
  }
  return '$last.';
}

class _Normalizer {
  final bool dropCallees;
  _Normalizer(this.dropCallees);

  Object? norm(SyntacticEntity e) {
    if (e is Token) return _token(e);
    final node = e as AstNode;
    if (node is Comment) return null;
    if (node is ParenthesizedExpression) return norm(node.expression);
    if (node is SimpleIdentifier) return _symbol;
    if (_isLiteral(node)) return _literal;
    if (node is InterpolationString) return _literal;
    if (node is MethodInvocation) return _call(node);
    if (node is FunctionExpressionInvocation) return _invoke(node);
    if (node is InstanceCreationExpression) return _creation(node);
    return _children(node);
  }

  Object? _token(Token t) {
    if (t.type == TokenType.IDENTIFIER) return _symbol;
    if (_operators.contains(t.lexeme)) return [_symbol, t.lexeme];
    return null;
  }

  List<Object> _children(AstNode node, {Map<SyntacticEntity, Object>? replace}) {
    final out = <Object>[_K(_tag(node))];
    for (final child in node.childEntities) {
      final value = replace != null && replace.containsKey(child) ? replace[child] : norm(child);
      if (value != null) out.add(value);
    }
    return out;
  }

  Object _name(String spelled) => dropCallees ? _symbol : [_symbol, spelled];

  Object _call(MethodInvocation node) => _children(node, replace: {node.methodName: _name(node.methodName.name)});

  Object _invoke(FunctionExpressionInvocation node) {
    final fn = node.function;
    final callee = switch (fn) {
      SimpleIdentifier() => _name(fn.name),
      PropertyAccess() => _children(fn, replace: {fn.propertyName: _name(fn.propertyName.name)}),
      PrefixedIdentifier() => _children(fn, replace: {fn.identifier: _name(fn.identifier.name)}),
      _ => norm(fn),
    };
    return _children(node, replace: {fn: callee ?? _symbol});
  }

  Object _creation(InstanceCreationExpression node) {
    final ctor = node.constructorName;
    final type = ctor.type;
    final spelled = [type.importPrefix?.name.lexeme, type.name.lexeme, ctor.name?.name].whereType<String>().join('.');
    return _children(node, replace: {ctor: _name(spelled)});
  }
}

bool _isLiteral(AstNode node) =>
    node is IntegerLiteral ||
    node is DoubleLiteral ||
    node is SimpleStringLiteral ||
    node is BooleanLiteral ||
    node is NullLiteral ||
    node is SymbolLiteral ||
    (node is AdjacentStrings && node.strings.every((s) => s is SimpleStringLiteral));

String _tag(AstNode node) {
  final t = node.runtimeType.toString();
  return t.endsWith('Impl') ? t.substring(0, t.length - 4) : t;
}

int _count(Object node) {
  if (node is! List) return 1;
  var total = 1;
  for (final c in node) {
    total += _count(c);
  }
  return total;
}

/// dry4clj's fingerprint set: the printed form of every subtree and atom.
Set<String> _fingerprints(Object tree, {bool atoms = true}) {
  final out = <String>{};
  _print(tree, out, atoms);
  return out;
}

String _print(Object node, Set<String> out, bool atoms) {
  final String text;
  if (node is _K) {
    text = ':${node.name}';
  } else if (node is String) {
    text = '"${node.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
  } else {
    text = '[${(node as List).map((c) => _print(c as Object, out, atoms)).join(' ')}]';
  }
  if (atoms || node is List) out.add(text);
  return text;
}

double jaccard(Set<String> a, Set<String> b) {
  final union = a.union(b).length;
  if (union == 0) return 0;
  return a.intersection(b).length / union;
}

List<Duplicate> findDuplicates(List<DryEntry> entries, {double threshold = 0.82}) {
  final found = <Duplicate>[];
  for (var i = 0; i < entries.length; i++) {
    for (var j = i + 1; j < entries.length; j++) {
      final l = entries[i], r = entries[j];
      if (l.file == r.file && l.startLine == r.startLine && l.endLine == r.endLine) continue;
      final s = jaccard(l.fingerprints, r.fingerprints);
      if (s < threshold) continue;
      found.add(Duplicate(
        s,
        Span(l.file, l.name, l.startLine, l.endLine),
        Span(r.file, r.name, r.startLine, r.endLine),
        l.nodes,
        r.nodes,
      ));
    }
  }
  found.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) return byScore;
    final byFile = a.left.file.compareTo(b.left.file);
    if (byFile != 0) return byFile;
    final byLine = a.left.startLine.compareTo(b.left.startLine);
    if (byLine != 0) return byLine;
    final byRight = a.right.file.compareTo(b.right.file);
    return byRight != 0 ? byRight : a.right.startLine.compareTo(b.right.startLine);
  });
  return found;
}

String formatDryText(List<Duplicate> found) {
  if (found.isEmpty) return 'No duplicate candidates found.\n';
  String span(Span s) => '${s.file}:${s.startLine}-${s.endLine}  ${s.name}';
  return '${found.map((d) => 'DUPLICATE score=${d.score.toStringAsFixed(2)}\n  ${span(d.left)}\n  ${span(d.right)}').join('\n\n')}\n';
}

/// `.metrics/dry.edn` in dryer's shape.
String renderDryEdn(List<Duplicate> found) {
  String span(Span s) => '{:file ${ednString(s.file)}, :start-line ${s.startLine}, :end-line ${s.endLine}}';
  final rows = found.map((d) => ' {:score ${d.score.toStringAsFixed(12).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '.0')}\n'
      '  :language "dart"\n'
      '  :left ${span(d.left)}\n'
      '  :right ${span(d.right)}\n'
      '  :left-nodes ${d.leftNodes}\n'
      '  :right-nodes ${d.rightNodes}}');
  return '{:candidates [\n${rows.join('\n')}\n]}\n';
}
