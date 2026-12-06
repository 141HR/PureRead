import 'dart:io';

import 'package:flutter/services.dart';

import '../../domain/domain.dart';
import '../platform/channel_contracts.dart';

/// MethodChannel implementation of [AppUpdatePlatformBridge] over
/// [PureReadChannels.update] with graceful headless test fallbacks.
class MethodChannelAppUpdateBridge implements AppUpdatePlatformBridge {
  static const String channelName = PureReadChannels.update;

  MethodChannelAppUpdateBridge({MethodChannel? methodChannel})
    : _methodChannel = methodChannel ?? const MethodChannel(channelName);

  final MethodChannel _methodChannel;

  @override
  Future<AppRuntimeInfo> getRuntimeInfo() async {
    try {
      final raw = await _methodChannel.invokeMapMethod<String, dynamic>(
        AppUpdateChannelMethods.getRuntimeInfo,
      );
      if (raw == null) {
        return _defaultFallbackRuntimeInfo();
      }
      final rawVersion =
          raw['rawVersion']?.toString() ??
          raw['versionName']?.toString() ??
          kFallbackAppVersion;
      final parsedVersion =
          AppVersion.tryParse(rawVersion) ??
          AppVersion.parse(kFallbackAppVersion);
      final platformWire = raw['platform']?.toString().trim().toLowerCase();
      final platform = switch (platformWire) {
        'android' => AppTargetPlatform.android,
        'windows' => AppTargetPlatform.windows,
        _ => _detectDartHostPlatform(),
      };
      final rawAbis = raw['supportedAbis'];
      final abis = rawAbis is List
          ? rawAbis
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList(growable: false)
          : const <String>[];
      final rawCode = raw['versionCode'];
      final versionCode = rawCode is int
          ? rawCode
          : int.tryParse(rawCode?.toString() ?? '');
      final rawPid = raw['pid'];
      final pidValue = rawPid is int
          ? rawPid
          : int.tryParse(rawPid?.toString() ?? '');
      final canInstall = raw['canRequestPackageInstalls'] is bool
          ? raw['canRequestPackageInstalls'] as bool
          : true;

      return AppRuntimeInfo(
        version: parsedVersion,
        rawVersion: rawVersion,
        versionCode: versionCode,
        platform: platform,
        supportedAbis: abis,
        executablePath: raw['executablePath']?.toString(),
        pid: pidValue,
        canRequestPackageInstalls: canInstall,
      );
    } on MissingPluginException {
      return _defaultFallbackRuntimeInfo();
    } on PlatformException {
      return _defaultFallbackRuntimeInfo();
    }
  }

  @override
  Future<bool> openExternalUrl(String url) async {
    try {
      final opened = await _methodChannel.invokeMethod<bool>(
        AppUpdateChannelMethods.openExternalUrl,
        <String, Object>{'url': url},
      );
      return opened ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<AppUpdateInstallResult> installAndroidApk(String apkPath) async {
    try {
      final raw = await _methodChannel.invokeMapMethod<String, dynamic>(
        AppUpdateChannelMethods.installAndroidApk,
        <String, Object>{'apkPath': apkPath},
      );
      return _parseInstallResult(raw);
    } on MissingPluginException {
      return const AppUpdateInstallResult(
        outcome: AppUpdateInstallOutcome.unsupported,
        message: '当前运行环境不支持 Android 应用内安装',
      );
    } on PlatformException catch (error) {
      return AppUpdateInstallResult(
        outcome: AppUpdateInstallOutcome.failed,
        message: error.message ?? error.code,
      );
    }
  }

  @override
  Future<bool> openUnknownSourcesSettings() async {
    try {
      final opened = await _methodChannel.invokeMethod<bool>(
        AppUpdateChannelMethods.openUnknownSourcesSettings,
      );
      return opened ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<AppUpdateInstallResult> launchWindowsUpdater({
    required String scriptPath,
    required String configPath,
    bool elevate = false,
  }) async {
    try {
      final raw = await _methodChannel.invokeMapMethod<String, dynamic>(
        AppUpdateChannelMethods.launchWindowsUpdater,
        <String, Object>{
          'scriptPath': scriptPath,
          'configPath': configPath,
          'elevate': elevate,
        },
      );
      return _parseInstallResult(raw);
    } on MissingPluginException {
      return const AppUpdateInstallResult(
        outcome: AppUpdateInstallOutcome.unsupported,
        message: '当前运行环境不支持 Windows 自动更新脚本启动',
      );
    } on PlatformException catch (error) {
      return AppUpdateInstallResult(
        outcome: AppUpdateInstallOutcome.failed,
        message: error.message ?? error.code,
      );
    }
  }

  @override
  Future<bool> revealFileInExplorer(String filePath) async {
    try {
      final opened = await _methodChannel.invokeMethod<bool>(
        AppUpdateChannelMethods.revealFileInExplorer,
        <String, Object>{'filePath': filePath},
      );
      return opened ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> requestAppExit() async {
    try {
      await _methodChannel.invokeMethod<void>(
        AppUpdateChannelMethods.requestAppExit,
      );
    } on MissingPluginException {
      // Safe no-op in headless tests.
    }
  }

  static AppUpdateInstallResult _parseInstallResult(Map<String, dynamic>? raw) {
    if (raw == null) {
      return const AppUpdateInstallResult(
        outcome: AppUpdateInstallOutcome.failed,
        message: '原生安装通道未返回结果',
      );
    }
    final outcomeWire = raw['outcome']?.toString();
    final message = raw['message']?.toString();
    final outcome = switch (outcomeWire) {
      'launched' => AppUpdateInstallOutcome.launched,
      'permissionRequired' => AppUpdateInstallOutcome.permissionRequired,
      'elevationDeclined' => AppUpdateInstallOutcome.elevationDeclined,
      'unsupported' => AppUpdateInstallOutcome.unsupported,
      _ => AppUpdateInstallOutcome.failed,
    };
    return AppUpdateInstallResult(outcome: outcome, message: message);
  }

  static AppRuntimeInfo _defaultFallbackRuntimeInfo() {
    final platform = _detectDartHostPlatform();
    return AppRuntimeInfo(
      version: AppVersion.parse(kFallbackAppVersion),
      rawVersion: kFallbackAppVersion,
      platform: platform,
      supportedAbis: platform == AppTargetPlatform.windows
          ? const <String>['x64']
          : const <String>[],
    );
  }

  static AppTargetPlatform _detectDartHostPlatform() {
    if (Platform.isAndroid) return AppTargetPlatform.android;
    if (Platform.isWindows) return AppTargetPlatform.windows;
    return AppTargetPlatform.unsupported;
  }
}
