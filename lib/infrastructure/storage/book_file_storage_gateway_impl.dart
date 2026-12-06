import 'dart:developer' as developer;
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../domain/domain.dart';
import 'app_path_resolver.dart';

/// Filesystem-backed [BookFileStorageGateway] deleting unreferenced files inside
/// app-managed `imports/` and `covers/` directories.
class AppBookFileStorageGateway implements BookFileStorageGateway {
  const AppBookFileStorageGateway(this._pathResolver);

  final AppPathResolver _pathResolver;

  @override
  Future<void> cleanupDeletedBookFiles({
    required List<Book> deletedBooks,
    required Set<String> referencedPaths,
  }) async {
    final importsRoot = p.canonicalize(_pathResolver.importsDir.path);
    final coversRoot = p.canonicalize(_pathResolver.coversDir.path);
    final referenced = referencedPaths.map(p.canonicalize).toSet();

    final candidates = <String>{};
    for (final book in deletedBooks) {
      final localPath = book.localFilePath?.trim();
      if (localPath != null && localPath.isNotEmpty) {
        candidates.add(localPath);
      }
      final coverPath = book.coverPath?.trim();
      if (coverPath != null && coverPath.isNotEmpty) {
        candidates.add(coverPath);
      }
    }

    for (final rawPath in candidates) {
      final canonical = p.canonicalize(rawPath);
      if (referenced.contains(canonical)) continue;
      final inImports = p.isWithin(importsRoot, canonical);
      final inCovers = p.isWithin(coversRoot, canonical);
      // Never touch files outside app-managed storage (e.g. the user's
      // original document picked on desktop).
      if (!inImports && !inCovers) continue;
      try {
        final file = File(canonical);
        if (await file.exists()) {
          await file.delete();
        }
        if (inImports) {
          final parent = file.parent;
          if (p.equals(p.dirname(parent.path), importsRoot) &&
              await parent.exists() &&
              await parent.list().isEmpty) {
            await parent.delete();
          }
        }
      } catch (error, stackTrace) {
        developer.log(
          'Failed to clean up deleted book file: $rawPath',
          name: 'bookshelf',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }
}
