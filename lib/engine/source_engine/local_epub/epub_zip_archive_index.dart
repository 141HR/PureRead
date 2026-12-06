import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../../../domain/failures/app_failure.dart';
import 'epub_archive_guard.dart';
import 'epub_path_utils.dart';

/// Package-internal helper returning the [EpubArchiveIndex] view of [index].
EpubArchiveIndex zipArchiveViewOf(EpubZipArchiveIndex index) => index._view;

/// Security-validated central-directory index for an EPUB ZIP file on disk.
///
/// Built once via `ZipDirectory().headers(..., files: false)` without
/// constructing `Archive` / `ArchiveFile` wrappers or decompressing entries
/// upfront. Reused inside [EpubIsolateWorker] alongside pooled file access and
/// bounded inline-image dimension/byte caches.
class EpubZipArchiveIndex {
  EpubZipArchiveIndex._(
    this._exact,
    this._lower, {
    required this.filePath,
    required this.fileSize,
    required this.modifiedMs,
    required this.centralDirectoryOffset,
    this.maxCachedImageBytes = EpubArchiveLimits.maxCachedInlineImageBytesTotal,
  }) {
    _view = _ZipArchiveView(this);
  }

  factory EpubZipArchiveIndex.fromStream(
    InputFileStream input, {
    required String filePath,
    required int fileSize,
    required int modifiedMs,
    int maxCachedImageBytes = EpubArchiveLimits.maxCachedInlineImageBytesTotal,
  }) {
    final heldOrder = input.byteOrder;
    input.byteOrder = ByteOrder.littleEndian;
    try {
      final dir = ZipDirectory();
      final exact = <String, _ZipHeaderArchiveEntry>{};
      final lower = <String, _ZipHeaderArchiveEntry>{};

      var totalHeaders = 0;
      var totalDeclaredBytes = 0;

      for (final header in dir.headers(input, verify: true, files: false)) {
        totalHeaders++;
        if (totalHeaders > EpubArchiveLimits.maxArchiveEntries) {
          throw const SourceParseFailure(
            message:
                'EPUB archive exceeds the ${EpubArchiveLimits.maxArchiveEntries} entry limit',
            step: 'detail',
          );
        }

        if (EpubArchiveSecurity.isForbiddenZipHeader(header)) {
          throw SourceParseFailure(
            message:
                'EPUB archive contains forbidden link or special entry: ${header.filename}',
            step: 'detail',
            rule: header.filename,
          );
        }

        EpubArchiveSecurity.validateZipEntryName(header.filename);

        final mode = header.externalFileAttributes;
        final entryMode = mode >> 16;
        final isDirectory = header.filename.endsWith('/') ||
            header.filename.endsWith('\\') ||
            (header.versionMadeBy >> 8 == 0 && (mode & 0x10) != 0) ||
            (header.versionMadeBy >> 8 == 3 && (entryMode & 0xf000) == 0x4000);
        if (isDirectory) continue;

        totalDeclaredBytes = EpubArchiveSecurity.checkDeclaredEntrySize(
          rawName: header.filename,
          declaredSize: header.uncompressedSize,
          totalDeclaredBytes: totalDeclaredBytes,
        );

        final normalized = EpubPathUtils.normalizeArchivePath(header.filename);
        if (normalized.isEmpty) continue;
        if (normalized.startsWith('__MACOSX/') || normalized == '__MACOSX') {
          continue;
        }

        final entry = _ZipHeaderArchiveEntry._(
          normalizedPath: normalized,
          header: header,
        );
        exact.remove(normalized);
        exact[normalized] = entry;
        lower[normalized.toLowerCase()] = entry;
      }

      if (dir.filePosition < 0) {
        throw ArchiveException('zip: end of central directory not found');
      }

      final index = EpubZipArchiveIndex._(
        exact,
        lower,
        filePath: filePath,
        fileSize: fileSize,
        modifiedMs: modifiedMs,
        centralDirectoryOffset: dir.centralDirectoryOffset,
        maxCachedImageBytes: maxCachedImageBytes,
      );
      for (final entry in exact.values) {
        entry._index = index;
      }
      return index;
    } finally {
      input.byteOrder = heldOrder;
    }
  }

  final String filePath;
  final int fileSize;
  final int modifiedMs;
  final int centralDirectoryOffset;
  final int maxCachedImageBytes;
  final Map<String, _ZipHeaderArchiveEntry> _exact;
  final Map<String, _ZipHeaderArchiveEntry> _lower;
  late final _ZipArchiveView _view;

  /// Optional cached fast file hash for repeated `parseFile` calls.
  String? cachedFileHash;

  /// Number of ZIP entry decompressions performed through this index.
  int entryDecompressionCount = 0;

  final Map<String, Uint8List> _inlineImageBytes = <String, Uint8List>{};
  int _cachedImageBytesTotal = 0;
  InputFileStream? _currentStream;

  /// Binds [input] for synchronous single-entry decompression inside [body].
  T runWithStream<T>(InputFileStream input, T Function() body) {
    final prev = _currentStream;
    _currentStream = input;
    try {
      return body();
    } finally {
      _currentStream = prev;
    }
  }

  void _cacheInlineImageBytes(String normalizedPath, Uint8List bytes) {
    if (maxCachedImageBytes <= 0 ||
        bytes.isEmpty ||
        bytes.length > EpubArchiveLimits.maxCachedSingleInlineImageBytes ||
        bytes.length > maxCachedImageBytes) {
      return;
    }
    final existing = _inlineImageBytes.remove(normalizedPath);
    if (existing != null) {
      _cachedImageBytesTotal -= existing.length;
    }
    while (_cachedImageBytesTotal + bytes.length > maxCachedImageBytes &&
        _inlineImageBytes.isNotEmpty) {
      final oldestKey = _inlineImageBytes.keys.first;
      final evicted = _inlineImageBytes.remove(oldestKey);
      if (evicted != null) {
        _cachedImageBytesTotal -= evicted.length;
      }
    }
    _inlineImageBytes[normalizedPath] = bytes;
    _cachedImageBytesTotal += bytes.length;
  }

  Uint8List? _getCachedInlineImageBytes(String normalizedPath) {
    final hit = _inlineImageBytes.remove(normalizedPath);
    if (hit != null) {
      _inlineImageBytes[normalizedPath] = hit;
    }
    return hit;
  }

  Uint8List _readHeaderEntryBytes(_ZipHeaderArchiveEntry entry) {
    final cached = _getCachedInlineImageBytes(entry.normalizedPath);
    if (cached != null) {
      return cached;
    }
    final input = _currentStream;
    if (input == null) {
      throw StateError(
        'No active InputFileStream attached to EpubZipArchiveIndex',
      );
    }
    final header = entry.header;
    if (header.uncompressedSize < 0 ||
        header.uncompressedSize > EpubArchiveLimits.maxEntryBytes) {
      throw SourceParseFailure(
        message:
            'EPUB entry exceeds the decompression limit: ${entry.normalizedPath}',
        step: 'content',
        rule: entry.normalizedPath,
      );
    }
    if (header.localHeaderOffset < 0 ||
        header.localHeaderOffset >= centralDirectoryOffset) {
      throw SourceParseFailure(
        message:
            'Corrupted EPUB entry "${entry.normalizedPath}": local header offset out of bounds',
        step: 'content',
        rule: entry.normalizedPath,
      );
    }

    final heldOrder = input.byteOrder;
    input.byteOrder = ByteOrder.littleEndian;
    try {
      final entryStream = input.subset(
        position: header.localHeaderOffset,
        length: centralDirectoryOffset - header.localHeaderOffset,
      );
      final zf = ZipFile(header)
        ..verify = true
        ..throwOnError = true;
      zf.read(entryStream, verify: true);

      return EpubArchiveSecurity.decompressBounded(
        normalizedPath: entry.normalizedPath,
        declaredSize: zf.uncompressedSize,
        decompress: (output) {
          entryDecompressionCount++;
          zf.decompress(output);
        },
      );
    } on AppFailure {
      rethrow;
    } on ArchiveException catch (e, st) {
      throw SourceParseFailure(
        message:
            'Corrupted EPUB entry "${entry.normalizedPath}": ${e.message}',
        step: 'content',
        rule: entry.normalizedPath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on FormatException catch (e, st) {
      throw SourceParseFailure(
        message:
            'Corrupted EPUB entry "${entry.normalizedPath}": ${e.message}',
        step: 'content',
        rule: entry.normalizedPath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } finally {
      input.byteOrder = heldOrder;
    }
  }
}

class _ZipArchiveView extends EpubArchiveIndex {
  _ZipArchiveView(this._owner);

  final EpubZipArchiveIndex _owner;

  @override
  bool get isEmpty => _owner._exact.isEmpty;

  @override
  Iterable<EpubArchiveEntry> get entries => _owner._exact.values;

  @override
  EpubArchiveEntry? find(String path) =>
      EpubArchiveIndex.findInMaps(_owner._exact, _owner._lower, path);

  @override
  EpubArchiveEntry? findAny(Iterable<String> paths) =>
      EpubArchiveIndex.findAnyInMaps(_owner._exact, _owner._lower, paths);

  @override
  void cacheInlineImageBytes(String normalizedPath, Uint8List bytes) {
    _owner._cacheInlineImageBytes(normalizedPath, bytes);
  }
}

class _ZipHeaderArchiveEntry implements EpubArchiveEntry {
  _ZipHeaderArchiveEntry._({
    required this.normalizedPath,
    required this.header,
  });

  @override
  final String normalizedPath;
  final ZipFileHeader header;
  late EpubZipArchiveIndex _index;

  @override
  Uint8List readBytes() => _index._readHeaderEntryBytes(this);

  @override
  Uint8List? readBytesSafe() {
    if (header.uncompressedSize < 0 ||
        header.uncompressedSize > EpubArchiveLimits.maxEntryBytes) {
      return null;
    }
    try {
      return _index._readHeaderEntryBytes(this);
    } catch (_) {
      return null;
    }
  }
}

class _MemoryArchiveEntry implements EpubArchiveEntry {
  const _MemoryArchiveEntry({
    required this.normalizedPath,
    required this.file,
  });

  @override
  final String normalizedPath;
  final ArchiveFile file;

  @override
  Uint8List readBytes() => EpubArchiveSecurity.decompressBounded(
    normalizedPath: normalizedPath,
    declaredSize: file.size,
    decompress: (output) => file.writeContent(output, freeMemory: false),
  );

  @override
  Uint8List? readBytesSafe() {
    if (file.size < 0 || file.size > EpubArchiveLimits.maxEntryBytes) {
      return null;
    }
    try {
      return readBytes();
    } catch (_) {
      return null;
    }
  }
}

/// Package-internal in-memory [EpubArchiveIndex] backed by a decoded [Archive].
class MemoryEpubArchiveIndex extends EpubArchiveIndex {
  MemoryEpubArchiveIndex._(this._exact, this._lower);

  factory MemoryEpubArchiveIndex.fromArchive(Archive archive) {
    final exact = <String, _MemoryArchiveEntry>{};
    final lower = <String, _MemoryArchiveEntry>{};
    var totalHeaders = 0;
    var totalDeclaredBytes = 0;

    for (final file in archive.files) {
      totalHeaders++;
      if (totalHeaders > EpubArchiveLimits.maxArchiveEntries) {
        throw const SourceParseFailure(
          message:
              'EPUB archive exceeds the ${EpubArchiveLimits.maxArchiveEntries} entry limit',
          step: 'detail',
        );
      }
      if (file.isSymbolicLink ||
          file.isHardLink ||
          EpubArchiveSecurity.isForbiddenArchiveMode(file.mode)) {
        throw SourceParseFailure(
          message:
              'EPUB archive contains forbidden link or special entry: ${file.name}',
          step: 'detail',
          rule: file.name,
        );
      }
      EpubArchiveSecurity.validateZipEntryName(file.name);
      if (!file.isFile) continue;

      totalDeclaredBytes = EpubArchiveSecurity.checkDeclaredEntrySize(
        rawName: file.name,
        declaredSize: file.size,
        totalDeclaredBytes: totalDeclaredBytes,
      );

      final normalized = EpubPathUtils.normalizeArchivePath(file.name);
      if (normalized.isEmpty) continue;
      if (normalized.startsWith('__MACOSX/') || normalized == '__MACOSX') {
        continue;
      }
      final entry = _MemoryArchiveEntry(
        normalizedPath: normalized,
        file: file,
      );
      exact.remove(normalized);
      exact[normalized] = entry;
      lower[normalized.toLowerCase()] = entry;
    }

    return MemoryEpubArchiveIndex._(exact, lower);
  }

  final Map<String, _MemoryArchiveEntry> _exact;
  final Map<String, _MemoryArchiveEntry> _lower;

  @override
  bool get isEmpty => _exact.isEmpty;

  @override
  Iterable<EpubArchiveEntry> get entries => _exact.values;

  @override
  EpubArchiveEntry? find(String path) =>
      EpubArchiveIndex.findInMaps(_exact, _lower, path);

  @override
  EpubArchiveEntry? findAny(Iterable<String> paths) =>
      EpubArchiveIndex.findAnyInMaps(_exact, _lower, paths);
}
