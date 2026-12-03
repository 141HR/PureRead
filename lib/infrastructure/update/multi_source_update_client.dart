import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' as dio_pkg;

import '../../domain/domain.dart';
import 'streaming_sha256.dart';

/// Descriptor for a release manifest JSON endpoint.
typedef ManifestSourceEndpoint = ({String label, String url});

/// Multi-source update repository supporting mainland-China Gitee mirror,
/// jsDelivr multi-CDN, GitHub API fallback, custom proxies, failover downloads,
/// and mandatory background SHA-256 verification.
class MultiSourceUpdateClient implements AppUpdateRepository {
  static const List<ManifestSourceEndpoint> defaultManifestSources =
      <ManifestSourceEndpoint>[
        (
          label: 'Gitee 国内清单',
          url:
              'https://gitee.com/$kGiteeOwner/$kGiteeRepo/raw/update-channel/latest.json',
        ),
        (
          label: 'Gitee Releases API',
          url:
              'https://gitee.com/api/v5/repos/$kGiteeOwner/$kGiteeRepo/releases/latest',
        ),
        (
          label: 'jsDelivr Fastly CDN',
          url:
              'https://fastly.jsdelivr.net/gh/$kGithubOwner/$kGithubRepo@update-channel/latest.json',
        ),
        (
          label: 'jsDelivr CDN',
          url:
              'https://cdn.jsdelivr.net/gh/$kGithubOwner/$kGithubRepo@update-channel/latest.json',
        ),
        (
          label: 'jsDelivr GCore CDN',
          url:
              'https://gcore.jsdelivr.net/gh/$kGithubOwner/$kGithubRepo@update-channel/latest.json',
        ),
        (
          label: 'GitHub 官方 API',
          url:
              'https://api.github.com/repos/$kGithubOwner/$kGithubRepo/releases/latest',
        ),
      ];

  static const ManifestSourceEndpoint defaultOfficialManifestSource = (
    label: 'GitHub 官方 API',
    url: 'https://api.github.com/repos/$kGithubOwner/$kGithubRepo/releases/latest',
  );

  static const List<String> defaultFallbackProxies = <String>[
    'https://gh-proxy.com/',
    'https://ghfast.top/',
  ];

  MultiSourceUpdateClient({
    dio_pkg.Dio? dio,
    List<ManifestSourceEndpoint>? manifestSources,
    ManifestSourceEndpoint? officialManifestSource,
    List<String>? defaultDownloadProxies,
    this.rawGithubManifestUrl =
        'https://raw.githubusercontent.com/$kGithubOwner/$kGithubRepo/update-channel/latest.json',
    this.metadataTimeout = const Duration(seconds: 7),
    this.downloadReceiveTimeout = const Duration(minutes: 5),
    this.allowLoopbackHttp = false,
  }) : _dio =
           dio ??
           dio_pkg.Dio(
             dio_pkg.BaseOptions(
               connectTimeout: metadataTimeout,
               receiveTimeout: metadataTimeout,
               sendTimeout: metadataTimeout,
               followRedirects: true,
               maxRedirects: 5,
             ),
           ),
       _ownsDio = dio == null,
       _manifestSources = manifestSources ?? defaultManifestSources,
       _officialManifestSource =
           officialManifestSource ?? defaultOfficialManifestSource,
       _defaultDownloadProxies =
           defaultDownloadProxies ?? defaultFallbackProxies;

  final dio_pkg.Dio _dio;
  final bool _ownsDio;
  final List<ManifestSourceEndpoint> _manifestSources;
  final ManifestSourceEndpoint _officialManifestSource;
  final List<String> _defaultDownloadProxies;
  final String rawGithubManifestUrl;
  final Duration metadataTimeout;
  final Duration downloadReceiveTimeout;
  final bool allowLoopbackHttp;

  /// Closes the owned internal Dio client when managed by a DI container.
  void close() {
    if (_ownsDio) {
      _dio.close(force: true);
    }
  }

  @override
  Future<AppUpdateRelease> fetchLatestRelease({
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final endpoints = _buildManifestEndpointQueue(mirrorSettings);
    if (endpoints.isEmpty) {
      throw const NetworkFailure(message: '没有可用的更新清单源，请检查自定义镜像地址。');
    }

    final failureNotes = <String>[];
    var sawRateLimit = false;
    final firstFailedUrl = endpoints.first.url;

    for (final endpoint in endpoints) {
      cancelToken?.throwIfCancelled();
      final dioCancel = dio_pkg.CancelToken();
      void onCancelled() {
        if (!dioCancel.isCancelled) {
          dioCancel.cancel('Cancelled by user');
        }
      }

      cancelToken?.addListener(onCancelled);
      try {
        final response = await _dio.get<String>(
          endpoint.url,
          cancelToken: dioCancel,
          options: dio_pkg.Options(
            responseType: dio_pkg.ResponseType.plain,
            sendTimeout: metadataTimeout,
            receiveTimeout: metadataTimeout,
            headers: _metadataHeadersForUrl(endpoint.url),
            validateStatus: (status) => status != null && status < 500,
          ),
        );

        final statusCode = response.statusCode ?? 0;
        if (statusCode == 403 || statusCode == 429) {
          sawRateLimit = true;
          failureNotes.add('${endpoint.label}: HTTP $statusCode (请求频率受限)');
          continue;
        }
        if (statusCode != 200) {
          failureNotes.add('${endpoint.label}: HTTP $statusCode');
          continue;
        }

        final contentType =
            response.headers.value('content-type')?.toLowerCase() ?? '';
        if (contentType.contains('text/html')) {
          failureNotes.add('${endpoint.label}: 返回了网页而非版本清单');
          continue;
        }

        final rawBody = response.data?.trim() ?? '';
        if (rawBody.isEmpty) {
          failureNotes.add('${endpoint.label}: 响应为空');
          continue;
        }

        final decoded = jsonDecode(rawBody);
        if (decoded is! Map) {
          failureNotes.add('${endpoint.label}: 清单 JSON 结构无效');
          continue;
        }
        final map = Map<String, dynamic>.from(decoded);
        final parsed = _parseReleaseMap(
          map,
          sourceLabel: endpoint.label,
          sourceUrl: endpoint.url,
        );
        if (parsed == null) {
          failureNotes.add('${endpoint.label}: 无可用正式版本（跳过预发布或草稿）');
          continue;
        }
        return parsed;
      } on dio_pkg.DioException catch (error) {
        if (cancelToken?.isCancelled ?? false) {
          throw const CancelledFailure();
        }
        if (error.type == dio_pkg.DioExceptionType.cancel) {
          throw const CancelledFailure();
        }
        final code = error.response?.statusCode;
        if (code == 403 || code == 429) {
          sawRateLimit = true;
        }
        failureNotes.add(
          '${endpoint.label}: ${_describeDioError(error)}',
        );
      } on FormatException catch (error) {
        failureNotes.add('${endpoint.label}: JSON 解析失败 (${error.message})');
      } finally {
        cancelToken?.removeListener(onCancelled);
      }
    }

    final summary = failureNotes.take(3).join('；');
    final rateHint = sawRateLimit ? '（部分源触发访问频控，可切换线路或稍后再试）' : '';
    throw NetworkFailure(
      message: '检查更新失败$rateHint：$summary',
      url: firstFailedUrl,
    );
  }

  @override
  Future<Map<String, String>> fetchSha256Checksums(
    AppUpdateAsset checksumAsset, {
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    List<String> downloadProxies = const <String>[],
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final candidates = buildCandidateDownloadUrls(
      asset: checksumAsset,
      mirrorSettings: mirrorSettings,
      dynamicProxies: downloadProxies,
      fallbackProxies: _defaultDownloadProxies,
      allowLoopbackHttp: allowLoopbackHttp,
    );
    if (candidates.isEmpty) {
      throw NetworkFailure(
        message: '缺少有效的 SHA256SUMS.txt 下载地址',
        url: checksumAsset.downloadUrl,
      );
    }

    final failures = <String>[];
    for (final candidate in candidates) {
      cancelToken?.throwIfCancelled();
      final dioCancel = dio_pkg.CancelToken();
      void onCancelled() {
        if (!dioCancel.isCancelled) {
          dioCancel.cancel('Cancelled by user');
        }
      }

      cancelToken?.addListener(onCancelled);
      try {
        final response = await _dio.get<String>(
          candidate.url,
          cancelToken: dioCancel,
          options: dio_pkg.Options(
            responseType: dio_pkg.ResponseType.plain,
            sendTimeout: metadataTimeout,
            receiveTimeout: metadataTimeout,
            headers: const <String, String>{
              'User-Agent': 'PureRead-Updater/1.0',
            },
            validateStatus: (status) => status != null && status < 500,
          ),
        );
        if (response.statusCode != 200) {
          failures.add('${candidate.sourceLabel}: HTTP ${response.statusCode}');
          continue;
        }
        final contentType =
            response.headers.value('content-type')?.toLowerCase() ?? '';
        if (contentType.contains('text/html')) {
          failures.add('${candidate.sourceLabel}: 返回了网页而非校验清单');
          continue;
        }
        final parsed = parseSha256Sums(response.data ?? '');
        if (parsed.isEmpty) {
          failures.add('${candidate.sourceLabel}: 校验清单为空或格式无效');
          continue;
        }
        return parsed;
      } on dio_pkg.DioException catch (error) {
        if ((cancelToken?.isCancelled ?? false) ||
            error.type == dio_pkg.DioExceptionType.cancel) {
          throw const CancelledFailure();
        }
        failures.add('${candidate.sourceLabel}: ${_describeDioError(error)}');
      } finally {
        cancelToken?.removeListener(onCancelled);
      }
    }

    throw NetworkFailure(
      message: '无法获取 SHA256SUMS.txt 校验文件：${failures.take(3).join('；')}',
      url: candidates.first.url,
    );
  }

  @override
  Future<({String filePath, String verifiedSha256, String sourceLabel})>
  downloadAndVerifyAsset({
    required AppUpdateAsset asset,
    required String targetFilePath,
    required String expectedSha256,
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    List<String> downloadProxies = const <String>[],
    void Function(AppUpdateDownloadProgress progress)? onProgress,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    if (!isValidSha256Hex(expectedSha256)) {
      throw FileAccessFailure(
        message: '缺少有效的 SHA-256 校验摘要，出于安全考虑已阻断下载安装',
        filePath: targetFilePath,
      );
    }

    final normalizedExpected = expectedSha256.trim().toLowerCase();
    final targetFile = File(targetFilePath);
    await targetFile.parent.create(recursive: true);

    if (await targetFile.exists()) {
      try {
        final existingHex = await computeFileSha256Hex(targetFilePath);
        if (existingHex.toLowerCase() == normalizedExpected) {
          return (
            filePath: targetFilePath,
            verifiedSha256: normalizedExpected,
            sourceLabel: '本地已校验缓存',
          );
        }
        await targetFile.delete();
      } catch (_) {
        await _safeDeleteFile(targetFile);
      }
    }

    final candidates = buildCandidateDownloadUrls(
      asset: asset,
      mirrorSettings: mirrorSettings,
      dynamicProxies: downloadProxies,
      fallbackProxies: _defaultDownloadProxies,
      allowLoopbackHttp: allowLoopbackHttp,
    );
    if (candidates.isEmpty) {
      throw NetworkFailure(
        message: '没有符合安全策略的 HTTPS 下载线路',
        url: asset.downloadUrl,
      );
    }

    final partPath = '$targetFilePath.part';
    final partFile = File(partPath);
    final failures = <String>[];
    var sawIntegrityMismatch = false;

    for (final candidate in candidates) {
      cancelToken?.throwIfCancelled();
      await _safeDeleteFile(partFile);

      final dioCancel = dio_pkg.CancelToken();
      void onCancelled() {
        if (!dioCancel.isCancelled) {
          dioCancel.cancel('Cancelled by user');
        }
      }

      cancelToken?.addListener(onCancelled);
      try {
        final response = await _dio.download(
          candidate.url,
          partPath,
          cancelToken: dioCancel,
          deleteOnError: true,
          onReceiveProgress: (received, total) {
            final effectiveTotal = total > 0 ? total : asset.sizeBytes;
            onProgress?.call(
              AppUpdateDownloadProgress(
                receivedBytes: received,
                totalBytes: effectiveTotal,
                sourceLabel: candidate.sourceLabel,
                url: candidate.url,
              ),
            );
          },
          options: dio_pkg.Options(
            receiveTimeout: downloadReceiveTimeout,
            headers: const <String, String>{
              'User-Agent': 'PureRead-Updater/1.0',
            },
          ),
        );

        final contentType =
            response.headers.value('content-type')?.toLowerCase() ?? '';
        if (contentType.contains('text/html')) {
          await _safeDeleteFile(partFile);
          failures.add('${candidate.sourceLabel}: 返回了网页而非安装包');
          continue;
        }

        if (!await partFile.exists() || await partFile.length() <= 0) {
          await _safeDeleteFile(partFile);
          failures.add('${candidate.sourceLabel}: 下载文件为空');
          continue;
        }

        final actualHex = (await computeFileSha256Hex(partPath)).toLowerCase();
        if (actualHex != normalizedExpected) {
          sawIntegrityMismatch = true;
          await _safeDeleteFile(partFile);
          failures.add('${candidate.sourceLabel}: SHA-256 校验不一致');
          continue;
        }

        await _safeDeleteFile(targetFile);
        await partFile.rename(targetFilePath);
        return (
          filePath: targetFilePath,
          verifiedSha256: actualHex,
          sourceLabel: candidate.sourceLabel,
        );
      } on dio_pkg.DioException catch (error) {
        await _safeDeleteFile(partFile);
        if ((cancelToken?.isCancelled ?? false) ||
            error.type == dio_pkg.DioExceptionType.cancel) {
          throw const CancelledFailure();
        }
        failures.add('${candidate.sourceLabel}: ${_describeDioError(error)}');
      } catch (error) {
        await _safeDeleteFile(partFile);
        if (error is CancelledFailure) rethrow;
        failures.add('${candidate.sourceLabel}: $error');
      } finally {
        cancelToken?.removeListener(onCancelled);
      }
    }

    final summary = failures.take(3).join('；');
    if (sawIntegrityMismatch) {
      throw FileAccessFailure(
        message: '安装包 SHA-256 安全校验未通过，已删除异常文件（$summary）',
        filePath: targetFilePath,
      );
    }
    throw NetworkFailure(
      message: '下载更新包失败（已尝试 ${candidates.length} 条线路）：$summary',
      url: candidates.first.url,
    );
  }

  List<ManifestSourceEndpoint> _buildManifestEndpointQueue(
    UpdateMirrorSettings settings,
  ) {
    final endpoints = <ManifestSourceEndpoint>[];
    final seenUrls = <String>{};

    void addEndpoint(String label, String? rawUrl) {
      if (rawUrl == null) return;
      final normalized = normalizeUpdateEndpointUrl(
        rawUrl,
        allowLoopbackHttp: allowLoopbackHttp,
      );
      if (normalized == null || !seenUrls.add(normalized)) return;
      endpoints.add((label: label, url: normalized));
    }

    if (settings.mode == UpdateMirrorMode.officialOnly) {
      addEndpoint(_officialManifestSource.label, _officialManifestSource.url);
      return endpoints;
    }

    final customNormalized = normalizeUpdateEndpointUrl(
      settings.customMirrorUrl,
      allowLoopbackHttp: allowLoopbackHttp,
    );
    if (customNormalized != null) {
      final host = Uri.parse(customNormalized).host;
      if (isManifestJsonEndpoint(customNormalized)) {
        addEndpoint('自定义清单 ($host)', customNormalized);
      } else {
        final proxiedRaw = buildProxiedUrl(
          customNormalized,
          rawGithubManifestUrl,
          allowLoopbackHttp: allowLoopbackHttp,
        );
        addEndpoint('自定义代理 ($host)', proxiedRaw);
      }
    }

    for (final source in _manifestSources) {
      addEndpoint(source.label, source.url);
    }
    return endpoints;
  }

  Map<String, String> _metadataHeadersForUrl(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host == 'api.github.com') {
      return const <String, String>{
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'User-Agent': 'PureRead-Updater/1.0',
      };
    }
    return const <String, String>{
      'Accept': 'application/json, text/plain, */*',
      'User-Agent': 'PureRead-Updater/1.0',
    };
  }

  AppUpdateRelease? _parseReleaseMap(
    Map<String, dynamic> map, {
    required String sourceLabel,
    required String sourceUrl,
  }) {
    final isDraft = map['draft'] == true;
    final isPrerelease = map['prerelease'] == true;
    if (isDraft || isPrerelease) {
      return null;
    }

    final tagName = (map['tagName'] ?? map['tag_name'] ?? '').toString().trim();
    final versionRaw = (map['version'] ?? tagName).toString().trim();
    final parsedVersion =
        AppVersion.tryParse(versionRaw) ?? AppVersion.tryParse(tagName);
    if (parsedVersion == null || parsedVersion.isPrerelease) {
      return null;
    }

    final isCustomManifest =
        map.containsKey('schemaVersion') || map.containsKey('tagName');

    final rawProxies = map['downloadProxies'];
    final dynamicProxies = <String>[];
    if (rawProxies is List) {
      for (final item in rawProxies) {
        final normalized = normalizeUpdateEndpointUrl(
          item.toString(),
          allowLoopbackHttp: allowLoopbackHttp,
        );
        if (normalized != null) {
          dynamicProxies.add(normalized);
        }
      }
    }

    final assets = <AppUpdateAsset>[];
    AppUpdateAsset? checksumAsset;
    final rawAssets = map['assets'];
    if (rawAssets is List) {
      for (final entry in rawAssets) {
        if (entry is! Map) continue;
        final assetMap = Map<String, dynamic>.from(entry);
        final parsedAsset = _parseAssetMap(assetMap);
        if (parsedAsset == null) continue;
        if (parsedAsset.name == 'SHA256SUMS.txt') {
          checksumAsset = parsedAsset;
        } else {
          assets.add(parsedAsset);
        }
      }
    }

    final resolvedTag = tagName.isNotEmpty
        ? tagName
        : parsedVersion.displayTag;
    final rawHtmlUrl = (map['htmlUrl'] ?? map['html_url'] ?? '').toString().trim();
    final host = Uri.tryParse(sourceUrl)?.host.toLowerCase() ?? '';
    final fallbackHtmlUrl = host.contains('gitee')
        ? '$kGiteeReleasesPageUrl/tag/$resolvedTag'
        : '$kGithubReleasesPageUrl/tag/$resolvedTag';
    final normalizedHtmlUrl =
        normalizeUpdateEndpointUrl(
          rawHtmlUrl,
          allowLoopbackHttp: allowLoopbackHttp,
        ) ??
        fallbackHtmlUrl;

    final publishedRaw =
        (map['publishedAt'] ?? map['published_at'] ?? map['created_at'] ?? '')
            .toString()
            .trim();
    final publishedAt = publishedRaw.isNotEmpty
        ? DateTime.tryParse(publishedRaw)?.toUtc()
        : null;

    final releaseName = (map['name'] ?? '').toString().trim();

    if (isCustomManifest && assets.isEmpty) {
      return null;
    }

    return AppUpdateRelease(
      tagName: resolvedTag,
      version: parsedVersion,
      name: releaseName.isNotEmpty ? releaseName : 'PureRead $resolvedTag',
      body: (map['body'] ?? '').toString(),
      htmlUrl: normalizedHtmlUrl,
      publishedAt: publishedAt,
      isPrerelease: false,
      assets: List<AppUpdateAsset>.unmodifiable(assets),
      checksumAsset: checksumAsset,
      downloadProxies: List<String>.unmodifiable(dynamicProxies),
      manifestSourceLabel: sourceLabel,
      manifestSourceUrl: sourceUrl,
    );
  }

  AppUpdateAsset? _parseAssetMap(Map<String, dynamic> map) {
    final name = (map['name'] ?? '').toString().trim();
    if (name.isEmpty) return null;

    final rawDownloadUrl =
        (map['downloadUrl'] ?? map['browser_download_url'] ?? '')
            .toString()
            .trim();
    final normalizedDownloadUrl = normalizeUpdateEndpointUrl(
      rawDownloadUrl,
      allowLoopbackHttp: allowLoopbackHttp,
    );
    if (normalizedDownloadUrl == null) return null;

    final rawSize = map['size'];
    final sizeBytes = rawSize is int
        ? rawSize
        : (int.tryParse(rawSize?.toString() ?? '') ?? 0);

    final rawSha = map['sha256']?.toString().trim();
    final validSha = isValidSha256Hex(rawSha) ? rawSha!.toLowerCase() : null;

    final rawMirrors = map['mirrorUrls'];
    final mirrorUrls = <String>[];
    if (rawMirrors is List) {
      for (final item in rawMirrors) {
        final normalized = normalizeUpdateEndpointUrl(
          item.toString(),
          allowLoopbackHttp: allowLoopbackHttp,
        );
        if (normalized != null) {
          mirrorUrls.add(normalized);
        }
      }
    }

    return AppUpdateAsset(
      name: name,
      downloadUrl: normalizedDownloadUrl,
      sizeBytes: sizeBytes,
      contentType: map['contentType']?.toString() ?? map['content_type']?.toString(),
      sha256: validSha,
      mirrorUrls: List<String>.unmodifiable(mirrorUrls),
    );
  }

  static String _describeDioError(dio_pkg.DioException error) {
    final status = error.response?.statusCode;
    if (status != null) return 'HTTP $status';
    return switch (error.type) {
      dio_pkg.DioExceptionType.connectionTimeout ||
      dio_pkg.DioExceptionType.sendTimeout ||
      dio_pkg.DioExceptionType.receiveTimeout => '连接或读取超时',
      dio_pkg.DioExceptionType.connectionError => '网络连接失败',
      dio_pkg.DioExceptionType.badCertificate => 'HTTPS 证书校验失败',
      _ => error.message ?? '请求异常',
    };
  }

  static Future<void> _safeDeleteFile(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Best-effort cleanup of temp/corrupt artifacts.
    }
  }
}
