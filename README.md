# qualidade-dart

Uncle Bob's three quality tools for Dart and Flutter: CRAP (crap4go), mutation
(mutate4go/mutator) and structural duplication (dry4go/dryer). One CLI, `qd`,
built on `package:analyzer`. Local only: no remote, nothing published.

```sh
~/yodsoft/tools/qualidade-dart/qd crap   lib/features/profiles/domain/food_menu_
~/yodsoft/tools/qualidade-dart/qd dry    lib/features/profiles/domain
~/yodsoft/tools/qualidade-dart/qd mutate lib/features/profiles/domain/food_menu_send.dart --tests test/a_test.dart,test/b_test.dart
```

Run from anywhere inside the package (the nearest `pubspec.yaml` is the root).
`./qd` rebuilds its kernel snapshot when a source changes. Each command writes
uml-viewer's snapshot under `.metrics/` and keeps caches under `.qualidade/`
(add both to your ignore list).

## crap

`CRAP = CC² × (1 − cov)³ + CC`, worst first, with `file:line`.

- Units: top-level functions, methods, getters, setters, operators, and
  constructors that have a body or an initializer list. A lambda or local
  function counts toward the function that holds it.
- CC: 1 plus `if`, `for`, `while`, `do`, `catch`, `?:`, each switch label
  (default included), `&&`, `||` (crap4java), `??` and each `?.` (crapper's
  TypeScript rule), and what Dart adds: collection `if`/`for`, each
  switch-expression case, and a `when` guard. A pattern alternative
  `case 1 || 2` is one label, as a Go `case 1, 2` is.
- Coverage: crapper's rule over LCOV: branch records (`BRDA`) inside the
  function when present, else line hits; 0% when the report is silent. Runs
  only the tests whose imports reach the selected files (the same coverage as
  the whole suite for those files), with `--branch-coverage`, because Dart's VM
  gives no line record to `return 30;` and would call an unrun branch covered.
- `--lcov FILE`, `--from-cache` (merge what `qd mutate` cached),
  `--no-coverage`, `--threshold N` (exit 2).

## mutate

One file at a time, as mutate4go recommends; several files run in order.

| set | operators |
|---|---|
| `--operators dart` (default) | mutator's C-family set: `+`/`-`, `*`/`/` both ways, `<`/`<=`, `>`/`>=`, `==`/`!=`, `&&`/`||`, `true`/`false`, `0`/`1`, delete `!` and unary `-`; plus Dart's `a ?? b` → `b`, `?.`/`?[` → `!.`/`![`, and clj-mutate's if→if-not on `if`, collection `if`, `?:` and `when` guards (not when the condition is already `!x`, `==` or `!=`) |
| `--operators go` | mutate4go exactly: `+`/`-`, `*`→`/` only, comparisons, `==`/`!=`, `&&`/`||`, `true`/`false`, `0`/`1` |

Not mutated, on purpose: `!` postfix (removing it does not compile under null
safety; `?.` covers the same question), `late` (only changes when an
initializer runs), `~/`, `%`, `++`, compound assignment (none is in
mutate4go/mutate4java), and annotations.

How a run goes:

1. Candidate tests: every `test/**_test.dart` whose import closure reaches the
   file, or `--tests`.
2. Each candidate runs alone once with coverage, in parallel private copies
   (`--max-workers`, default min(4, cores/2)); the LCOV is cached under the
   hash of everything the test imports, so the next run reuses it. A test
   that fails here aborts the run (exit 2), as mutator does.
3. A site goes to the tests that executed its line (cheapest first,
   `--fail-fast`); a line the VM gave no record takes its branch entry or its
   statement's line. No test → `uncovered`, not run.
4. The mutant is resolved in memory first; one that does not compile is
   `nocompile` and counts as killed (mutator counts it so) without a test run.
5. Before the first mutant of a file, the baseline: the tests its mutants
   will use run together on the code as written, in a worker copy, as a
   mutant's run goes. A test that fails there stops the run (exit 2) and is
   named: a worker copy holds the package and the packages it reaches by
   path alone, so a test that reads another file outside them fails only
   there; leave it out with `--tests`.
6. A mutant that compiles runs in a worker copy with `--reporter json` and timeout
   `max(2s, factor × the baseline)` (`--timeout-factor`, default 10).
   The runner's verdict decides: a test fails → killed (even when the
   flutter tool then crashes without its `done`, as `--fail-fast` makes it
   do), all pass → survived, a test still running at the limit → timeout,
   which kills.
   A run with no verdict (stuck before any test ran; or killed from outside:
   `flutter test` exits 0 on SIGTERM, and a dead `flutter_tester` is no
   test failing) runs once more in a new copy, then is `noresult`: neither
   killed nor survived. Each run is a process group of its own, killed whole
   when it ends or is given up. The tree you run it in is never edited.
7. Each result is appended to `.qualidade/mutate/<file>.jsonl`. Interrupted,
   the same command resumes. A new run is mutator's differential run: killed
   mutants of unchanged functions stay killed; survivors, mutants with no
   result and changed functions run again (`--mutate-all` to rerun
   everything).

Exit 0 all killed, 2 baseline failed, 3 a mutant survived, 4 a mutant gave
no result and none survived.

### A package reached by path

A worker copy holds the package and every package it reaches by path
(`path:` in its pubspec, and theirs, as `.dart_tool/package_config.json`
lists them), at the places they hold relative to each other, so pub and the
imports resolve in the copy as they do in the tree.

```sh
# menu_engine depends on ../profiles_domain: run from inside it, as usual
cd frontend/packages/menu_engine && qd mutate lib/engine.dart
# profiles_domain has no tests of its own; the app runs them: name them
cd frontend && qd mutate packages/profiles_domain/lib/food_menu_google.dart \
  --tests test/features/profiles/food_menu_google_test.dart,test/features/profiles/food_menu_test.dart
```

Tests that `--tests` names from the directory qd runs in pick the package
whose tests run (else the file's own). The file must lie in that package or
in one it reaches by path; its coverage is asked for with
`--coverage-package`, since a runner reports only its own package by default.
A test's coverage cache follows the files it reaches in those packages too.

## dry

dryer's normalization: the called name, the operator and the shape stay;
locals, fields, types in argument position and literals become markers.
Score is Jaccard of the printed subtrees and atoms. Defaults `--threshold 0.82
--min-lines 4 --min-nodes 20`. `--dry4go` uses dry4go's normalization instead
(called names drop too, subtrees only) to compare with the Go tool.

## Tests

```sh
dart test
```
