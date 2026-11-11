import 'lcov.dart';
import 'sites.dart';

/// Per-test coverage of one project: which tests execute each line, and how
/// long each test took when its coverage was taken.
class Routing {
  final Map<String, (Lcov, int)> byTest;

  Routing(this.byTest);

  /// Tests that hit the site's line, cheapest first. A line with no record
  /// (the second line of a long expression) takes the line of the innermost
  /// statement holding it that has one, as mutator does with `anchor_line`.
  List<String> testsFor(Site site) {
    final hit = <String>[];
    for (final entry in byTest.entries) {
      final file = entry.value.$1.fileFor(site.file);
      if (file == null) continue;
      int? hits = file.hits(site.line);
      if (hits == null) {
        for (final anchor in site.anchorLines) {
          hits = file.hits(anchor);
          if (hits != null) break;
        }
      }
      if ((hits ?? 0) > 0) hit.add(entry.key);
    }
    hit.sort((a, b) {
      final byMs = byTest[a]!.$2.compareTo(byTest[b]!.$2);
      return byMs != 0 ? byMs : a.compareTo(b);
    });
    return hit;
  }

  int durationOf(List<String> tests) => tests.fold(0, (sum, t) => sum + (byTest[t]?.$2 ?? 0));

  /// Every test's coverage merged, for a crap report over the same runs.
  bool covers(String file, int line) => byTest.values.any((v) => (v.$1.fileFor(file)?.hits(line) ?? 0) > 0);
}
