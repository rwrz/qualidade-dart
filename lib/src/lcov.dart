import 'dart:io';

class FileCoverage {
  final String path;
  final Map<int, int> lines = {};
  final Map<int, (int, int)> branches = {};

  FileCoverage(this.path);

  /// Hits on [line], or null when the VM reported nothing coverable there.
  int? hits(int line) => lines[line];

  /// Times the block entered on [line] ran, or null with no branch record.
  int? branchTaken(int line) {
    final b = branches[line];
    return b == null ? null : b.$1;
  }
}

/// An LCOV report: `DA` line hits, and `BRDA` branches when the run had
/// `--branch-coverage`.
class Lcov {
  final Map<String, FileCoverage> files;

  Lcov(this.files);

  static Lcov parse(String text) {
    final files = <String, FileCoverage>{};
    FileCoverage? current;
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.startsWith('SF:')) {
        current = files.putIfAbsent(_norm(line.substring(3)), () => FileCoverage(_norm(line.substring(3))));
      } else if (line == 'end_of_record') {
        current = null;
      } else if (current != null && line.startsWith('DA:')) {
        final parts = line.substring(3).split(',');
        final n = int.parse(parts[0]);
        current.lines[n] = (current.lines[n] ?? 0) + int.parse(parts[1]);
      } else if (current != null && line.startsWith('BRDA:')) {
        final parts = line.substring(5).split(',');
        final n = int.parse(parts[0]);
        final taken = parts[3];
        final hit = taken != '-' && (int.tryParse(taken) ?? 0) > 0;
        final (c, t) = current.branches[n] ?? (0, 0);
        current.branches[n] = (c + (hit ? 1 : 0), t + 1);
      }
    }
    return Lcov(files);
  }

  static Lcov? load(String path) {
    final f = File(path);
    if (!f.existsSync()) return null;
    return parse(f.readAsStringSync());
  }

  /// The record for [path]: exact, else the one sharing the longest
  /// path-segment suffix, so `lib/a.dart` finds `/abs/root/lib/a.dart`.
  FileCoverage? fileFor(String path) {
    final want = _norm(path);
    final exact = files[want];
    if (exact != null) return exact;
    final wantParts = _segments(want);
    FileCoverage? best;
    var bestLen = 0;
    for (final entry in files.entries) {
      final have = _segments(entry.key);
      final shorter = have.length < wantParts.length ? have : wantParts;
      final longer = identical(shorter, have) ? wantParts : have;
      if (!_endsWith(longer, shorter)) continue;
      if (shorter.length > bestLen) {
        best = entry.value;
        bestLen = shorter.length;
      }
    }
    return best;
  }

  /// crapper's rule: branch records inside the range win; otherwise the share
  /// of coverable lines hit. No coverable line, or no record, is 0%.
  double percentFor(String path, int startLine, int endLine) {
    final file = fileFor(path);
    if (file == null) return 0;
    var covered = 0;
    var total = 0;
    for (var l = startLine; l <= endLine; l++) {
      final b = file.branches[l];
      if (b == null) continue;
      covered += b.$1;
      total += b.$2;
    }
    if (total > 0) return 100.0 * covered / total;
    for (var l = startLine; l <= endLine; l++) {
      final h = file.lines[l];
      if (h == null) continue;
      total++;
      if (h > 0) covered++;
    }
    if (total == 0) return 0;
    return 100.0 * covered / total;
  }
}

String _norm(String path) {
  var p = path.replaceAll('\\', '/');
  while (p.startsWith('./')) {
    p = p.substring(2);
  }
  return p;
}

List<String> _segments(String path) => path.split('/').where((s) => s.isNotEmpty).toList();

bool _endsWith(List<String> longer, List<String> suffix) {
  if (suffix.isEmpty || suffix.length > longer.length) return false;
  final off = longer.length - suffix.length;
  for (var i = 0; i < suffix.length; i++) {
    if (longer[off + i] != suffix[i]) return false;
  }
  return true;
}
