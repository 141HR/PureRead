import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import '../../domain/domain.dart';

/// Persisted result written by `apply_update.ps1` after replacing Windows files.
class WindowsUpdateLastResult {
  final String status;
  final String? targetVersion;
  final String? errorMessage;
  final DateTime? timestamp;

  const WindowsUpdateLastResult({
    required this.status,
    this.targetVersion,
    this.errorMessage,
    this.timestamp,
  });

  bool get isRolledBack => status == 'rolled_back' || status == 'failed';
}

/// Coordinates safe background zip extraction, writable-directory / UAC probing,
/// rollback-safe PowerShell script generation, and clean runtime shutdown on Windows.
class WindowsUpdateInstaller {
  static const String lastResultFileName = 'last_update_result.json';
  static const String applyScriptFileName = 'apply_update.ps1';
  static const String planFileName = 'update_plan.json';
  static const String requiredExecutableName = 'pureread.exe';

  final String allowedExecutableName;

  const WindowsUpdateInstaller({
    this.allowedExecutableName = requiredExecutableName,
  });

  /// Extracts [zipPath] into [stagingDirPath] inside a background isolate while
  /// enforcing zip-slip containment, blocking symlinks & portable-mode entries,
  /// and verifying that [requiredExecutableName] exists cleanly.
  static Future<void> extractZipSafely({
    required String zipPath,
    required String stagingDirPath,
    String requiredExecutableName = requiredExecutableName,
  }) async {
    try {
      await Isolate.run(
        () => _extractZipSafelySync(
          zipPath: zipPath,
          stagingDirPath: stagingDirPath,
          requiredExecutableName: requiredExecutableName,
        ),
      );
    } catch (error, stackTrace) {
      if (error is FileAccessFailure) rethrow;
      throw FileAccessFailure(
        message: '解压更新包失败：$error',
        filePath: zipPath,
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Validates that [entryName] stays strictly inside [canonicalRoot] and does
  /// not attempt to overwrite Windows portable marker/data paths.
  static List<String> validateArchiveEntrySegments(String entryName) {
    final trimmed = entryName.replaceAll(r'\', '/');
    if (trimmed.isEmpty ||
        trimmed.contains('\u0000') ||
        trimmed.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(trimmed)) {
      throw FileAccessFailure(
        message: '更新包内包含非法绝对路径：$entryName',
        filePath: entryName,
      );
    }

    final withoutTrailingSlash = trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
    if (withoutTrailingSlash.isEmpty) {
      return const <String>[];
    }

    final segments = withoutTrailingSlash.split('/');
    for (final segment in segments) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        throw FileAccessFailure(
          message: '更新包内包含越界路径段：$entryName',
          filePath: entryName,
        );
      }
    }

    final topSegment = segments.first.toLowerCase();
    if (topSegment == '.portable' || topSegment == 'portable') {
      throw FileAccessFailure(
        message: '更新包禁止包含便携模式数据目录 ($topSegment)',
        filePath: entryName,
      );
    }

    return segments;
  }

  /// Probes whether [dirPath] permits direct non-elevated file creation/deletion.
  Future<bool> isDirectoryWritable(String dirPath) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) return false;
    final probePath = p.join(
      dirPath,
      '.pureread_update_probe_${DateTime.now().microsecondsSinceEpoch}',
    );
    final probeFile = File(probePath);
    try {
      await probeFile.writeAsString('ok', flush: true);
      await probeFile.delete();
      return true;
    } catch (_) {
      try {
        if (await probeFile.exists()) {
          await probeFile.delete();
        }
      } catch (_) {
        // Ignore probe cleanup errors.
      }
      return false;
    }
  }

  /// Stages [zipPath], writes `update_plan.json` + `apply_update.ps1`, spawns
  /// the detached PowerShell updater (elevating if needed), and only disposes
  /// runtime & exits AFTER the updater process has launched successfully.
  Future<AppUpdateInstallResult> prepareAndLaunch({
    required String zipPath,
    required AppVersion targetVersion,
    required AppRuntimeInfo runtimeInfo,
    required Directory updatesCacheDir,
    required AppUpdatePlatformBridge bridge,
    Future<void> Function()? onBeforeExit,
  }) async {
    final exePath = runtimeInfo.executablePath?.trim() ?? '';
    if (exePath.isEmpty) {
      return const AppUpdateInstallResult(
        outcome: AppUpdateInstallOutcome.failed,
        message: '无法定位当前应用可执行文件路径，请手动解压更新包覆盖安装',
      );
    }
    final exeName = p.basename(exePath);
    if (exeName.toLowerCase() != allowedExecutableName.toLowerCase()) {
      return AppUpdateInstallResult(
        outcome: AppUpdateInstallOutcome.unsupported,
        message: '当前运行进程 ($exeName) 非标准发行可执行文件，已跳过自动覆盖',
      );
    }

    final pid = runtimeInfo.pid ?? 0;
    if (pid <= 0) {
      return const AppUpdateInstallResult(
        outcome: AppUpdateInstallOutcome.failed,
        message: '无法获取当前进程 PID，请手动安装下载的更新包',
      );
    }

    final safeTag = targetVersion.displayTag.replaceAll(
      RegExp(r'[^a-zA-Z0-9._-]'),
      '_',
    );
    final workDir = Directory(p.join(updatesCacheDir.path, 'work_$safeTag'));
    final stagingDir = Directory(p.join(workDir.path, 'staged'));
    final rollbackDir = Directory(p.join(workDir.path, 'rollback'));
    await workDir.create(recursive: true);

    await extractZipSafely(
      zipPath: zipPath,
      stagingDirPath: stagingDir.path,
      requiredExecutableName: allowedExecutableName,
    );

    final targetDir = p.dirname(exePath);
    final writable = await isDirectoryWritable(targetDir);
    final elevate = !writable;

    final configFile = File(p.join(workDir.path, planFileName));
    final scriptFile = File(p.join(workDir.path, applyScriptFileName));
    final resultFile = File(p.join(updatesCacheDir.path, lastResultFileName));
    final logFile = File(p.join(updatesCacheDir.path, 'update_$safeTag.log'));

    final planPayload = <String, Object>{
      'pid': pid,
      'sourceDir': p.normalize(p.absolute(stagingDir.path)),
      'targetDir': p.normalize(p.absolute(targetDir)),
      'exeName': exeName,
      'rollbackDir': p.normalize(p.absolute(rollbackDir.path)),
      'resultFile': p.normalize(p.absolute(resultFile.path)),
      'logFile': p.normalize(p.absolute(logFile.path)),
      'cleanupDir': p.normalize(p.absolute(workDir.path)),
      'cleanupZipPath': p.normalize(p.absolute(zipPath)),
      'targetVersion': targetVersion.displayTag,
    };
    await configFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(planPayload),
      flush: true,
    );

    // Prepend UTF-8 BOM so Windows PowerShell 5.1 parses UTF-8 literals cleanly.
    final scriptBytes = <int>[
      0xEF,
      0xBB,
      0xBF,
      ...utf8.encode(buildApplyUpdateScript()),
    ];
    await scriptFile.writeAsBytes(scriptBytes, flush: true);

    final launchResult = await bridge.launchWindowsUpdater(
      scriptPath: scriptFile.path,
      configPath: configFile.path,
      elevate: elevate,
    );
    if (launchResult.outcome != AppUpdateInstallOutcome.launched) {
      return launchResult;
    }

    if (onBeforeExit != null) {
      await onBeforeExit();
    }
    await bridge.requestAppExit();
    return launchResult;
  }

  /// Reads and deletes [lastResultFileName] produced by the previous update run.
  Future<WindowsUpdateLastResult?> consumeLastUpdateResult(
    Directory updatesCacheDir,
  ) async {
    final file = File(p.join(updatesCacheDir.path, lastResultFileName));
    if (!file.existsSync()) return null;
    try {
      final raw = file.readAsStringSync();
      file.deleteSync();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      final status = (map['status'] ?? '').toString().trim();
      if (status.isEmpty) return null;
      return WindowsUpdateLastResult(
        status: status,
        targetVersion: map['targetVersion']?.toString(),
        errorMessage: map['error']?.toString(),
        timestamp: DateTime.tryParse(map['timestamp']?.toString() ?? ''),
      );
    } catch (_) {
      try {
        await file.delete();
      } catch (_) {}
      return null;
    }
  }

  /// Removes downloaded installers and temporary staging folders belonging to
  /// versions equal to or older than [currentVersion].
  Future<void> cleanupObsoleteUpdateFiles(
    Directory updatesCacheDir,
    AppVersion currentVersion,
  ) async {
    if (!updatesCacheDir.existsSync()) return;
    final entities = updatesCacheDir.listSync(followLinks: false);
    for (final entity in entities) {
      final name = p.basename(entity.path);
      if (name == lastResultFileName) continue;
      if (entity is File && name.toLowerCase().endsWith('.part')) {
        try {
          entity.deleteSync();
        } catch (_) {}
        continue;
      }

      final match = RegExp(r'(v?\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)')
          .firstMatch(name);
      if (match == null) continue;
      final itemVersion = AppVersion.tryParse(match.group(1)!);
      if (itemVersion != null && !itemVersion.isNewerThan(currentVersion)) {
        try {
          entity.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// Generates the self-contained PowerShell updater script with process wait,
  /// portable-directory preservation, backup, retry copy, verification, and
  /// automatic rollback on failure.
  static String buildApplyUpdateScript() {
    return r'''param(
  [Parameter(Mandatory = $true)]
  [string]$ConfigPath
)

$ErrorActionPreference = 'Stop'

function Write-UpdateLog {
  param([string]$Message, [string]$LogFile)
  if ([string]::IsNullOrWhiteSpace($LogFile)) { return }
  $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
  try {
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
  } catch {}
}

function Write-ResultJson {
  param(
    [string]$ResultFile,
    [string]$Status,
    [string]$TargetVersion,
    [string]$ErrorText
  )
  if ([string]::IsNullOrWhiteSpace($ResultFile)) { return }
  $payload = @{
    status = $Status
    targetVersion = $TargetVersion
    error = $ErrorText
    timestamp = (Get-Date).ToUniversalTime().ToString('o')
  } | ConvertTo-Json -Compress
  Set-Content -LiteralPath $ResultFile -Value $payload -Encoding UTF8
}

function Copy-WithRetry {
  param([string]$SourceFile, [string]$DestFile)
  $parent = Split-Path -Parent $DestFile
  if (-not (Test-Path -LiteralPath $parent)) {
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
  }
  for ($attempt = 1; $attempt -le 12; $attempt++) {
    try {
      Copy-Item -LiteralPath $SourceFile -Destination $DestFile -Force
      return
    } catch {
      if ($attempt -eq 12) { throw }
      Start-Sleep -Milliseconds 300
    }
  }
}

$plan = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$logFile = $plan.logFile
$targetDir = $plan.targetDir
$sourceDir = $plan.sourceDir
$rollbackDir = $plan.rollbackDir
$exePath = Join-Path $targetDir $plan.exeName
$stagedExePath = Join-Path $sourceDir $plan.exeName

Write-UpdateLog "Starting update to $($plan.targetVersion) (PID=$($plan.pid))" $logFile

try {
  # Wait up to 30 seconds for old PureRead process to exit cleanly.
  $deadline = (Get-Date).AddSeconds(30)
  while ((Get-Date) -lt $deadline) {
    $proc = Get-Process -Id ([int]$plan.pid) -ErrorAction SilentlyContinue
    if ($null -eq $proc) { break }
    Start-Sleep -Milliseconds 250
  }
  Start-Sleep -Milliseconds 400

  if (-not (Test-Path -LiteralPath $stagedExePath)) {
    throw "Missing staged executable: $stagedExePath"
  }

  if (Test-Path -LiteralPath $rollbackDir) {
    Remove-Item -LiteralPath $rollbackDir -Recurse -Force -ErrorAction SilentlyContinue
  }
  New-Item -ItemType Directory -Path $rollbackDir -Force | Out-Null

  # Backup targetDir\data and overlapping target files into rollbackDir (never touch portable/ or .portable).
  $targetDataDir = Join-Path $targetDir 'data'
  if (Test-Path -LiteralPath $targetDataDir) {
    Copy-Item -LiteralPath $targetDataDir -Destination (Join-Path $rollbackDir 'data') -Recurse -Force
  }

  $sourceFiles = Get-ChildItem -LiteralPath $sourceDir -Recurse -File
  foreach ($sf in $sourceFiles) {
    $rel = $sf.FullName.Substring($sourceDir.Length).TrimStart('\', '/')
    $top = ($rel -split '[\\/]', 2)[0].ToLowerInvariant()
    if ($top -eq '.portable' -or $top -eq 'portable' -or $top -eq 'data') {
      continue
    }
    $existingTarget = Join-Path $targetDir $rel
    if (Test-Path -LiteralPath $existingTarget) {
      Copy-WithRetry -SourceFile $existingTarget -DestFile (Join-Path $rollbackDir $rel)
    }
  }

  # Replace data directory cleanly if present in staged bundle.
  $stagedDataDir = Join-Path $sourceDir 'data'
  if (Test-Path -LiteralPath $stagedDataDir) {
    if (Test-Path -LiteralPath $targetDataDir) {
      Remove-Item -LiteralPath $targetDataDir -Recurse -Force
    }
    Copy-Item -LiteralPath $stagedDataDir -Destination $targetDataDir -Recurse -Force
  }

  foreach ($sf in $sourceFiles) {
    $rel = $sf.FullName.Substring($sourceDir.Length).TrimStart('\', '/')
    $top = ($rel -split '[\\/]', 2)[0].ToLowerInvariant()
    if ($top -eq '.portable' -or $top -eq 'portable' -or $top -eq 'data') {
      continue
    }
    Copy-WithRetry -SourceFile $sf.FullName -DestFile (Join-Path $targetDir $rel)
  }

  $expectedLen = (Get-Item -LiteralPath $stagedExePath).Length
  $actualLen = (Get-Item -LiteralPath $exePath).Length
  if ($actualLen -ne $expectedLen) {
    throw "Executable verification failed ($actualLen != $expectedLen)"
  }

  Write-ResultJson -ResultFile $plan.resultFile -Status 'succeeded' -TargetVersion $plan.targetVersion -ErrorText ''
  Write-UpdateLog "Update succeeded; relaunching $exePath" $logFile

  Start-Process -FilePath $exePath -WorkingDirectory $targetDir | Out-Null

  try {
    if (Test-Path -LiteralPath $plan.cleanupZipPath) {
      Remove-Item -LiteralPath $plan.cleanupZipPath -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $plan.cleanupDir) {
      Remove-Item -LiteralPath $plan.cleanupDir -Recurse -Force -ErrorAction SilentlyContinue
    }
  } catch {}
  exit 0
} catch {
  $errMsg = $_.Exception.Message
  Write-UpdateLog "Update failed: $errMsg; rolling back..." $logFile
  try {
    if (Test-Path -LiteralPath $rollbackDir) {
      $rbData = Join-Path $rollbackDir 'data'
      $targetData = Join-Path $targetDir 'data'
      if (Test-Path -LiteralPath $rbData) {
        if (Test-Path -LiteralPath $targetData) {
          Remove-Item -LiteralPath $targetData -Recurse -Force -ErrorAction SilentlyContinue
        }
        Copy-Item -LiteralPath $rbData -Destination $targetData -Recurse -Force
      }
      $rbFiles = Get-ChildItem -LiteralPath $rollbackDir -Recurse -File
      foreach ($rf in $rbFiles) {
        $rel = $rf.FullName.Substring($rollbackDir.Length).TrimStart('\', '/')
        if ($rel.ToLowerInvariant().StartsWith('data\') -or $rel.ToLowerInvariant().StartsWith('data/')) {
          continue
        }
        Copy-WithRetry -SourceFile $rf.FullName -DestFile (Join-Path $targetDir $rel)
      }
    }
  } catch {}

  Write-ResultJson -ResultFile $plan.resultFile -Status 'rolled_back' -TargetVersion $plan.targetVersion -ErrorText $errMsg
  try {
    if (Test-Path -LiteralPath $exePath) {
      Start-Process -FilePath $exePath -WorkingDirectory $targetDir | Out-Null
    }
  } catch {}
  exit 1
}
''';
  }
}

const int _maxEntryCount = 20000;
const int _maxEntryBytes = 256 * 1024 * 1024;
const int _maxTotalBytes = 1024 * 1024 * 1024;

Future<void> _extractZipSafelySync({
  required String zipPath,
  required String stagingDirPath,
  required String requiredExecutableName,
}) async {
  final canonicalRoot = p.canonicalize(stagingDirPath);
  final input = InputFileStream(zipPath);
  final decoder = ZipDecoder();
  Archive? archive;
  var stagingPrepared = false;
  var extractionSucceeded = false;

  try {
    archive = decoder.decodeStream(input, verify: true, throwOnError: true);

    // Pass 1: validate the entire archive directory before creating or writing
    // anything inside stagingDirPath.
    if (decoder.directory.fileHeaders.length > _maxEntryCount ||
        archive.length > _maxEntryCount) {
      throw FileAccessFailure(
        message: '更新包条目数超过上限 $_maxEntryCount',
        filePath: zipPath,
      );
    }

    final plannedEntries = <_ValidatedZipEntry>[];
    var totalDeclaredBytes = 0;
    for (final entry in archive) {
      if (entry.isSymbolicLink || entry.isHardLink) {
        throw FileAccessFailure(
          message: '更新包禁止包含符号链接或硬链接条目：${entry.name}',
          filePath: entry.name,
        );
      }

      if (!entry.isDirectory) {
        if (entry.size < 0 || entry.size > _maxEntryBytes) {
          throw FileAccessFailure(
            message: '更新包内单个文件超过上限：${entry.name}',
            filePath: entry.name,
          );
        }
        if (entry.size > _maxTotalBytes - totalDeclaredBytes) {
          throw FileAccessFailure(message: '更新包解压总大小超过上限', filePath: zipPath);
        }
        totalDeclaredBytes += entry.size;
      }

      final segments = WindowsUpdateInstaller.validateArchiveEntrySegments(
        entry.name,
      );
      if (segments.isEmpty) continue;

      final destPath = p.normalize(
        p.absolute(p.joinAll(<String>[canonicalRoot, ...segments])),
      );
      if (!p.isWithin(canonicalRoot, destPath)) {
        throw FileAccessFailure(
          message: '更新包路径越界被拒绝：${entry.name}',
          filePath: entry.name,
        );
      }

      plannedEntries.add(_ValidatedZipEntry(entry: entry, destPath: destPath));
    }

    // Pass 2: create clean staging directory and extract verified entries
    // while enforcing actual decompressed byte budgets mid-stream.
    final stagingDir = Directory(canonicalRoot);
    if (stagingDir.existsSync()) {
      stagingDir.deleteSync(recursive: true);
    }
    stagingDir.createSync(recursive: true);
    stagingPrepared = true;

    final totalBudget = _TotalByteBudget(_maxTotalBytes);
    for (final planned in plannedEntries) {
      final entry = planned.entry;
      final destPath = planned.destPath;

      if (entry.isDirectory) {
        Directory(destPath).createSync(recursive: true);
        continue;
      }

      File(destPath).parent.createSync(recursive: true);
      final output = OutputFileStream(destPath);
      final boundedOutput = _BoundedOutputStream(
        delegate: output,
        maxEntryBytes: _maxEntryBytes,
        totalBudget: totalBudget,
        entryName: entry.name,
        zipPath: zipPath,
      );
      try {
        entry.writeContent(boundedOutput);
      } finally {
        await boundedOutput.close();
      }
    }

    final exeFile = File(p.join(canonicalRoot, requiredExecutableName));
    if (!exeFile.existsSync() || exeFile.lengthSync() <= 0) {
      throw FileAccessFailure(
        message: '更新包缺少有效主程序文件 $requiredExecutableName',
        filePath: zipPath,
      );
    }

    extractionSucceeded = true;
  } finally {
    await archive?.clear();
    await input.close();
    if (stagingPrepared && !extractionSucceeded) {
      try {
        final stagingDir = Directory(canonicalRoot);
        if (stagingDir.existsSync()) {
          stagingDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
  }
}

class _ValidatedZipEntry {
  const _ValidatedZipEntry({required this.entry, required this.destPath});

  final ArchiveFile entry;
  final String destPath;
}

class _TotalByteBudget {
  _TotalByteBudget(this.maxTotalBytes);

  final int maxTotalBytes;
  int _written = 0;

  int get remaining => maxTotalBytes - _written;

  void consume(int count) {
    _written += count;
  }
}

class _BoundedOutputStream implements OutputStream {
  _BoundedOutputStream({
    required this.delegate,
    required this.maxEntryBytes,
    required this.totalBudget,
    required this.entryName,
    required this.zipPath,
  });

  final OutputStream delegate;
  final int maxEntryBytes;
  final _TotalByteBudget totalBudget;
  final String entryName;
  final String zipPath;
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
  void reserve(int total) {}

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
          if (got <= 0) {
            return;
          }
          _consume(got);
          delegate.writeBytes(chunk, length: got);
        }
      } finally {
        stream.setPosition(held);
      }
      return;
    }

    var left = stream.length;
    if (left <= 0) {
      return;
    }
    _ensureAvailable(left);
    final held = stream.position;
    const maxChunkSize = 1 << 20;
    final chunk = Uint8List(left < maxChunkSize ? left : maxChunkSize);
    try {
      while (left > 0) {
        final toRead = left < chunk.length ? left : chunk.length;
        final got = stream.readInto(chunk, 0, toRead);
        if (got <= 0) {
          return;
        }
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
        message: '更新包内单个文件超过上限：$entryName',
        filePath: entryName,
      );
    }
    if (count > totalBudget.remaining) {
      throw FileAccessFailure(message: '更新包解压总大小超过上限', filePath: zipPath);
    }
  }

  void _consume(int count) {
    if (count <= 0) return;
    _ensureAvailable(count);
    _entryWritten += count;
    totalBudget.consume(count);
  }
}
