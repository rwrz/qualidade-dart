import 'dart:convert';
import 'dart:io';

class JournalRecord {
  final String id;
  final String status;
  final String hash;
  final String run;
  final int ms;
  final List<String> tests;

  JournalRecord({
    required this.id,
    required this.status,
    required this.hash,
    required this.run,
    this.ms = 0,
    this.tests = const [],
  });

  Map<String, Object> toJson() => {'id': id, 'status': status, 'hash': hash, 'run': run, 'ms': ms, 'tests': tests};

  static JournalRecord fromJson(Map<String, dynamic> j) => JournalRecord(
        id: j['id'] as String,
        status: j['status'] as String,
        hash: j['hash'] as String,
        run: j['run'] as String,
        ms: (j['ms'] as num?)?.toInt() ?? 0,
        tests: ((j['tests'] as List?) ?? const []).cast<String>(),
      );
}

/// One line per finished mutant, appended as it finishes, so a run that
/// stops halfway resumes where it stopped instead of starting over.
class Journal {
  final String path;
  final String run;
  final bool resumed;
  final Map<String, JournalRecord> records;

  Journal._(this.path, this.run, this.resumed, this.records);

  static Journal open(String path) {
    final file = File(path);
    final records = <String, JournalRecord>{};
    String? open;
    if (file.existsSync()) {
      for (final line in file.readAsLinesSync()) {
        if (line.trim().isEmpty) continue;
        final Map<String, dynamic> j;
        try {
          j = jsonDecode(line) as Map<String, dynamic>;
        } on FormatException {
          continue;
        }
        if (j['start'] != null) {
          open = j['start'] as String;
        } else if (j['end'] != null) {
          open = null;
        } else {
          final r = JournalRecord.fromJson(j);
          records[r.id] = r;
        }
      }
    }
    if (open != null) return Journal._(path, open, true, records);
    final run = DateTime.now().toUtc().toIso8601String();
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('${jsonEncode({'start': run})}\n', mode: FileMode.append, flush: true);
    return Journal._(path, run, false, records);
  }

  void record(JournalRecord r) {
    records[r.id] = r;
    File(path).writeAsStringSync('${jsonEncode(r.toJson())}\n', mode: FileMode.append, flush: true);
  }

  void finish() {
    File(path).writeAsStringSync('${jsonEncode({'end': run})}\n', mode: FileMode.append, flush: true);
  }
}

/// What kills a mutant: a test that fails, not compiling, or a test still
/// running at the time limit (mutator counts a hang as killed).
const killedStatuses = {'killed', 'nocompile', 'timeout'};

/// mutator's differential rule: a killed mutant stays killed while its unit's
/// text is unchanged; survivors, mutants with no result and changed units run
/// again. A resumed run also keeps what it already found.
bool shouldRun(JournalRecord? prior, String unitHash,
    {required String currentRun, required bool resumed, required bool mutateAll}) {
  if (mutateAll && !(resumed && prior?.run == currentRun)) return true;
  if (prior == null || prior.hash != unitHash) return true;
  if (resumed && prior.run == currentRun) return false;
  return !killedStatuses.contains(prior.status);
}
