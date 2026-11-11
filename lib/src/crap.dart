import 'dart:math' as math;

import 'edn.dart';

/// CRAP = CC² × (1 − coverage)³ + CC, the crap4clj/crap4java/crap4go formula.
/// [coveragePct] is 0..100; no coverage means no score.
double? crapScore(int complexity, double? coveragePct) {
  if (coveragePct == null) return null;
  final cc = complexity.toDouble();
  final uncovered = 1.0 - coveragePct / 100.0;
  return cc * cc * math.pow(uncovered, 3) + cc;
}

class CrapEntry {
  final String name;
  final String namespace;
  final int complexity;
  final double? coverage;
  final String file;
  final int line;

  CrapEntry({
    required this.name,
    required this.namespace,
    required this.complexity,
    required this.coverage,
    required this.file,
    required this.line,
  });

  double? get crap => crapScore(complexity, coverage);
}

List<CrapEntry> sortEntries(List<CrapEntry> entries) {
  final out = [...entries];
  out.sort((a, b) {
    final ca = a.crap, cb = b.crap;
    if (ca == null && cb == null) {
      final byCc = b.complexity.compareTo(a.complexity);
      return byCc != 0 ? byCc : '${a.namespace}.${a.name}'.compareTo('${b.namespace}.${b.name}');
    }
    if (ca == null) return 1;
    if (cb == null) return -1;
    final byScore = cb.compareTo(ca);
    return byScore != 0 ? byScore : '${a.namespace}.${a.name}'.compareTo('${b.namespace}.${b.name}');
  });
  return out;
}

String formatCrapReport(List<CrapEntry> entries) {
  String pad(String s, int n) => s.length >= n ? s : s + ' ' * (n - s.length);
  String lpad(String s, int n) => s.length >= n ? s : ' ' * (n - s.length) + s;
  final header = '${pad('Function', 34)} ${lpad('CC', 4)} ${lpad('Cov%', 7)} ${lpad('CRAP', 8)}  Location';
  final lines = ['CRAP Report', '===========', header, '-' * header.length];
  for (final e in entries) {
    final cov = e.coverage == null ? 'N/A' : '${e.coverage!.toStringAsFixed(1)}%';
    final score = e.crap == null ? 'N/A' : e.crap!.toStringAsFixed(1);
    lines.add('${pad(_short(e), 34)} ${lpad('${e.complexity}', 4)} ${lpad(cov, 7)} ${lpad(score, 8)}  ${e.file}:${e.line}');
  }
  return '${lines.join('\n')}\n';
}

String _short(CrapEntry e) {
  final dot = e.namespace.lastIndexOf('.');
  final last = dot < 0 ? e.namespace : e.namespace.substring(dot + 1);
  final type = last.isNotEmpty && last[0].toUpperCase() == last[0] && last[0] != '_' ? '$last.' : '';
  final name = e.name.startsWith('$last.') ? e.name : '$type${e.name}';
  return name;
}

/// `.metrics/crap.edn` in crap4clj's shape: uml-viewer groups by `:namespace`
/// and joins each operation on `:name`.
String renderCrapEdn(List<CrapEntry> entries) {
  if (entries.isEmpty) return '{:entries []}\n';
  final rows = entries.map((e) => '  {:name ${ednString(e.name)}, :namespace ${ednString(e.namespace)}, '
      ':complexity ${e.complexity}, :coverage ${ednNumber(e.coverage)}, :crap ${ednNumber(e.crap)}}');
  return '{:entries [\n${rows.join('\n')}\n]}\n';
}
