import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../../../domain/failures/app_failure.dart';
import 'epub_path_utils.dart';

/// Hard limits guarding against decompression bombs and pathological EPUB ZIPs.
abstract final class EpubArchiveLimits {
  static const int maxArchiveEntries = 20000;
  static const int maxEntryBytes = 128 * 1024 * 1024;
  static const int maxTotalArchiveBytes = 1024 * 1024 * 1024;
  static const int maxCachedInlineImageBytesTotal = 8 * 1024 * 1024;
  static const int maxCachedSingleInlineImageBytes = 2 * 1024 * 1024;
}

/// Package-internal abstraction over a single entry inside an EPUB archive.
abstract interface class EpubArchiveEntry {
  String get normalizedPath;
  Uint8List readBytes();
  Uint8List? readBytesSafe();
}

/// Package-internal archive index abstraction shared by disk central-directory
/// indices and in-memory `Archive` views.
abstract class EpubArchiveIndex {
  String? cachedOpfPath;
  final Map<String, ({bool valid, int width, int height})> _probedImages =
      <String, ({bool valid, int width, int height})>{};

  bool get isEmpty;
  Iterable<EpubArchiveEntry> get entries;

  EpubArchiveEntry? find(String path);
  EpubArchiveEntry? findAny(Iterable<String> paths);

  ({bool valid, int width, int height})? getCachedImageProbe(
    String normalizedPath,
  ) => _probedImages[normalizedPath];

  void cacheImageProbe(
    String normalizedPath, {
    required bool valid,
    int width = 0,
    int height = 0,
  }) {
    _probedImages[normalizedPath] = (
      valid: valid,
      width: width,
      height: height,
    );
  }

  void cacheInlineImageBytes(String normalizedPath, Uint8List bytes) {}

  /// Shared exact-then-case-insensitive lookup across normalized path maps.
  static T? findInMaps<T extends EpubArchiveEntry>(
    Map<String, T> exact,
    Map<String, T> lower,
    String path,
  ) {
    final norm = EpubPathUtils.normalizeArchivePath(path);
    if (norm.isEmpty) return null;
    return exact[norm] ?? lower[norm.toLowerCase()];
  }

  /// Shared multi-candidate lookup prioritizing any exact match before falling
  /// back to case-insensitive matches.
  static T? findAnyInMaps<T extends EpubArchiveEntry>(
    Map<String, T> exact,
    Map<String, T> lower,
    Iterable<String> paths,
  ) {
    for (final path in paths) {
      final norm = EpubPathUtils.normalizeArchivePath(path);
      if (norm.isEmpty) continue;
      final exactHit = exact[norm];
      if (exactHit != null) return exactHit;
    }
    for (final path in paths) {
      final norm = EpubPathUtils.normalizeArchivePath(path);
      if (norm.isEmpty) continue;
      final lowerHit = lower[norm.toLowerCase()];
      if (lowerHit != null) return lowerHit;
    }
    return null;
  }
}

/// Security validation and shared limits/decompression guards for EPUB ZIPs.
abstract final class EpubArchiveSecurity {
  static bool isForbiddenZipHeader(ZipFileHeader header) {
    final hostOs = header.versionMadeBy >> 8;
    final entryMode = header.externalFileAttributes >> 16;
    if (isForbiddenArchiveMode(entryMode)) {
      return true;
    }
    // Reject DOS/Windows reparse points (junctions / symlinks).
    if ((hostOs == 0 || hostOs == 10 || hostOs == 14) &&
        (header.externalFileAttributes & 0x0400) != 0) {
      return true;
    }
    return false;
  }

  static bool isForbiddenArchiveMode(int mode) {
    final fileType = mode & 0xf000;
    return fileType != 0 && fileType != 0x8000 && fileType != 0x4000;
  }

  static void validateZipEntryName(String rawName) {
    if (rawName.contains('\u0000')) {
      throw SourceParseFailure(
        message: 'EPUB archive entry contains NUL byte: $rawName',
        step: 'detail',
        rule: rawName,
      );
    }
    var trimmed = rawName.replaceAll('\\', '/').trim();
    if (trimmed.isEmpty) return;
    if (trimmed.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(trimmed)) {
      throw SourceParseFailure(
        message: 'EPUB archive entry uses forbidden absolute path: $rawName',
        step: 'detail',
        rule: rawName,
      );
    }
    while (trimmed.startsWith('./')) {
      trimmed = trimmed.substring(2);
    }
    if (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    if (trimmed.isEmpty) return;
    for (final segment in trimmed.split('/')) {
      if (segment == '..') {
        throw SourceParseFailure(
          message: 'EPUB archive entry contains path traversal: $rawName',
          step: 'detail',
          rule: rawName,
        );
      }
    }
  }

  /// Validates single-entry and cumulative byte limits and returns the updated
  /// cumulative declared byte count.
  static int checkDeclaredEntrySize({
    required String rawName,
    required int declaredSize,
    required int totalDeclaredBytes,
  }) {
    if (declaredSize < 0 || declaredSize > EpubArchiveLimits.maxEntryBytes) {
      throw SourceParseFailure(
        message:
            'EPUB entry exceeds the ${EpubArchiveLimits.maxEntryBytes} byte decompression limit: $rawName',
        step: 'detail',
        rule: rawName,
      );
    }
    if (declaredSize >
        EpubArchiveLimits.maxTotalArchiveBytes - totalDeclaredBytes) {
      throw const SourceParseFailure(
        message:
            'EPUB archive exceeds the ${EpubArchiveLimits.maxTotalArchiveBytes} cumulative byte limit',
        step: 'detail',
      );
    }
    return totalDeclaredBytes + declaredSize;
  }

  /// Decompresses an entry via [BoundedMemoryOutputStream] and wraps archive or
  /// format errors into [SourceParseFailure].
  static Uint8List decompressBounded({
    required String normalizedPath,
    required int declaredSize,
    required void Function(BoundedMemoryOutputStream output) decompress,
  }) {
    if (declaredSize < 0 || declaredSize > EpubArchiveLimits.maxEntryBytes) {
      throw SourceParseFailure(
        message: 'EPUB entry exceeds the decompression limit: $normalizedPath',
        step: 'content',
        rule: normalizedPath,
      );
    }
    try {
      final initialSize =
          (declaredSize > 0 && declaredSize <= 4 * 1024 * 1024)
              ? declaredSize
              : null;
      final output = BoundedMemoryOutputStream(
        maxBytes: EpubArchiveLimits.maxEntryBytes,
        entryPath: normalizedPath,
        initialSize: initialSize,
      );
      decompress(output);
      return output.takeExactBytes();
    } on AppFailure {
      rethrow;
    } on ArchiveException catch (e, st) {
      throw SourceParseFailure(
        message: 'Corrupted EPUB entry "$normalizedPath": ${e.message}',
        step: 'content',
        rule: normalizedPath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on FormatException catch (e, st) {
      throw SourceParseFailure(
        message: 'Corrupted EPUB entry "$normalizedPath": ${e.message}',
        step: 'content',
        rule: normalizedPath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    }
  }

  /// Maps ZIP/XML/payload exceptions into [SourceParseFailure], or returns
  /// `null` when [error] is not a recognized package/archive parse exception.
  static SourceParseFailure? tryMapParseException(
    Object error,
    StackTrace st, {
    required String step,
    String? rule,
    String archivePrefix = 'Malformed or corrupted EPUB ZIP archive',
    String rangePrefix = 'Truncated or corrupted EPUB ZIP structure',
    bool includePackageErrors = true,
  }) {
    final trace = StackTrace.fromString(st.toString());
    if (error is ArchiveException) {
      return SourceParseFailure(
        message: '$archivePrefix: ${error.message}',
        step: step,
        rule: rule,
        cause: error.toString(),
        stackTrace: trace,
      );
    }
    if (error is XmlException && includePackageErrors) {
      return SourceParseFailure(
        message: 'Malformed XML in EPUB package: ${error.message}',
        step: step,
        rule: rule,
        cause: error.toString(),
        stackTrace: trace,
      );
    }
    if (error is FormatException && includePackageErrors) {
      return SourceParseFailure(
        message: 'Malformed EPUB archive payload: ${error.message}',
        step: step,
        rule: rule,
        cause: error.toString(),
        stackTrace: trace,
      );
    }
    if (error is RangeError && includePackageErrors) {
      return SourceParseFailure(
        message: '$rangePrefix: $error',
        step: step,
        rule: rule,
        cause: error.toString(),
        stackTrace: trace,
      );
    }
    return null;
  }

  static void ensureReadableFileSync(String filePath) {
    try {
      final type = FileSystemEntity.typeSync(filePath);
      if (type == FileSystemEntityType.notFound) {
        throw FileAccessFailure(
          message: 'EPUB file does not exist: $filePath',
          filePath: filePath,
        );
      }
      if (type == FileSystemEntityType.directory) {
        throw FileAccessFailure(
          message: 'Expected an EPUB file but found a directory: $filePath',
          filePath: filePath,
        );
      }
    } on FileSystemException catch (e, st) {
      throw FileAccessFailure(
        message: 'Cannot access EPUB file: ${e.message}',
        filePath: filePath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    }
  }
}

/// Zip-bomb-guarded [OutputStream] capping decompressed bytes to [maxBytes].
class BoundedMemoryOutputStream extends OutputStream {
  BoundedMemoryOutputStream({
    required this.maxBytes,
    required this.entryPath,
    int? initialSize,
  }) : _delegate = OutputMemoryStream(size: initialSize),
       super(byteOrder: ByteOrder.littleEndian);

  final int maxBytes;
  final String entryPath;
  final OutputMemoryStream _delegate;

  @override
  ByteOrder get byteOrder => _delegate.byteOrder;

  @override
  set byteOrder(ByteOrder value) => _delegate.byteOrder = value;

  @override
  int get length => _delegate.length;

  @override
  void clear() => _delegate.clear();

  @override
  void flush() => _delegate.flush();

  @override
  void reserve(int total) {
    if (total > maxBytes) {
      throw SourceParseFailure(
        message: 'EPUB entry exceeds the decompression limit: $entryPath',
        step: 'content',
        rule: entryPath,
      );
    }
    _delegate.reserve(total);
  }

  @override
  void writeByte(int value) {
    _ensureCanWrite(1);
    _delegate.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final count = length ?? bytes.length;
    _ensureCanWrite(count);
    _delegate.writeBytes(bytes, length: length);
  }

  @override
  void writeRange(Uint8List bytes, int start, int end) {
    _ensureCanWrite(end - start);
    _delegate.writeRange(bytes, start, end);
  }

  @override
  void writeStream(InputStream stream) {
    if (stream is InputDecodeStream) {
      final held = stream.position;
      final chunk = Uint8List(16 * 1024);
      try {
        while (!stream.isEOS) {
          final got = stream.readInto(chunk, 0, chunk.length);
          if (got <= 0) return;
          _ensureCanWrite(got);
          _delegate.writeBytes(chunk, length: got);
        }
      } finally {
        stream.setPosition(held);
      }
      return;
    }
    _ensureCanWrite(stream.length);
    _delegate.writeStream(stream);
  }

  @override
  void writeUint16(int value) {
    _ensureCanWrite(2);
    _delegate.writeUint16(value);
  }

  @override
  void writeUint32(int value) {
    _ensureCanWrite(4);
    _delegate.writeUint32(value);
  }

  @override
  void writeUint64(int value) {
    _ensureCanWrite(8);
    _delegate.writeUint64(value);
  }

  @override
  void writeBackReference(int distance, int count) {
    _ensureCanWrite(count);
    _delegate.writeBackReference(distance, count);
  }

  @override
  Uint8List subset(int start, [int? end]) => _delegate.subset(start, end);

  Uint8List takeExactBytes() {
    final view = _delegate.getBytes();
    if (view.isEmpty) return Uint8List(0);
    if (view.buffer.lengthInBytes > view.length * 2 &&
        view.buffer.lengthInBytes > 4096) {
      return Uint8List.fromList(view);
    }
    return view;
  }

  void _ensureCanWrite(int count) {
    if (count <= 0) return;
    if (count > maxBytes - _delegate.length) {
      throw SourceParseFailure(
        message: 'EPUB entry exceeds the decompression limit: $entryPath',
        step: 'content',
        rule: entryPath,
      );
    }
  }
}
