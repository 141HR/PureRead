import '../../domain/domain.dart';

/// Pure-Dart placeholder [TtsEngine] active until `app/providers.dart` wires
/// the platform [MethodChannelTtsEngine].
class NoopTtsEngine implements TtsEngine {
  const NoopTtsEngine();

  @override
  Future<TtsInitResult> initialize() async =>
      const TtsInitResult(available: false, error: 'TTS 引擎尚未装配');

  @override
  Future<List<TtsEngineInfo>> getEngines() async => const <TtsEngineInfo>[];

  @override
  Future<bool> setEngine(String engineId) async => false;

  @override
  Future<List<TtsVoiceInfo>> getVoices() async => const <TtsVoiceInfo>[];

  @override
  Future<bool> setVoice(String voiceId) async => false;

  @override
  Future<void> setSpeechRate(double rate) async {}

  @override
  Future<void> setPitch(double pitch) async {}

  @override
  Future<bool> speak({
    required String text,
    required String utteranceId,
    String? bookTitle,
    String? chapterTitle,
  }) async => false;

  @override
  Future<void> stop() async {}

  @override
  Future<void> pauseNotification({
    String? bookTitle,
    String? chapterTitle,
  }) async {}

  @override
  Future<void> updateMetadata({
    String? bookTitle,
    String? chapterTitle,
    required bool isPlaying,
  }) async {}

  @override
  Future<void> shutdown() async {}

  @override
  Stream<TtsEvent> get events => const Stream<TtsEvent>.empty();

  @override
  Future<void> dispose() async {}
}
