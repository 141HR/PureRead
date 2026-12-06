/// Centralized MethodChannel and EventChannel names, method identifiers, and
/// streamed event constants shared across PureRead's Dart platform adapters.
///
/// Native Win32 C++ (`windows/runner/`) and Android Kotlin
/// (`android/app/src/main/kotlin/com/pureread/pureread/`) hosts must match
/// every constant declared here; enforced by
/// `test/architecture/native_channel_contract_test.dart`.
abstract final class PureReadChannels {
  static const String platform = 'com.pureread.app/platform';
  static const String platformVolumeKeys =
      'com.pureread.app/platform/volume_keys';
  static const String tts = 'com.pureread.app/tts';
  static const String ttsEvents = 'com.pureread.app/tts/events';
  static const String update = 'com.pureread.app/update';
}

/// Method names invoked on [PureReadChannels.platform].
abstract final class PlatformChannelMethods {
  static const String pickFiles = 'pickFiles';
  static const String setKeepScreenOn = 'setKeepScreenOn';
  static const String setVolumeKeyPaging = 'setVolumeKeyPaging';
  static const String setImmersiveMode = 'setImmersiveMode';
  static const String bossKeyHide = 'bossKeyHide';
}

/// Event payloads emitted on [PureReadChannels.platformVolumeKeys].
abstract final class PlatformVolumeEvents {
  static const String up = 'up';
  static const String down = 'down';
}

/// Method names invoked on [PureReadChannels.tts].
abstract final class TtsChannelMethods {
  static const String initialize = 'initialize';
  static const String getEngines = 'getEngines';
  static const String setEngine = 'setEngine';
  static const String getVoices = 'getVoices';
  static const String setVoice = 'setVoice';
  static const String setSpeechRate = 'setSpeechRate';
  static const String setPitch = 'setPitch';
  static const String speak = 'speak';
  static const String stop = 'stop';
  static const String pauseNotification = 'pauseNotification';
  static const String updateMetadata = 'updateMetadata';
  static const String shutdown = 'shutdown';
}

/// Event `type` values emitted on [PureReadChannels.ttsEvents].
abstract final class TtsEventTypes {
  static const String start = 'start';
  static const String complete = 'complete';
  static const String error = 'error';
  static const String progress = 'progress';
  static const String mediaAction = 'mediaAction';
}

/// Method names invoked on [PureReadChannels.update].
abstract final class AppUpdateChannelMethods {
  static const String getRuntimeInfo = 'getRuntimeInfo';
  static const String openExternalUrl = 'openExternalUrl';
  static const String installAndroidApk = 'installAndroidApk';
  static const String openUnknownSourcesSettings = 'openUnknownSourcesSettings';
  static const String launchWindowsUpdater = 'launchWindowsUpdater';
  static const String revealFileInExplorer = 'revealFileInExplorer';
  static const String requestAppExit = 'requestAppExit';
}
