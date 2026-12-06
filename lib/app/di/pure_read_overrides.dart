import 'package:flutter_riverpod/misc.dart';

import '../../application/di/update_port_providers.dart';
import '../../domain/domain.dart';
import '../../engine/source_engine/local_epub/local_epub.dart';
import '../../engine/source_engine/local_txt/local_txt.dart';
import '../../engine/source_engine/source_registry.dart';
import '../../infrastructure/database/database.dart';
import '../../infrastructure/database/drift_backup_repository.dart';
import '../../infrastructure/network/source_http_client.dart';
import '../../infrastructure/storage/chapter_cache_store.dart';
import '../../infrastructure/storage/storage.dart';
import 'database_overrides.dart';
import 'engine_overrides.dart';
import 'platform_overrides.dart';
import 'update_overrides.dart';

/// Composes production Riverpod [Override]s connecting the presentation and
/// application layers to Drift repositories, `IncrementalTextPaginator`,
/// `ContentSanitizerImpl`, [LocalTxtProvider], [LocalEpubProvider],
/// [FontStorageService], online/backup gateways, platform channels, and
/// self-update services.
List<Override> buildPureReadOverrides({
  required AppDatabase database,
  required AppPathResolver pathResolver,
  LocalTxtProvider? localTxtProvider,
  LocalEpubProvider? localEpubProvider,
  FontStorageService? fontStorageService,
  PlatformBridge? platformBridge,
  TtsEngine? ttsEngine,
  SourceHttpClient? sourceHttpClient,
  ChapterCacheStore? chapterCacheStore,
  BookProviderFactory? bookProviderFactory,
  SourceImportExportService? sourceImportExportService,
  DriftBackupRepository? backupRepository,
  AppUpdateRepository? appUpdateRepository,
  AppUpdatePlatformBridge? appUpdateBridge,
  WindowsUpdateInstallerPort? windowsUpdateInstaller,
  AppBeforeExitCallback? onBeforeAppExit,
  String appVersion = kFallbackAppVersion,
}) {
  return <Override>[
    ...buildDatabaseOverrides(
      database: database,
      pathResolver: pathResolver,
      backupRepository: backupRepository,
      appVersion: appVersion,
    ),
    ...buildEngineOverrides(
      pathResolver: pathResolver,
      localTxtProvider: localTxtProvider,
      localEpubProvider: localEpubProvider,
      fontStorageService: fontStorageService,
      sourceHttpClient: sourceHttpClient,
      chapterCacheStore: chapterCacheStore,
      bookProviderFactory: bookProviderFactory,
      sourceImportExportService: sourceImportExportService,
    ),
    ...buildUpdateOverrides(
      pathResolver: pathResolver,
      appUpdateRepository: appUpdateRepository,
      appUpdateBridge: appUpdateBridge,
      windowsUpdateInstaller: windowsUpdateInstaller,
      onBeforeAppExit: onBeforeAppExit,
    ),
    ...buildPlatformOverrides(
      platformBridge: platformBridge,
      ttsEngine: ttsEngine,
    ),
  ];
}
