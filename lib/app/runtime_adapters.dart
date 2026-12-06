import '../domain/domain.dart';
import '../engine/source_engine/source_registry.dart';

/// Adapts [SourceImportExportService] batches into domain [SourceImportResult]
/// payloads without coupling `engine/` directly to application-specific models.
class SourceImportExportGatewayAdapter implements SourceImportExportGateway {
  const SourceImportExportGatewayAdapter(this._service);

  final SourceImportExportService _service;

  @override
  Future<SourceImportResult> parseImportText(
    String rawText, {
    String? fileName,
  }) async {
    final batch = await _service.importFromText(rawText, fileName: fileName);
    return _mapBatch(batch);
  }

  @override
  Future<SourceImportResult> parseImportFile(String filePath) async {
    final batch = await _service.importFromFile(filePath);
    return _mapBatch(batch);
  }

  @override
  Future<String> exportSources(List<BookSource> sources) async =>
      _service.exportSources(sources);

  static SourceImportResult _mapBatch(SourceImportBatch batch) {
    return SourceImportResult(
      sources: batch.sources,
      skippedNonTextCount: batch.skippedNonTextCount,
      invalidCount: batch.invalidCount,
      messages: batch.messages,
    );
  }
}
