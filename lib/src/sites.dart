import 'dart:convert';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'units.dart';

/// `go` is mutate4go's set exactly. `dart` is the mutate4java set that
/// mutator uses for every C-family language, plus what Dart spells on its
/// own: `??`, `?.`, and clj-mutate's if/if-not on conditions.
enum OperatorSet { go, dart }

class Site {
  final String file;
  final int start;
  final int end;
  final String original;
  final String replacement;
  final String category;
  final int line;
  final Unit? unit;

  /// Where to look when [line] itself carries no coverage record, innermost
  /// first: the statements that hold the site (their line record), and the
  /// branch bodies that hold it (their branch-entry record).
  final List<Anchor> anchorLines;

  Site({
    required this.file,
    required this.start,
    required this.end,
    required this.original,
    required this.replacement,
    required this.category,
    required this.line,
    required this.unit,
    required this.anchorLines,
  });

  String apply(String source) => source.replaceRange(start, end, replacement);

  String get description => '`${_short(original)}` -> `${_short(replacement)}`';

  String get formId => unit?.formId ?? 'top';
  String get namespace => unit?.namespace ?? moduleOf(file);

  /// Offsets are relative to the unit, so an edit above it keeps the id;
  /// the unit's hash says whether the id's outcome still holds.
  String get id {
    final base = unit?.start ?? 0;
    return jsonEncode([file, namespace, formId, start - base, end - base, original, replacement]);
  }
}

/// A line to consult for coverage: a statement's line record, or (for a
/// branch body) whether the VM saw the branch entered.
class Anchor {
  final int line;
  final bool branch;
  const Anchor(this.line, this.branch);

  @override
  bool operator ==(Object other) => other is Anchor && other.line == line && other.branch == branch;

  @override
  int get hashCode => Object.hash(line, branch);
}

String _short(String s) {
  final one = s.replaceAll(RegExp(r'\s+'), ' ');
  return one.length > 40 ? '${one.substring(0, 37)}...' : one;
}

const _binary = {
  '+': ('-', 'arithmetic'),
  '-': ('+', 'arithmetic'),
  '*': ('/', 'arithmetic'),
  '/': ('*', 'arithmetic'),
  '>': ('>=', 'comparison'),
  '>=': ('>', 'comparison'),
  '<': ('<=', 'comparison'),
  '<=': ('<', 'comparison'),
  '==': ('!=', 'equality'),
  '!=': ('==', 'equality'),
  '&&': ('||', 'logical'),
  '||': ('&&', 'logical'),
};

List<Site> discoverSites(ParsedFile parsed, {OperatorSet set = OperatorSet.dart}) {
  final v = _SiteVisitor(parsed, set);
  parsed.unit.accept(v);
  v.sites.sort((a, b) {
    final byStart = a.start.compareTo(b.start);
    return byStart != 0 ? byStart : a.end.compareTo(b.end);
  });
  return v.sites;
}

class _SiteVisitor extends RecursiveAstVisitor<void> {
  final ParsedFile parsed;
  final OperatorSet set;
  final sites = <Site>[];

  _SiteVisitor(this.parsed, this.set);

  bool get _dart => set == OperatorSet.dart;

  void _add(AstNode at, int start, int end, String replacement, String category) {
    final original = parsed.source.substring(start, end);
    if (original == replacement) return;
    sites.add(Site(
      file: parsed.file,
      start: start,
      end: end,
      original: original,
      replacement: replacement,
      category: category,
      line: parsed.lineOf(start),
      unit: parsed.unitAt(start),
      anchorLines: _anchors(at),
    ));
  }

  void _token(AstNode at, Token t, String replacement, String category) =>
      _add(at, t.offset, t.end, replacement, category);

  List<Anchor> _anchors(AstNode node) {
    final out = <Anchor>[];
    void add(int offset, bool branch) {
      final a = Anchor(parsed.lineOf(offset), branch);
      if (!out.contains(a)) out.add(a);
    }

    for (AstNode n = node; n.parent != null; n = n.parent!) {
      if (!identical(n, node) &&
          (n is Statement && n is! Block || n is CollectionElement && n is! Expression || n is Declaration || n is ConstructorInitializer)) {
        add(n is AnnotatedNode ? n.firstTokenAfterCommentAndMetadata.offset : n.offset, false);
      }
      final parent = n.parent!;
      if (parent is SwitchMember && n is Statement) {
        add(parent.offset, true);
      } else if (n is FunctionBody || _isBranchBody(n, parent)) {
        add(n.offset, true);
      }
      if (n is FunctionBody && parent.parent is CompilationUnit) break;
    }
    return out;
  }

  static bool _isBranchBody(AstNode n, AstNode p) => switch (p) {
        IfStatement() => identical(n, p.thenStatement) || identical(n, p.elseStatement),
        IfElement() => identical(n, p.thenElement) || identical(n, p.elseElement),
        ForStatement() => identical(n, p.body),
        ForElement() => identical(n, p.body),
        WhileStatement() => identical(n, p.body),
        DoStatement() => identical(n, p.body),
        CatchClause() => identical(n, p.body),
        ConditionalExpression() => identical(n, p.thenExpression) || identical(n, p.elseExpression),
        SwitchExpressionCase() => identical(n, p.expression),
        _ => false,
      };

  @override
  void visitAnnotation(Annotation node) {}

  @override
  void visitBinaryExpression(BinaryExpression node) {
    final op = node.operator.lexeme;
    final swap = _binary[op];
    if (swap != null && !(set == OperatorSet.go && op == '/')) {
      _token(node, node.operator, swap.$1, swap.$2);
    }
    if (_dart && op == '??') {
      _add(node, node.offset, node.end, parsed.source.substring(node.rightOperand.offset, node.rightOperand.end), 'null');
    }
    super.visitBinaryExpression(node);
  }

  @override
  void visitRelationalPattern(RelationalPattern node) {
    final swap = _binary[node.operator.lexeme];
    if (swap != null) _token(node, node.operator, swap.$1, swap.$2);
    super.visitRelationalPattern(node);
  }

  @override
  void visitBooleanLiteral(BooleanLiteral node) {
    _token(node, node.literal, node.value ? 'false' : 'true', 'boolean');
  }

  @override
  void visitIntegerLiteral(IntegerLiteral node) {
    final text = node.literal.lexeme;
    if (text == '0') _token(node, node.literal, '1', 'constant');
    if (text == '1') _token(node, node.literal, '0', 'constant');
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    final t = node.operator.type;
    if (_dart && (t == TokenType.BANG || t == TokenType.MINUS)) {
      _token(node, node.operator, '', 'unary');
    }
    super.visitPrefixExpression(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (_dart && node.operator.lexeme == '?.') _token(node, node.operator, '!.', 'null');
    super.visitPropertyAccess(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final op = node.operator;
    if (_dart && node.isNullAware && op != null && op.lexeme == '?.') _token(node, op, '!.', 'null');
    super.visitMethodInvocation(node);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    final q = node.question;
    if (_dart && q != null) _token(node, q, '!', 'null');
    super.visitIndexExpression(node);
  }

  void _negate(Expression cond) {
    if (!_dart) return;
    if (cond is PrefixExpression && cond.operator.type == TokenType.BANG) return;
    if (cond is BinaryExpression && (cond.operator.lexeme == '==' || cond.operator.lexeme == '!=')) return;
    final text = parsed.source.substring(cond.offset, cond.end);
    _add(cond, cond.offset, cond.end, '!($text)', 'conditional');
  }

  @override
  void visitIfStatement(IfStatement node) {
    if (node.caseClause == null) _negate(node.expression);
    super.visitIfStatement(node);
  }

  @override
  void visitIfElement(IfElement node) {
    if (node.caseClause == null) _negate(node.expression);
    super.visitIfElement(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    _negate(node.condition);
    super.visitConditionalExpression(node);
  }

  @override
  void visitWhenClause(WhenClause node) {
    _negate(node.expression);
    super.visitWhenClause(node);
  }
}
