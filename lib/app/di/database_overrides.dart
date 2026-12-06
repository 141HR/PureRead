import 'package:flutter_riverpod/misc.dart';
import 'package:path/path.dart' as p;

import '../../application/backup/backup_providers.dart';
import '../../application/di/repository_providers.dart';
import '../../domain/domain.dart';
import '../../infrastructure/database/database.dart';
import '../../infrastructure/database/drift_backup_repository.dart';
import '../../infrastructure/storage/storage.dart';

/// Builds Drift repository, backup repository, and chapter cache cleanup
/// Riverpod [Override]s without exposing raw Drift APIs to `lib/app/`.
List<Override> buildDatabaseOverrides({
  required AppDatabase database,
  required AppPathResolver pathResolver,
  DriftBackupRepository? backupRepository,
  String appVersion = kFallbackAppVersion,
}) {
  final bookRepo = DriftBookRepository(database);
  final backupRepo =
      backupRepository ??
      DriftBackupRepository(
        database,
        pathResolver,
        appVersion: appVersion,
      );

  return <Override>[
    bookRepositoryProvider.overrideWithValue(bookRepo),
    themeRepositoryProvider.overrideWithValue(DriftThemeRepository(database)),
    sourceRepositoryProvider.overrideWithValue(DriftSourceRepository(database)),
    backupRepositoryProvider.overrideWithValue(backupRepo),
    cacheManagementGatewayProvider.overrideWithValue(
      DirectoryCacheManagementGateway(
        chaptersCacheDir: pathResolver.chaptersCacheDir,
        tmpCacheDir: pathResolver.tmpCacheDir,
        onChapterCacheCleared: bookRepo.clearAllChapterCacheFlags,
      ),
    ),
    backupExportPathResolverProvider.overrideWithValue(
      (ts) async => p.join(
        pathResolver.dataRootDir.path,
        'exports',
        formatBackupArchiveFileName(ts),
      ),
    ),
  ];
}
