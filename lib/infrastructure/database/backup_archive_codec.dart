part of 'drift_backup_repository.dart';

class _ParsedBackupArchive {
  final BackupManifest manifest;
  final List<BookGroup> bookGroups;
  final List<Book> books;
  final List<ReadingProgress> readingProgress;
  final List<Bookmark> bookmarks;
  final List<BookSource> bookSources;
  final List<ReplaceRule> replaceRules;
  final List<ReaderTheme> readerThemes;
  final List<AppSetting> appSettings;
  final List<({String relativePath, Uint8List bytes})> fonts;

  const _ParsedBackupArchive({
    required this.manifest,
    required this.bookGroups,
    required this.books,
    required this.readingProgress,
    required this.bookmarks,
    required this.bookSources,
    required this.replaceRules,
    required this.readerThemes,
    required this.appSettings,
    required this.fonts,
  });
}

String _exportBackupArchiveSyncImpl({
  required String targetArchivePath,
  required bool includeCustomFonts,
  required String fontsDirPath,
  required String appVersion,
  required int schemaVersion,
  required DateTime exportedAt,
  required ({
    List<BookGroup> groups,
    List<Book> books,
    List<ReadingProgress> progress,
    List<Bookmark> bookmarks,
    List<BookSource> sources,
    List<ReplaceRule> rules,
    List<ReaderTheme> themes,
    List<AppSetting> settings,
  })
  snapshot,
}) {
  final fontFiles = includeCustomFonts
      ? _collectCustomFontFilePathsSync(fontsDirPath)
      : const <({String entryPath, String filePath})>[];

  final counts = <String, int>{
    'book_groups': snapshot.groups.length,
    'books': snapshot.books.length,
    'reading_progress': snapshot.progress.length,
    'bookmarks': snapshot.bookmarks.length,
    'book_sources': snapshot.sources.length,
    'replace_rules': snapshot.rules.length,
    'reader_themes': snapshot.themes.length,
    'app_settings': snapshot.settings.length,
    'fonts': fontFiles.length,
  };

  final manifestMap = <String, Object?>{
    'formatVersion': DriftBackupRepository.supportedFormatVersion,
    'appVersion': appVersion,
    'schemaVersion': schemaVersion,
    'exportedAt': exportedAt.toIso8601String(),
    'counts': counts,
  };

  const jsonEncoder = JsonEncoder.withIndent('  ');
  try {
    return _writeArchiveAtomicallyImpl(
      targetArchivePath: targetArchivePath,
      writeTempArchive: (tempFile) {
        final encoder = ZipFileEncoder();
        final outputStream = OutputFileStream(tempFile.path);
        var encoderCreated = false;
        var closedNormally = false;
        try {
          encoder.createWithStream(
            outputStream,
            level: ZipFileEncoder.gzip,
            modified: exportedAt,
          );
          encoderCreated = true;

          encoder.addArchiveFile(
            ArchiveFile.string(
              DriftBackupRepository.manifestEntryPath,
              jsonEncoder.convert(manifestMap),
            ),
          );
          encoder.addArchiveFile(
            ArchiveFile.string(
              DriftBackupRepository.bookGroupsEntryPath,
              jsonEncoder.convert(
                snapshot.groups.map(_bookGroupToJson).toList(growable: false),
              ),
            ),
          );
          encoder.addArchiveFile(
            ArchiveFile.string(
              DriftBackupRepository.booksEntryPath,
              jsonEncoder.convert(
                snapshot.books.map(_bookToJson).toList(growable: false),
              ),
            ),
          );
          encoder.addArchiveFile(
            ArchiveFile.string(
              DriftBackupRepository.readingProgressEntryPath,
              jsonEncoder.convert(
                snapshot.progress
                    .map(_readingProgressToJson)
                    .toList(growable: false),
              ),
            ),
          );
          encoder.addArchiveFile(
            ArchiveFile.string(
              DriftBackupRepository.bookmarksEntryPath,
              jsonEncoder.convert(
                snapshot.bookmarks
                    .map(_bookmarkToJson)
                    .toList(growable: false),
              ),
            ),
          );
          encoder.addArchiveFile(
            ArchiveFile.string(
              DriftBackupRepository.bookSourcesEntryPath,
              jsonEncoder.convert(
                snapshot.sources
                    .map(_bookSourceToJson)
                    .toList(growable: false),
              ),
            ),
          );
          encoder.addArchiveFile(
            ArchiveFile.string(
              DriftBackupRepository.replaceRulesEntryPath,
              jsonEncoder.convert(
                snapshot.rules
                    .map(_replaceRuleToJson)
                    .toList(growable: false),
              ),
            ),
          );
          encoder.addArchiveFile(
            ArchiveFile.string(
              DriftBackupRepository.readerThemesEntryPath,
              jsonEncoder.convert(
                snapshot.themes
                    .map(_readerThemeToJson)
                    .toList(growable: false),
              ),
            ),
          );
          encoder.addArchiveFile(
            ArchiveFile.string(
              DriftBackupRepository.appSettingsEntryPath,
              jsonEncoder.convert(
                snapshot.settings
                    .map(_appSettingToJson)
                    .toList(growable: false),
              ),
            ),
          );

          for (final font in fontFiles) {
            encoder.addFileSync(File(font.filePath), font.entryPath);
          }

          encoder.closeSync();
          closedNormally = true;
        } finally {
          if (!closedNormally && encoderCreated) {
            try {
              outputStream.closeSync();
            } catch (_) {}
          }
        }
      },
    );
  } catch (error, stackTrace) {
    if (error is AppFailure) rethrow;
    throw FileAccessFailure(
      message: '导出备份文件失败：$error',
      filePath: targetArchivePath,
      cause: error,
      stackTrace: stackTrace,
    );
  }
}

List<({String entryPath, String filePath})> _collectCustomFontFilePathsSync(
  String fontsDirPath,
) {
  final fontsDir = Directory(fontsDirPath);
  if (!fontsDir.existsSync()) {
    return const <({String entryPath, String filePath})>[];
  }

  final collected = <({String entryPath, String filePath})>[];
  try {
    for (final entity in fontsDir.listSync(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final ext = p.extension(entity.path).toLowerCase();
      if (!DriftBackupRepository._supportedFontExtensions.contains(ext)) {
        continue;
      }

      final rel = p.relative(entity.path, from: fontsDir.path);
      final relPosix = p.posix.joinAll(p.split(rel));
      if (relPosix.isEmpty || relPosix == '.' || relPosix.startsWith('..')) {
        continue;
      }
      collected.add((entryPath: 'fonts/$relPosix', filePath: entity.path));
    }
    collected.sort((a, b) => a.entryPath.compareTo(b.entryPath));
    return collected;
  } catch (error, stackTrace) {
    throw FileAccessFailure(
      message: '读取自定义字体文件失败：$error',
      filePath: fontsDir.path,
      cause: error,
      stackTrace: stackTrace,
    );
  }
}

Future<void> _runRestoreCustomFontsInIsolateImpl({
  required List<({String relativePath, Uint8List bytes})> fonts,
  required String dataRootPath,
  required String cacheRootPath,
  required bool isPortable,
  required String fontsDirPath,
}) {
  return Isolate.run(() {
    final resolver = AppPathResolver.fromRoots(
      dataRootDir: Directory(dataRootPath),
      cacheRootDir: Directory(cacheRootPath),
      isPortable: isPortable,
    );
    try {
      final fontsDir = Directory(fontsDirPath);
      if (!fontsDir.existsSync()) {
        fontsDir.createSync(recursive: true);
      }
      final fontsCanonical = p.normalize(p.absolute(fontsDir.path));

      for (final font in fonts) {
        final destFile = resolver.resolveDataRelativeFile(font.relativePath);
        final destCanonical = p.normalize(p.absolute(destFile.path));
        if (!p.isWithin(fontsCanonical, destCanonical)) {
          throw FileAccessFailure(
            message: '非法字体路径：${font.relativePath}',
            filePath: font.relativePath,
          );
        }
        if (!destFile.parent.existsSync()) {
          destFile.parent.createSync(recursive: true);
        }
        destFile.writeAsBytesSync(font.bytes, flush: true);
      }
    } catch (error, stackTrace) {
      if (error is FileAccessFailure) rethrow;
      throw FileAccessFailure(
        message: '写入恢复字体文件失败：$error',
        filePath: fontsDirPath,
        cause: error,
        stackTrace: stackTrace,
      );
    }
  });
}

({
  ZipFileHeader manifestHeader,
  Map<String, ZipFileHeader> requiredHeaders,
  List<({String relativePath, ZipFileHeader header})> fontHeaders,
})
_scanAndValidateZipDirectorySync({
  required InputFileStream input,
  required String archivePath,
  required AppPathResolver pathResolver,
  required String fontsDirPath,
  required bool collectPayloadHeaders,
}) {
  final directory = ZipDirectory();
  final fontsCanonical = p.normalize(p.absolute(fontsDirPath));
  final seenEntries = <String>{};
  ZipFileHeader? manifestHeader;
  final dataHeaders = <String, ZipFileHeader>{};
  final fontHeaderMap = <String, ZipFileHeader>{};

  var entryCount = 0;
  var totalDeclaredBytes = 0;

  try {
    for (final header in directory.headers(
      input,
      verify: true,
      files: true,
    )) {
      if (++entryCount > _maxEntryCount) {
        throw FileAccessFailure(
          message: '备份包条目数超过上限 $_maxEntryCount',
          filePath: archivePath,
        );
      }
      final mode = header.externalFileAttributes;
      final entryMode = mode >> 16;
      final isSymlink =
          (header.versionMadeBy >> 8) == 3 && (entryMode & 0xf000) == 0xa000;
      if (isSymlink) {
        throw FileAccessFailure(
          message: '备份包禁止包含符号链接或硬链接条目：${header.filename}',
          filePath: archivePath,
        );
      }
      final isDirectory =
          header.filename.endsWith('/') ||
          header.filename.endsWith('\\') ||
          ((header.versionMadeBy >> 8) == 0 && (mode & 0x10) != 0) ||
          ((header.versionMadeBy >> 8) == 3 && (entryMode & 0xf000) == 0x4000);
      if (isDirectory) {
        continue;
      }
      if (header.uncompressedSize < 0 ||
          header.uncompressedSize > _maxEntryBytes) {
        throw FileAccessFailure(
          message: '备份包内单个文件超过上限：${header.filename}',
          filePath: archivePath,
        );
      }
      if (header.uncompressedSize > _maxTotalBytes - totalDeclaredBytes) {
        throw FileAccessFailure(
          message: '备份包解压总大小超过上限',
          filePath: archivePath,
        );
      }
      totalDeclaredBytes += header.uncompressedSize;

      final normalized = _normalizeEntryPath(header.filename);
      if (normalized == null) {
        throw FileAccessFailure(
          message: '备份包包含非法条目路径：${header.filename}',
          filePath: archivePath,
        );
      }
      seenEntries.add(normalized);

      if (normalized == DriftBackupRepository.manifestEntryPath) {
        manifestHeader = header;
      } else if (DriftBackupRepository.requiredDataEntries.contains(
        normalized,
      )) {
        if (collectPayloadHeaders) {
          dataHeaders[normalized] = header;
        }
      } else if (normalized.startsWith('fonts/')) {
        final subPath = normalized.substring('fonts/'.length);
        if (subPath.isEmpty || subPath.contains(':')) {
          throw FileAccessFailure(
            message: '备份包包含非法字体路径：$normalized',
            filePath: archivePath,
          );
        }
        final resolved = pathResolver.resolveDataRelativeFile(normalized);
        if (!p.isWithin(
          fontsCanonical,
          p.normalize(p.absolute(resolved.path)),
        )) {
          throw FileAccessFailure(
            message: '备份包字体路径越界：$normalized',
            filePath: archivePath,
          );
        }
        final ext = p.extension(normalized).toLowerCase();
        if (!DriftBackupRepository._supportedFontExtensions.contains(ext)) {
          throw FileAccessFailure(
            message: '备份包包含不支持的字体格式：$normalized',
            filePath: archivePath,
          );
        }
        if (collectPayloadHeaders) {
          fontHeaderMap[normalized] = header;
        }
      }
    }

    if (directory.filePosition < 0) {
      throw FileAccessFailure(
        message: '备份压缩包损坏或格式无效：缺少 ZIP 中央目录',
        filePath: archivePath,
      );
    }
  } on FileAccessFailure {
    rethrow;
  } catch (error, stackTrace) {
    throw FileAccessFailure(
      message: '备份压缩包损坏或格式无效：$error',
      filePath: archivePath,
      cause: error,
      stackTrace: stackTrace,
    );
  }

  if (manifestHeader == null) {
    throw FileAccessFailure(
      message: '备份包缺少 manifest.json',
      filePath: archivePath,
    );
  }

  for (final requiredEntry in DriftBackupRepository.requiredDataEntries) {
    if (!seenEntries.contains(requiredEntry)) {
      throw FileAccessFailure(
        message: '备份包缺少数据文件：$requiredEntry',
        filePath: archivePath,
      );
    }
  }

  final fontHeaders = fontHeaderMap.entries
      .map((e) => (relativePath: e.key, header: e.value))
      .toList(growable: false);

  return (
    manifestHeader: manifestHeader,
    requiredHeaders: dataHeaders,
    fontHeaders: fontHeaders,
  );
}

void _validateArchiveFileBeforeOpenSync(String archivePath) {
  if (archivePath.trim().isEmpty) {
    throw FileAccessFailure(message: '备份文件路径不能为空', filePath: archivePath);
  }

  final file = File(archivePath);
  if (!file.existsSync()) {
    throw FileAccessFailure(
      message: '备份文件不存在：$archivePath',
      filePath: archivePath,
    );
  }

  final int length;
  try {
    length = file.lengthSync();
  } catch (error, stackTrace) {
    throw FileAccessFailure(
      message: '读取备份文件失败：$error',
      filePath: archivePath,
      cause: error,
      stackTrace: stackTrace,
    );
  }

  if (length <= 0) {
    throw FileAccessFailure(
      message: '备份文件为空：$archivePath',
      filePath: archivePath,
    );
  }
  if (length > _maxArchiveBytes) {
    throw FileAccessFailure(
      message: '备份文件超过上限（$_maxArchiveBytes 字节）：$archivePath',
      filePath: archivePath,
    );
  }
}

BackupManifest _inspectBackupArchiveSyncImpl({
  required String archivePath,
  required int maxSupportedSchemaVersion,
  required String fontsDirPath,
  required String dataRootPath,
  required String cacheRootPath,
  required bool isPortable,
}) {
  _validateArchiveFileBeforeOpenSync(archivePath);
  final resolver = AppPathResolver.fromRoots(
    dataRootDir: Directory(dataRootPath),
    cacheRootDir: Directory(cacheRootPath),
    isPortable: isPortable,
  );
  final input = InputFileStream(archivePath);
  try {
    final scanned = _scanAndValidateZipDirectorySync(
      input: input,
      archivePath: archivePath,
      pathResolver: resolver,
      fontsDirPath: fontsDirPath,
      collectPayloadHeaders: false,
    );

    final budget = _BackupByteBudget(_maxTotalBytes);
    final manifestBytes = _readHeaderBytesBounded(
      scanned.manifestHeader,
      archivePath,
      DriftBackupRepository.manifestEntryPath,
      budget,
    );
    return _parseManifest(
      _decodeJsonMapBytes(
        manifestBytes,
        archivePath,
        DriftBackupRepository.manifestEntryPath,
      ),
      archivePath,
      maxSupportedSchemaVersion,
    );
  } on FileAccessFailure {
    rethrow;
  } catch (error, stackTrace) {
    throw FileAccessFailure(
      message: '备份包解析校验失败：$error',
      filePath: archivePath,
      cause: error,
      stackTrace: stackTrace,
    );
  } finally {
    input.closeSync();
  }
}

_ParsedBackupArchive _readAndValidateArchiveSyncImpl({
  required String archivePath,
  required int maxSupportedSchemaVersion,
  required String fontsDirPath,
  required String dataRootPath,
  required String cacheRootPath,
  required bool isPortable,
}) {
  _validateArchiveFileBeforeOpenSync(archivePath);
  final resolver = AppPathResolver.fromRoots(
    dataRootDir: Directory(dataRootPath),
    cacheRootDir: Directory(cacheRootPath),
    isPortable: isPortable,
  );
  final input = InputFileStream(archivePath);
  try {
    final scanned = _scanAndValidateZipDirectorySync(
      input: input,
      archivePath: archivePath,
      pathResolver: resolver,
      fontsDirPath: fontsDirPath,
      collectPayloadHeaders: true,
    );

    final budget = _BackupByteBudget(_maxTotalBytes);
    final manifestBytes = _readHeaderBytesBounded(
      scanned.manifestHeader,
      archivePath,
      DriftBackupRepository.manifestEntryPath,
      budget,
    );
    final manifest = _parseManifest(
      _decodeJsonMapBytes(
        manifestBytes,
        archivePath,
        DriftBackupRepository.manifestEntryPath,
      ),
      archivePath,
      maxSupportedSchemaVersion,
    );

    final requiredHeaders = scanned.requiredHeaders;
    final groups = _parseList(
      requiredHeaders[DriftBackupRepository.bookGroupsEntryPath]!,
      archivePath,
      DriftBackupRepository.bookGroupsEntryPath,
      budget,
      _bookGroupFromJson,
    );
    final books = _parseList(
      requiredHeaders[DriftBackupRepository.booksEntryPath]!,
      archivePath,
      DriftBackupRepository.booksEntryPath,
      budget,
      _bookFromJson,
    );
    final progress = _parseList(
      requiredHeaders[DriftBackupRepository.readingProgressEntryPath]!,
      archivePath,
      DriftBackupRepository.readingProgressEntryPath,
      budget,
      _readingProgressFromJson,
    );
    final bookmarks = _parseList(
      requiredHeaders[DriftBackupRepository.bookmarksEntryPath]!,
      archivePath,
      DriftBackupRepository.bookmarksEntryPath,
      budget,
      _bookmarkFromJson,
    );
    final sources = _parseList(
      requiredHeaders[DriftBackupRepository.bookSourcesEntryPath]!,
      archivePath,
      DriftBackupRepository.bookSourcesEntryPath,
      budget,
      _bookSourceFromJson,
    );
    final rules = _parseList(
      requiredHeaders[DriftBackupRepository.replaceRulesEntryPath]!,
      archivePath,
      DriftBackupRepository.replaceRulesEntryPath,
      budget,
      _replaceRuleFromJson,
    );
    final themes = _parseList(
      requiredHeaders[DriftBackupRepository.readerThemesEntryPath]!,
      archivePath,
      DriftBackupRepository.readerThemesEntryPath,
      budget,
      _readerThemeFromJson,
    );
    final settings = _parseList(
      requiredHeaders[DriftBackupRepository.appSettingsEntryPath]!,
      archivePath,
      DriftBackupRepository.appSettingsEntryPath,
      budget,
      _appSettingFromJson,
    );

    final actualCounts = <String, int>{
      'book_groups': groups.length,
      'books': books.length,
      'reading_progress': progress.length,
      'bookmarks': bookmarks.length,
      'book_sources': sources.length,
      'replace_rules': rules.length,
      'reader_themes': themes.length,
      'app_settings': settings.length,
    };
    for (final entry in actualCounts.entries) {
      final declared = manifest.recordCounts[entry.key];
      if (declared != null && declared != entry.value) {
        throw FileAccessFailure(
          message:
              '备份包校验失败：${entry.key} 声明数量 ($declared) 与实际记录数 (${entry.value}) 不一致',
          filePath: archivePath,
        );
      }
    }

    final fonts = <({String relativePath, Uint8List bytes})>[];
    for (final fontEntry in scanned.fontHeaders) {
      final fontBytes = _readHeaderBytesBounded(
        fontEntry.header,
        archivePath,
        fontEntry.relativePath,
        budget,
      );
      if (fontBytes.isEmpty) {
        throw FileAccessFailure(
          message: '备份包中的字体文件为空：${fontEntry.relativePath}',
          filePath: archivePath,
        );
      }
      fonts.add((relativePath: fontEntry.relativePath, bytes: fontBytes));
    }

    final declaredFonts = manifest.recordCounts['fonts'];
    if (declaredFonts != null && declaredFonts != fonts.length) {
      throw FileAccessFailure(
        message:
            '备份包校验失败：fonts 声明数量 ($declaredFonts) 与实际文件数 (${fonts.length}) 不一致',
        filePath: archivePath,
      );
    }

    return _ParsedBackupArchive(
      manifest: manifest,
      bookGroups: groups,
      books: books,
      readingProgress: progress,
      bookmarks: bookmarks,
      bookSources: sources,
      replaceRules: rules,
      readerThemes: themes,
      appSettings: settings,
      fonts: fonts,
    );
  } on FileAccessFailure {
    rethrow;
  } catch (error, stackTrace) {
    throw FileAccessFailure(
      message: '备份包解析校验失败：$error',
      filePath: archivePath,
      cause: error,
      stackTrace: stackTrace,
    );
  } finally {
    input.closeSync();
  }
}

String? _normalizeEntryPath(String rawName) {
  var normalized = rawName.replaceAll('\\', '/').trim();
  while (normalized.startsWith('./')) {
    normalized = normalized.substring(2);
  }
  if (normalized.isEmpty ||
      normalized.startsWith('/') ||
      normalized.contains('\u0000')) {
    return null;
  }
  final segments = normalized.split('/');
  for (final segment in segments) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      return null;
    }
  }
  return normalized;
}

Uint8List _readHeaderBytesBounded(
  ZipFileHeader header,
  String archivePath,
  String entryPath,
  _BackupByteBudget budget,
) {
  try {
    final zf = header.file;
    if (zf == null) {
      throw FileAccessFailure(
        message: '无法读取压缩包条目：$entryPath',
        filePath: archivePath,
      );
    }
    zf.verify = true;
    zf.throwOnError = true;
    final archiveFile = ArchiveFile.file(
      header.filename,
      zf.uncompressedSize,
      zf,
    )..compression = zf.compressionMethod;
    final initialReserve =
        (header.uncompressedSize > 0 && header.uncompressedSize <= 1 << 20)
        ? header.uncompressedSize
        : null;
    final memOut = OutputMemoryStream(size: initialReserve);
    final bounded = _BoundedMemoryOutputStream(
      delegate: memOut,
      maxEntryBytes: _maxEntryBytes,
      totalBudget: budget,
      entryPath: entryPath,
      archivePath: archivePath,
    );
    archiveFile.writeContent(bounded, freeMemory: true);
    archiveFile.clear();
    return memOut.getBytes();
  } catch (error, stackTrace) {
    if (error is FileAccessFailure) rethrow;
    throw FileAccessFailure(
      message: '备份条目损坏 ($entryPath)：$error',
      filePath: archivePath,
      cause: error,
      stackTrace: stackTrace,
    );
  }
}

Map<String, Object?> _decodeJsonMapBytes(
  Uint8List bytes,
  String archivePath,
  String entryPath,
) {
  try {
    final text = utf8.decode(bytes, allowMalformed: false);
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const FormatException('Expected JSON object');
    }
    return Map<String, Object?>.from(decoded);
  } catch (error, stackTrace) {
    throw FileAccessFailure(
      message: '无效的 JSON 对象 ($entryPath)：$error',
      filePath: archivePath,
      cause: error,
      stackTrace: stackTrace,
    );
  }
}

List<T> _parseList<T>(
  ZipFileHeader header,
  String archivePath,
  String entryPath,
  _BackupByteBudget budget,
  T Function(Map<String, Object?> json) mapper,
) {
  final bytes = _readHeaderBytesBounded(
    header,
    archivePath,
    entryPath,
    budget,
  );
  try {
    final text = utf8.decode(bytes, allowMalformed: false);
    final decoded = jsonDecode(text);
    if (decoded is! List) {
      throw const FormatException('Expected JSON array');
    }
    final items = <T>[];
    for (final element in decoded) {
      if (element is! Map) {
        throw const FormatException('Expected JSON object item in array');
      }
      items.add(mapper(Map<String, Object?>.from(element)));
    }
    return items;
  } catch (error, stackTrace) {
    if (error is FileAccessFailure) rethrow;
    throw FileAccessFailure(
      message: '解析数据表 $entryPath 失败：$error',
      filePath: archivePath,
      cause: error,
      stackTrace: stackTrace,
    );
  }
}

BackupManifest _parseManifest(
  Map<String, Object?> json,
  String archivePath,
  int maxSupportedSchemaVersion,
) {
  final formatVersion = _requireInt(json, 'formatVersion');
  if (formatVersion < 1 || formatVersion > DriftBackupRepository.supportedFormatVersion) {
    throw FileAccessFailure(
      message: '不支持的备份格式版本：v$formatVersion',
      filePath: archivePath,
    );
  }

  final appVersion = _requireNonEmptyString(json, 'appVersion');
  final schemaVersion = _requireInt(json, 'schemaVersion');
  if (schemaVersion < 1 || schemaVersion > maxSupportedSchemaVersion) {
    throw FileAccessFailure(
      message:
          '备份数据库 Schema 版本 (v$schemaVersion) 高于当前应用支持版本 (v$maxSupportedSchemaVersion)',
      filePath: archivePath,
    );
  }

  final exportedAt = _requireDateTime(json, 'exportedAt');
  final rawCounts = json['counts'] ?? json['recordCounts'];
  if (rawCounts is! Map) {
    throw FileAccessFailure(
      message: 'manifest.json 缺少有效的 counts 字段',
      filePath: archivePath,
    );
  }

  final counts = <String, int>{};
  for (final entry in rawCounts.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || value is! num) {
      throw FileAccessFailure(
        message: 'manifest.json counts 字段格式无效',
        filePath: archivePath,
      );
    }
    counts[key] = value.toInt();
  }

  return BackupManifest(
    formatVersion: formatVersion,
    appVersion: appVersion,
    schemaVersion: schemaVersion,
    exportedAt: exportedAt,
    recordCounts: counts,
  );
}
