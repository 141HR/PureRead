part of 'drift_backup_repository.dart';

String _writeArchiveAtomicallyImpl({
  required String targetArchivePath,
  required void Function(File tempFile) writeTempArchive,
  void Function(File tempFile, File targetFile)? onReplaceTarget,
}) {
  final targetFile = File(targetArchivePath);
  final tempFile = File('$targetArchivePath.tmp');
  final backupFile = File('$targetArchivePath.bak');
  var movedTargetToBackup = false;
  try {
    if (!targetFile.parent.existsSync()) {
      targetFile.parent.createSync(recursive: true);
    }
    if (tempFile.existsSync()) {
      tempFile.deleteSync();
    }
    writeTempArchive(tempFile);

    if (targetFile.existsSync()) {
      if (backupFile.existsSync()) {
        backupFile.deleteSync();
      }
      targetFile.renameSync(backupFile.path);
      movedTargetToBackup = true;
    }

    if (onReplaceTarget != null) {
      onReplaceTarget(tempFile, targetFile);
    } else {
      tempFile.renameSync(targetFile.path);
    }

    if (movedTargetToBackup && backupFile.existsSync()) {
      try {
        backupFile.deleteSync();
      } catch (_) {
        // Best-effort .bak cleanup after successful replacement.
      }
    }
    return targetFile.path;
  } catch (error, stackTrace) {
    if (movedTargetToBackup &&
        !targetFile.existsSync() &&
        backupFile.existsSync()) {
      try {
        backupFile.renameSync(targetFile.path);
      } catch (_) {
        // Best-effort rollback if target rename failed.
      }
    }
    if (tempFile.existsSync()) {
      try {
        tempFile.deleteSync();
      } catch (_) {
        // Best-effort temp cleanup.
      }
    }
    if (error is AppFailure) rethrow;
    throw FileAccessFailure(
      message: '写入备份文件失败：$error',
      filePath: targetArchivePath,
      cause: error,
      stackTrace: stackTrace,
    );
  }
}

class _BackupByteBudget {
  _BackupByteBudget(this.maxTotalBytes);

  final int maxTotalBytes;
  int _written = 0;

  int get remaining => maxTotalBytes - _written;

  void consume(int count) {
    _written += count;
  }
}

class _BoundedMemoryOutputStream implements OutputStream {
  _BoundedMemoryOutputStream({
    required this.delegate,
    required this.maxEntryBytes,
    required this.totalBudget,
    required this.entryPath,
    required this.archivePath,
  });

  final OutputMemoryStream delegate;
  final int maxEntryBytes;
  final _BackupByteBudget totalBudget;
  final String entryPath;
  final String archivePath;
  int _entryWritten = 0;

  @override
  ByteOrder get byteOrder => delegate.byteOrder;

  @override
  set byteOrder(ByteOrder value) => delegate.byteOrder = value;

  @override
  int get length => delegate.length;

  @override
  bool get isOpen => delegate.isOpen;

  @override
  void open() => delegate.open();

  @override
  Future<void> close() => delegate.close();

  @override
  void closeSync() => delegate.closeSync();

  @override
  void clear() => delegate.clear();

  @override
  void flush() => delegate.flush();

  @override
  void reserve(int total) {
    if (total > 0) {
      _ensureAvailable(total);
      delegate.reserve(total);
    }
  }

  @override
  void writeByte(int value) {
    _consume(1);
    delegate.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final count = length ?? bytes.length;
    _consume(count);
    delegate.writeBytes(bytes, length: length);
  }

  @override
  void writeRange(Uint8List bytes, int start, int end) {
    final count = end - start;
    _consume(count);
    delegate.writeRange(bytes, start, end);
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
          _consume(got);
          delegate.writeBytes(chunk, length: got);
        }
      } finally {
        stream.setPosition(held);
      }
      return;
    }

    var left = stream.length;
    if (left <= 0) return;
    _ensureAvailable(left);
    final held = stream.position;
    const maxChunkSize = 1 << 20;
    final chunk = Uint8List(left < maxChunkSize ? left : maxChunkSize);
    try {
      while (left > 0) {
        final toRead = left < chunk.length ? left : chunk.length;
        final got = stream.readInto(chunk, 0, toRead);
        if (got <= 0) return;
        _consume(got);
        delegate.writeBytes(chunk, length: got);
        left -= got;
      }
    } finally {
      stream.setPosition(held);
    }
  }

  @override
  void writeUint16(int value) {
    _consume(2);
    delegate.writeUint16(value);
  }

  @override
  void writeUint32(int value) {
    _consume(4);
    delegate.writeUint32(value);
  }

  @override
  void writeUint64(int value) {
    _consume(8);
    delegate.writeUint64(value);
  }

  @override
  void writeBackReference(int distance, int count) {
    _consume(count);
    delegate.writeBackReference(distance, count);
  }

  @override
  Uint8List subset(int start, [int? end]) => delegate.subset(start, end);

  @override
  Uint8List getBytes() => delegate.getBytes();

  void _ensureAvailable(int count) {
    if (count <= 0) return;
    if (count > maxEntryBytes - _entryWritten) {
      throw FileAccessFailure(
        message: '备份包内单个文件超过上限：$entryPath',
        filePath: archivePath,
      );
    }
    if (count > totalBudget.remaining) {
      throw FileAccessFailure(
        message: '备份包解压总大小超过上限',
        filePath: archivePath,
      );
    }
  }

  void _consume(int count) {
    if (count <= 0) return;
    _ensureAvailable(count);
    _entryWritten += count;
    totalBudget.consume(count);
  }
}
