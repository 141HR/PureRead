import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';

import '../../application/di/reader_port_providers.dart';
import '../../application/di/repository_providers.dart';
import '../../application/di/source_port_providers.dart';
import '../../application/reader/in_book_search_service.dart';
import '../../domain/domain.dart';
import '../../engine/reader_engine/reader_engine.dart';
import '../../engine/source_engine/local_epub/local_epub.dart';
import '../../engine/source_engine/local_txt/local_txt.dart';
import '../../engine/source_engine/sanitizer/sanitizer.dart';
import '../../engine/source_engine/source_registry.dart';
import '../../infrastructure/js/qjs_sandbox_runtime.dart';
import '../../infrastructure/network/source_http_client.dart';
import '../../infrastructure/storage/chapter_cache_store.dart';
import '../../infrastructure/storage/storage.dart';
import '../runtime_adapters.dart';

// Single scoped ownership slots so shared TXT/EPUB providers are instantiated
// and disposed at most once per ProviderContainer when owned internally.
final _ownedTxtProviderSlot = Provider<LocalTxtProvider>((ref) {
  throw UnimplementedError(
    '_ownedTxtProviderSlot must be overridden by buildEngineOverrides.',
  );
});

final _ownedEpubProviderSlot = Provider<LocalEpubProvider>((ref) {
  throw UnimplementedError(
    '_ownedEpubProviderSlot must be overridden by buildEngineOverrides.',
  );
});

Future<String> _readLocalEpubChapter(
  LocalEpubProvider epubProvider,
  Book book,
  ChapterMeta chapter, {
  List<ChapterMeta>? chapters,
  bool extractImages = true,
}) async {
  final path = book.localFilePath;
  if (path == null || path.trim().isEmpty) {
    throw FileAccessFailure(
      message: '本地书籍《${book.title}》缺少本地文件路径',
      filePath: path,
    );
  }
  return epubProvider.readChapterText(
    filePath: path,
    chapter: chapter,
    chapters: chapters,
    extractImages: extractImages,
  );
}

/// Builds reader pagination, sanitizer, local TXT/EPUB, font storage,
/// online source engine, chapter cache, and in-book search [Override]s.
List<Override> buildEngineOverrides({
  required AppPathResolver pathResolver,
  LocalTxtProvider? localTxtProvider,
  LocalEpubProvider? localEpubProvider,
  FontStorageService? fontStorageService,
  SourceHttpClient? sourceHttpClient,
  ChapterCacheStore? chapterCacheStore,
  BookProviderFactory? bookProviderFactory,
  SourceImportExportService? sourceImportExportService,
}) {
  final fontStorage = fontStorageService ?? FontStorageService(pathResolver);
  final cacheStore = chapterCacheStore ?? ChapterCacheStore(pathResolver);
  final importExportService =
      sourceImportExportService ?? const SourceImportExportService();

  return <Override>[
    if (localTxtProvider != null)
      _ownedTxtProviderSlot.overrideWithValue(localTxtProvider)
    else
      _ownedTxtProviderSlot.overrideWith((ref) {
        final provider = LocalTxtProvider();
        ref.onDispose(() {
          unawaited(provider.dispose());
        });
        return provider;
      }),
    if (localEpubProvider != null)
      _ownedEpubProviderSlot.overrideWithValue(localEpubProvider)
    else
      _ownedEpubProviderSlot.overrideWith((ref) {
        final worker = EpubIsolateWorker();
        final provider = LocalEpubProvider(worker: worker);
        ref.onDispose(() {
          unawaited(() async {
            await provider.dispose();
            await worker.dispose();
          }());
        });
        return provider;
      }),
    readerPaginatorProvider.overrideWith((ref) => IncrementalTextPaginator()),
    contentSanitizerProvider.overrideWith((ref) {
      final sanitizer = ContentSanitizerImpl(
        sourceRepository: ref.watch(sourceRepositoryProvider),
      );
      ref.onDispose(sanitizer.dispose);
      return sanitizer;
    }),
    txtBookImporterProvider.overrideWith(
      (ref) => ref.watch(_ownedTxtProviderSlot).importTxtFile,
    ),
    localTxtChapterReaderProvider.overrideWith((ref) {
      final txtProvider = ref.watch(_ownedTxtProviderSlot);
      return (Book book, ChapterMeta chapter) async {
        final path = book.localFilePath;
        if (path == null || path.trim().isEmpty) {
          throw FileAccessFailure(
            message: '本地书籍《${book.title}》缺少本地文件路径',
            filePath: path,
          );
        }
        final rawEncoding = book.fileEncoding;
        final encoding = (rawEncoding != null && rawEncoding.trim().isNotEmpty)
            ? rawEncoding
            : 'utf-8';
        return txtProvider.readChapterText(
          filePath: path,
          encoding: encoding,
          chapter: chapter,
        );
      };
    }),
    epubBookImporterProvider.overrideWith((ref) {
      final epubProvider = ref.watch(_ownedEpubProviderSlot);
      return (String filePath) async {
        final imported = await epubProvider.importEpubFile(
          filePath,
          coverSaveDir: pathResolver.coversDir.path,
        );
        return (book: imported.book, chapters: imported.chapters);
      };
    }),
    localEpubChapterReaderProvider.overrideWith((ref) {
      final epubProvider = ref.watch(_ownedEpubProviderSlot);
      return (
        Book book,
        ChapterMeta chapter, {
        List<ChapterMeta>? chapters,
      }) => _readLocalEpubChapter(
        epubProvider,
        book,
        chapter,
        chapters: chapters,
      );
    }),
    localEpubImageReaderProvider.overrideWith((ref) {
      final epubProvider = ref.watch(_ownedEpubProviderSlot);
      return (Book book, String archivePath) async {
        final path = book.localFilePath;
        if (path == null || path.trim().isEmpty) {
          return null;
        }
        return epubProvider.readImageBytes(
          filePath: path,
          archivePath: archivePath,
        );
      };
    }),
    inBookSearchServiceProvider.overrideWith((ref) {
      final epubProvider = ref.watch(_ownedEpubProviderSlot);
      return InBookSearchService(
        cacheGateway: ref.watch(chapterCacheGatewayProvider),
        localTxtChapterReader: ref.watch(localTxtChapterReaderProvider),
        localEpubChapterReader: (book, chapter, {chapters}) =>
            _readLocalEpubChapter(
              epubProvider,
              book,
              chapter,
              chapters: chapters,
              extractImages: false,
            ),
        contentSanitizer: ref.watch(contentSanitizerProvider),
      );
    }),
    fontLoaderGatewayProvider.overrideWithValue(fontStorage),
    bookProviderFactoryProvider.overrideWith((ref) {
      // Only build (and own) an HTTP client when the factory actually needs
      // one, so no spare client is created and left unclosed.
      if (bookProviderFactory != null) {
        return bookProviderFactory;
      }
      final client =
          sourceHttpClient ?? SourceHttpClient(blockPrivateHosts: true);
      if (sourceHttpClient == null) {
        ref.onDispose(client.close);
      }
      return BookProviderFactory(
        httpClient: client,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
    }),
    sourceImportExportGatewayProvider.overrideWithValue(
      SourceImportExportGatewayAdapter(importExportService),
    ),
    chapterCacheGatewayProvider.overrideWithValue(cacheStore),
    bookFileStorageGatewayProvider.overrideWithValue(
      AppBookFileStorageGateway(pathResolver),
    ),
  ];
}
