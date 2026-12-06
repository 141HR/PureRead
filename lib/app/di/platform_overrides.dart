import 'dart:async';

import 'package:flutter_riverpod/misc.dart';

import '../../application/di/reader_port_providers.dart';
import '../../domain/domain.dart';
import '../../infrastructure/platform/method_channel_platform_bridge.dart';
import '../../infrastructure/tts/tts.dart';

/// Builds native platform bridge and TTS engine Riverpod [Override]s.
List<Override> buildPlatformOverrides({
  PlatformBridge? platformBridge,
  TtsEngine? ttsEngine,
}) {
  return <Override>[
    platformBridgeProvider.overrideWith((ref) {
      if (platformBridge != null) return platformBridge;
      final bridge = MethodChannelPlatformBridge();
      ref.onDispose(() {
        unawaited(bridge.dispose());
      });
      return bridge;
    }),
    ttsEngineProvider.overrideWith((ref) {
      if (ttsEngine != null) return ttsEngine;
      final engine = MethodChannelTtsEngine();
      ref.onDispose(() {
        unawaited(engine.dispose());
      });
      return engine;
    }),
  ];
}
