import '../entities/book_source.dart';

/// Summary returned when importing `.json` / `.js` sources or pasted text.
class SourceImportResult {
  final List<BookSource> sources;
  final int skippedNonTextCount;
  final int invalidCount;
  final List<String> messages;

  const SourceImportResult({
    this.sources = const <BookSource>[],
    this.skippedNonTextCount = 0,
    this.invalidCount = 0,
    this.messages = const <String>[],
  });
}

/// Gateway handling auto-detected import and serialization export for
/// Legado JSON and JS plugin book sources.
abstract interface class SourceImportExportGateway {
  Future<SourceImportResult> parseImportText(
    String rawText, {
    String? fileName,
  });

  Future<SourceImportResult> parseImportFile(String filePath);

  Future<String> exportSources(List<BookSource> sources);
}
