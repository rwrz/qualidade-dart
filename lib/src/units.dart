import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:path/path.dart' as p;

/// One function, method, getter, setter, operator or constructor: the unit
/// crapper scores, mutator groups its sites by, and dryer compares.
class Unit {
  final String name;
  final String namespace;
  final String file;
  final int start;
  final int end;
  final int startLine;
  final int endLine;
  final bool private;
  final int complexity;
  final AstNode node;
  final String text;

  Unit({
    required this.name,
    required this.namespace,
    required this.file,
    required this.start,
    required this.end,
    required this.startLine,
    required this.endLine,
    required this.private,
    required this.complexity,
    required this.node,
    required this.text,
  });

  /// The id uml-viewer splits into an operation name.
  String get formId => private ? 'defn-/$name' : 'defn/$name';
}

class ParsedFile {
  final String file;
  final String source;
  final CompilationUnit unit;
  final LineInfo lineInfo;
  final List<Unit> units;

  ParsedFile(this.file, this.source, this.unit, this.lineInfo, this.units);

  int lineOf(int offset) => lineInfo.getLocation(offset).lineNumber;

  Unit? unitAt(int offset) {
    for (final u in units) {
      if (offset >= u.start && offset < u.end) return u;
    }
    return null;
  }
}

ParsedFile parseFile(String source, String file) {
  final result = parseString(content: source, path: file, throwIfDiagnostics: false);
  final lineInfo = result.lineInfo;
  final module = moduleOf(file);
  final collector = _UnitCollector(source, file, module, lineInfo);
  result.unit.accept(collector);
  collector.units.sort((a, b) => a.start.compareTo(b.start));
  return ParsedFile(file, source, result.unit, lineInfo, collector.units);
}

List<Unit> unitsOf(String source, String file) => parseFile(source, file).units;

/// `lib/game/board.dart` is `game.board`, the dotted module path crapper uses
/// for TypeScript; a file outside `lib` keeps its directory.
String moduleOf(String file) {
  var rel = p.posix.normalize(file.replaceAll('\\', '/'));
  final libAt = rel.lastIndexOf('lib/');
  if (rel.startsWith('lib/')) {
    rel = rel.substring(4);
  } else if (libAt > 0 && rel[libAt - 1] == '/') {
    rel = rel.substring(libAt + 4);
  }
  if (rel.endsWith('.dart')) rel = rel.substring(0, rel.length - 5);
  return rel.replaceAll('/', '.');
}

class _UnitCollector extends RecursiveAstVisitor<void> {
  final String source;
  final String file;
  final String module;
  final LineInfo lineInfo;
  final units = <Unit>[];

  _UnitCollector(this.source, this.file, this.module, this.lineInfo);

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.parent is CompilationUnit && node.functionExpression.body is! EmptyFunctionBody) {
      _add(node, node.name.lexeme, module);
    }
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (node.body is EmptyFunctionBody || node.body is NativeFunctionBody) return;
    var name = node.name.lexeme;
    if (node.isSetter) name = '$name=';
    if (node.isOperator) name = 'operator$name';
    _add(node, name, '$module.${_container(node)}');
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    final hasBody = node.body is! EmptyFunctionBody;
    if (!hasBody && node.initializers.isEmpty) return;
    final type = _container(node);
    final name = node.name == null ? type : '$type.${node.name!.lexeme}';
    _add(node, name, '$module.$type');
  }

  String _container(AstNode node) {
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      switch (n) {
        case ClassDeclaration():
          return n.namePart.typeName.lexeme;
        case EnumDeclaration():
          return n.namePart.typeName.lexeme;
        case ExtensionTypeDeclaration():
          return n.namePart.typeName.lexeme;
        case MixinDeclaration():
          return n.name.lexeme;
        case ExtensionDeclaration():
          return n.name?.lexeme ?? 'extension';
      }
    }
    return 'top';
  }

  void _add(AnnotatedNode node, String name, String namespace) {
    final start = node.firstTokenAfterCommentAndMetadata.offset;
    final end = node.end;
    final shortName = name.contains('.') ? name.substring(name.lastIndexOf('.') + 1) : name;
    units.add(Unit(
      name: name,
      namespace: namespace,
      file: file,
      start: start,
      end: end,
      startLine: lineInfo.getLocation(start).lineNumber,
      endLine: lineInfo.getLocation(end).lineNumber,
      private: shortName.startsWith('_') || name.startsWith('_'),
      complexity: complexityOf(node),
      node: node,
      text: source.substring(start, end),
    ));
  }
}

/// McCabe: 1 plus each decision. The decisions are crap4java's (`if`, loops,
/// `catch`, `?:`, each switch label with `default`, `&&`, `||`) plus `??` and
/// `?.`, which crapper adds for TypeScript. Dart adds collection `if`/`for`
/// (the branches of a build method), each switch-expression case, and a
/// `when` guard, which is an `if` on a case.
int complexityOf(AstNode node) {
  final v = _Complexity();
  node.visitChildren(v);
  return v.score;
}

class _Complexity extends RecursiveAstVisitor<void> {
  int score = 1;

  void _guard(GuardedPattern? g) {
    if (g?.whenClause != null) score++;
  }

  @override
  void visitIfStatement(IfStatement node) {
    score++;
    _guard(node.caseClause?.guardedPattern);
    super.visitIfStatement(node);
  }

  @override
  void visitIfElement(IfElement node) {
    score++;
    _guard(node.caseClause?.guardedPattern);
    super.visitIfElement(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    score++;
    super.visitForStatement(node);
  }

  @override
  void visitForElement(ForElement node) {
    score++;
    super.visitForElement(node);
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    score++;
    super.visitWhileStatement(node);
  }

  @override
  void visitDoStatement(DoStatement node) {
    score++;
    super.visitDoStatement(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    score++;
    super.visitCatchClause(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    score++;
    super.visitConditionalExpression(node);
  }

  @override
  void visitSwitchCase(SwitchCase node) {
    score++;
    super.visitSwitchCase(node);
  }

  @override
  void visitSwitchDefault(SwitchDefault node) {
    score++;
    super.visitSwitchDefault(node);
  }

  @override
  void visitSwitchPatternCase(SwitchPatternCase node) {
    score++;
    _guard(node.guardedPattern);
    super.visitSwitchPatternCase(node);
  }

  @override
  void visitSwitchExpressionCase(SwitchExpressionCase node) {
    score++;
    _guard(node.guardedPattern);
    super.visitSwitchExpressionCase(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    final t = node.operator.type;
    if (t == TokenType.AMPERSAND_AMPERSAND || t == TokenType.BAR_BAR || t == TokenType.QUESTION_QUESTION) {
      score++;
    }
    super.visitBinaryExpression(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (node.isNullAware) score++;
    super.visitPropertyAccess(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.isNullAware) score++;
    super.visitMethodInvocation(node);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    if (node.isNullAware) score++;
    super.visitIndexExpression(node);
  }

  @override
  void visitCascadeExpression(CascadeExpression node) {
    if (node.isNullAware) score++;
    super.visitCascadeExpression(node);
  }
}
