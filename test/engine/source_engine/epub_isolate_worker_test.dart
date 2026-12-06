import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pureread/domain/domain.dart';
import 'package:pureread/engine/reader_engine/inline_image_marker.dart';
import 'package:pureread/engine/source_engine/local_epub/local_epub.dart';

Uint8List _utf8Bytes(String text) => Uint8List.fromList(utf8.encode(text));

Uint8List _fakePngBytes(int width, int height) {
  final bd = ByteData(24);
  const sig = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  for (var i = 0; i < sig.length; i++) {
    bd.setUint8(i, sig[i]);
  }
  bd.setUint32(8, 13, Endian.big);
  bd.setUint8(12, 0x49);
  bd.setUint8(13, 0x48);
  bd.setUint8(14, 0x44);
  bd.setUint8(15, 0x52);
  bd.setUint32(16, width, Endian.big);
  bd.setUint32(20, height, Endian.big);
  return bd.buffer.asUint8List();
}

Uint8List _buildEpubArchiveBytes(List<ArchiveFile> files) {
  final archive = Archive();
  for (final file in files) {
    archive.addFile(file);
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _buildSampleIllustratedEpub({
  String bodyExtra = 'First story',
  int imageWidth = 640,
  int imageHeight = 480,
}) {
  final png = _fakePngBytes(imageWidth, imageHeight);
  return _buildEpubArchiveBytes(<ArchiveFile>[
    ArchiveFile.bytes(
      'META-INF/container.xml',
      _utf8Bytes('''
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
'''),
    ),
    ArchiveFile.bytes(
      'OEBPS/content.opf',
      _utf8Bytes('''
<?xml version="1.0" encoding="UTF-8"?>
<package version="3.0" xmlns="http://www.idpf.org/2007/opf">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Worker Test EPUB</dc:title>
    <dc:creator>Tester</dc:creator>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="img1" href="images/fig1.png" media-type="image/png"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>
'''),
    ),
    ArchiveFile.bytes(
      'OEBPS/nav.xhtml',
      _utf8Bytes('''
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
  <body>
    <nav epub:type="toc">
      <ol>
        <li><a href="text/ch1.xhtml">Chapter 1</a></li>
        <li><a href="text/ch2.xhtml">Chapter 2</a></li>
      </ol>
    </nav>
  </body>
</html>
'''),
    ),
    ArchiveFile.bytes(
      'OEBPS/text/ch1.xhtml',
      _utf8Bytes('''
<html xmlns="http://www.w3.org/1999/xhtml">
  <body>
    <h1>Chapter 1</h1>
    <p>$bodyExtra</p>
    <p><img src="../images/fig1.png" alt="Fig 1"/></p>
  </body>
</html>
'''),
    ),
    ArchiveFile.bytes(
      'OEBPS/text/ch2.xhtml',
      _utf8Bytes('''
<html xmlns="http://www.w3.org/1999/xhtml">
  <body>
    <h1>Chapter 2</h1>
    <p>Second chapter reusing image</p>
    <p><img src="../images/fig1.png" alt="Reused"/></p>
  </body>
</html>
'''),
    ),
    ArchiveFile.bytes('OEBPS/images/fig1.png', png),
  ]);
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('pureread_epub_worker_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('EpubIsolateWorker', () {
    test(
      'caches central-directory headers, reuses pooled file handle, avoids double-decompression, and disposes cleanly',
      () async {
        final epubFile = File(p.join(tempDir.path, 'cached.epub'));
        await epubFile.writeAsBytes(_buildSampleIllustratedEpub(), flush: true);

        final worker = EpubIsolateWorker();
        addTearDown(worker.dispose);

        expect(worker.isRunning, isFalse);
        expect(worker.isDisposed, isFalse);

        final parsed = await worker.parseFile(
          epubFile.path,
          extractCover: false,
        );
        expect(worker.isRunning, isTrue);
        expect(parsed.chapters, hasLength(2));

        final statsAfterParse = await worker.debugStats();
        expect(statsAfterParse.cachedArchiveCount, 1);
        expect(statsAfterParse.openHandleCount, 1);
        expect(statsAfterParse.centralDirectoryParses, 1);
        expect(statsAfterParse.fileOpens, 1);

        // Reading chapter 1 extracts text and probes fig1.png once.
        final ch1Text = await worker.readChapterText(
          filePath: epubFile.path,
          epubHref: 'OEBPS/text/ch1.xhtml',
        );
        expect(ch1Text, contains('First story'));
        expect(ch1Text, contains(InlineImageMarker.prefix));
        final markerLine = ch1Text
            .split('\n')
            .firstWhere(InlineImageMarker.isImageLine);
        final parsedMarker = InlineImageMarker.tryParseLine(markerLine);
        expect(parsedMarker?.width, 640);
        expect(parsedMarker?.height, 480);

        final statsAfterCh1 = await worker.debugStats();
        expect(statsAfterCh1.centralDirectoryParses, 1);
        expect(statsAfterCh1.fileOpens, 1);
        final decompressionsAfterCh1 = statsAfterCh1.entryDecompressions;

        // Reading the inline image bytes hits the worker's byte cache with
        // zero additional ZIP decompression!
        final imgBytes = await worker.readEntryBytes(
          filePath: epubFile.path,
          archivePath: 'OEBPS/images/fig1.png',
        );
        expect(imgBytes, _fakePngBytes(640, 480));

        final statsAfterImage = await worker.debugStats();
        expect(statsAfterImage.centralDirectoryParses, 1);
        expect(statsAfterImage.fileOpens, 1);
        expect(statsAfterImage.entryDecompressions, decompressionsAfterCh1);

        // Reading chapter 2 (which reuses fig1.png) decompresses only ch2.xhtml
        // and skips re-decompressing fig1.png because dimensions are cached.
        final ch2Text = await worker.readChapterText(
          filePath: epubFile.path,
          epubHref: 'OEBPS/text/ch2.xhtml',
        );
        expect(ch2Text, contains('Second chapter reusing image'));
        final statsAfterCh2 = await worker.debugStats();
        expect(statsAfterCh2.centralDirectoryParses, 1);
        expect(statsAfterCh2.fileOpens, 1);
        expect(
          statsAfterCh2.entryDecompressions,
          decompressionsAfterCh1 + 1,
        );

        // Text-only extraction skips inline images completely.
        final ch1NoImages = await worker.readChapterText(
          filePath: epubFile.path,
          epubHref: 'OEBPS/text/ch1.xhtml',
          extractImages: false,
        );
        expect(ch1NoImages, isNot(contains(InlineImageMarker.prefix)));

        // Overwriting the file invalidates cached central directory automatically.
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await epubFile.writeAsBytes(
          _buildSampleIllustratedEpub(
            bodyExtra: 'Updated edition text',
            imageWidth: 800,
            imageHeight: 600,
          ),
          flush: true,
        );
        final updatedText = await worker.readChapterText(
          filePath: epubFile.path,
          epubHref: 'OEBPS/text/ch1.xhtml',
        );
        expect(updatedText, contains('Updated edition text'));
        final updatedImg = await worker.readEntryBytes(
          filePath: epubFile.path,
          archivePath: 'OEBPS/images/fig1.png',
        );
        expect(updatedImg, _fakePngBytes(800, 600));
        expect((await worker.debugStats()).centralDirectoryParses, 2);

        // evictFile closes pooled file handle cleanly.
        await worker.evictFile(epubFile.path);
        final statsAfterEvict = await worker.debugStats();
        expect(statsAfterEvict.cachedArchiveCount, 0);
        expect(statsAfterEvict.openHandleCount, 0);

        // Re-open, then dispose() must release file handles & kill isolate.
        await worker.readEntryBytes(
          filePath: epubFile.path,
          archivePath: 'OEBPS/images/fig1.png',
        );
        expect((await worker.debugStats()).openHandleCount, 1);

        await worker.dispose();
        await worker.dispose(); // idempotent
        expect(worker.isDisposed, isTrue);
        expect(worker.isRunning, isFalse);
        expect(
          () => worker.readEntryBytes(
            filePath: epubFile.path,
            archivePath: 'OEBPS/images/fig1.png',
          ),
          throwsStateError,
        );
      },
    );

    test(
      'enforces entry count, entry byte limit, cumulative byte cap, symlink, and path-traversal rejection',
      () async {
        final worker = EpubIsolateWorker();
        addTearDown(worker.dispose);

        // 1. Path traversal entry in ZIP
        final traversalFile = File(p.join(tempDir.path, 'traversal.epub'));
        await traversalFile.writeAsBytes(
          _buildEpubArchiveBytes(<ArchiveFile>[
            ArchiveFile.bytes(
              'content.opf',
              _utf8Bytes(
                '<package><manifest><item id="c1" href="c1.xhtml"/></manifest><spine><itemref idref="c1"/></spine></package>',
              ),
            ),
            ArchiveFile.bytes('../outside.xhtml', _utf8Bytes('<p>evil</p>')),
          ]),
          flush: true,
        );
        await expectLater(
          () => worker.parseFile(traversalFile.path, extractCover: false),
          throwsA(isA<SourceParseFailure>()),
        );

        // 2. Symlink entry in ZIP
        final symlinkFile = File(p.join(tempDir.path, 'symlink.epub'));
        await symlinkFile.writeAsBytes(
          _buildEpubArchiveBytes(<ArchiveFile>[
            ArchiveFile.bytes(
              'content.opf',
              _utf8Bytes(
                '<package><manifest><item id="c1" href="c1.xhtml"/></manifest><spine><itemref idref="c1"/></spine></package>',
              ),
            ),
            ArchiveFile.symlink('OEBPS/link.xhtml', '../../etc/passwd'),
          ]),
          flush: true,
        );
        await expectLater(
          () => worker.parseFile(symlinkFile.path, extractCover: false),
          throwsA(isA<SourceParseFailure>()),
        );

        // 3. Entry count exceeding _kMaxArchiveEntries (20,000)
        final manyFile = File(p.join(tempDir.path, 'many.epub'));
        final manyEntries = List<ArchiveFile>.generate(
          20001,
          (i) => ArchiveFile.bytes('d/$i', const <int>[]),
        );
        await manyFile.writeAsBytes(
          _buildEpubArchiveBytes(manyEntries),
          flush: true,
        );
        await expectLater(
          () => worker.parseFile(manyFile.path, extractCover: false),
          throwsA(isA<SourceParseFailure>()),
        );

        // 4. Forged single-entry size exceeding 128 MiB limit
        final baseBytes = _buildSampleIllustratedEpub();
        final patchedSingle = Uint8List.fromList(baseBytes);
        final singleView = ByteData.sublistView(patchedSingle);
        const oversizedEntry = 128 * 1024 * 1024 + 1;
        var patchedCentral = false;
        for (var i = 0; i + 28 <= patchedSingle.length; i++) {
          if (patchedSingle[i] == 0x50 &&
              patchedSingle[i + 1] == 0x4b &&
              patchedSingle[i + 2] == 0x01 &&
              patchedSingle[i + 3] == 0x02) {
            singleView.setUint32(i + 24, oversizedEntry, Endian.little);
            patchedCentral = true;
            break;
          }
        }
        expect(patchedCentral, isTrue);
        final oversizedFile = File(p.join(tempDir.path, 'oversized_entry.epub'));
        await oversizedFile.writeAsBytes(patchedSingle, flush: true);
        await expectLater(
          () => worker.parseFile(oversizedFile.path, extractCover: false),
          throwsA(isA<SourceParseFailure>()),
        );

        // 5. Forged cumulative size across 10 valid-sized entries (> 1 GiB total)
        final tenEntries = List<ArchiveFile>.generate(
          10,
          (i) => ArchiveFile.bytes('f/$i.txt', _utf8Bytes('payload-$i')),
        );
        final cumulativeBytes = _buildEpubArchiveBytes(tenEntries);
        final cumView = ByteData.sublistView(cumulativeBytes);
        const perEntry120Mib = 120 * 1024 * 1024;
        var patchedCount = 0;
        for (var i = 0; i + 28 <= cumulativeBytes.length; i++) {
          if (cumulativeBytes[i] == 0x50 &&
              cumulativeBytes[i + 1] == 0x4b &&
              cumulativeBytes[i + 2] == 0x01 &&
              cumulativeBytes[i + 3] == 0x02) {
            cumView.setUint32(i + 24, perEntry120Mib, Endian.little);
            patchedCount++;
          }
        }
        expect(patchedCount, 10);
        final cumulativeFile = File(
          p.join(tempDir.path, 'cumulative_bomb.epub'),
        );
        await cumulativeFile.writeAsBytes(cumulativeBytes, flush: true);
        await expectLater(
          () => worker.parseFile(cumulativeFile.path, extractCover: false),
          throwsA(isA<SourceParseFailure>()),
        );
      },
    );
  });
}
