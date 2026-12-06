import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/update/update.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MethodChannelAppUpdateBridge', () {
    const channel = MethodChannel(MethodChannelAppUpdateBridge.channelName);
    late MethodChannelAppUpdateBridge bridge;
    final calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      bridge = MethodChannelAppUpdateBridge();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return switch (call.method) {
              'getRuntimeInfo' => <String, Object>{
                'rawVersion': '0.6.0+6',
                'versionCode': 1006,
                'platform': 'android',
                'supportedAbis': <String>['arm64-v8a'],
                'canRequestPackageInstalls': false,
              },
              'openExternalUrl' => true,
              'openUnknownSourcesSettings' => true,
              'revealFileInExplorer' => true,
              'installAndroidApk' => <String, String>{
                'outcome': 'permissionRequired',
                'message': 'Need unknown app permission',
              },
              'launchWindowsUpdater' => <String, String>{
                'outcome': 'elevationDeclined',
                'message': 'Cancelled UAC',
              },
              _ => null,
            };
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('maps runtime metadata and native update outcomes', () async {
      final info = await bridge.getRuntimeInfo();
      expect(info.version, AppVersion.parse('0.6.0+6'));
      expect(info.platform, AppTargetPlatform.android);
      expect(info.supportedAbis, ['arm64-v8a']);
      expect(info.canRequestPackageInstalls, isFalse);

      final installRes = await bridge.installAndroidApk('/cache/updates/a.apk');
      expect(installRes.outcome, AppUpdateInstallOutcome.permissionRequired);

      final winRes = await bridge.launchWindowsUpdater(
        scriptPath: r'D:\tmp\apply.ps1',
        configPath: r'D:\tmp\plan.json',
        elevate: true,
      );
      expect(winRes.outcome, AppUpdateInstallOutcome.elevationDeclined);

      expect(await bridge.openExternalUrl('https://gitee.com'), isTrue);
      expect(await bridge.openUnknownSourcesSettings(), isTrue);
      expect(await bridge.revealFileInExplorer(r'D:\tmp\a.zip'), isTrue);
      await bridge.requestAppExit();
    });

    test('degrades gracefully when channel is unregistered', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      final info = await bridge.getRuntimeInfo();
      expect(
        info.version.canonical,
        AppVersion.parse(kFallbackAppVersion).canonical,
      );
      final res = await bridge.installAndroidApk('/a.apk');
      expect(res.outcome, AppUpdateInstallOutcome.unsupported);
      expect(await bridge.openExternalUrl('https://gitee.com'), isFalse);
    });
  });
}
