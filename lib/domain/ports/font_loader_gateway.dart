/// Gateway abstraction for importing custom `.ttf` / `.otf` fonts and
/// ensuring previously imported fonts are loaded into the active font registry.
abstract interface class FontLoaderGateway {
  Future<({String fontFamily, String relativeFontPath})> importAndRegisterFont(
    String sourcePath,
  );

  Future<void> ensureFontLoaded(
    String fontFamily,
    String? relativeFontPath,
  );
}
