import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:path/path.dart' as p;

/// Resolves a mutated file in memory. A mutant that does not compile is
/// killed by any test run (mutator counts it so); finding it here costs
/// milliseconds instead of a `flutter test` start.
class CompileCheck {
  final OverlayResourceProvider _overlay;
  final AnalysisContextCollection _collection;
  final Map<String, int> _baseline = {};
  var _stamp = 1;

  CompileCheck._(this._overlay, this._collection);

  /// [trees]: the package and the packages it reaches by path outside it,
  /// so a file of either can be resolved.
  static CompileCheck forTrees(List<String> trees) {
    final overlay = OverlayResourceProvider(PhysicalResourceProvider.INSTANCE);
    final collection = AnalysisContextCollection(
      includedPaths: [for (final t in trees) p.normalize(p.absolute(t))],
      resourceProvider: overlay,
      sdkPath: _sdkPath(),
    );
    return CompileCheck._(overlay, collection);
  }

  /// The SDK the running VM came from; `dart compile exe` binaries cannot
  /// find it on their own.
  static String? _sdkPath() {
    final env = Platform.environment['DART_SDK'];
    if (env != null && Directory(env).existsSync()) return env;
    final exe = File(Platform.resolvedExecutable).resolveSymbolicLinksSync();
    final sdk = p.dirname(p.dirname(exe));
    if (Directory(p.join(sdk, 'lib', '_internal')).existsSync()) return sdk;
    return null;
  }

  Future<int> _errors(String path, String? content) async {
    final context = _collection.contextFor(path);
    if (content == null) {
      _overlay.removeOverlay(path);
    } else {
      _overlay.setOverlay(path, content: content, modificationStamp: _stamp++);
    }
    context.changeFile(path);
    await context.applyPendingFileChanges();
    return _count(context, path);
  }

  Future<int> _count(AnalysisContext context, String path) async {
    final result = await context.currentSession.getResolvedUnit(path);
    if (result is! ResolvedUnitResult) return 1 << 20;
    return result.diagnostics.where((d) => d.severity == Severity.error).length;
  }

  /// True when [mutated] has more errors than the file as written.
  Future<bool> breaks(String absPath, String mutated) async {
    final base = _baseline[absPath] ??= await _errors(absPath, null);
    final errors = await _errors(absPath, mutated);
    return errors > base;
  }

  Future<void> restore(String absPath) async {
    _overlay.removeOverlay(absPath);
    final context = _collection.contextFor(absPath);
    context.changeFile(absPath);
    await context.applyPendingFileChanges();
  }

  Future<void> dispose() => _collection.dispose();
}
