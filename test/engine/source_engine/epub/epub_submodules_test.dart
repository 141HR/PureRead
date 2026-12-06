import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/domain/failures/app_failure.dart';
import 'package:pureread/engine/reader_engine/inline_image_marker.dart';
import 'package:pureread/engine/source_engine/local_epub/epub_archive_guard.dart';
import 'package:pureread/engine/source_engine/local_epub/epub_cover_extractor.dart';
import 'package:pureread/engine/source_engine/local_epub/epub_opf_toc_parser.dart';
import 'package:pureread/engine/source_engine/local_epub/epub_toc_parser.dart';
import 'package:pureread/engine/source_engine/local_epub/epub_zip_archive_index.dart';

Uint8List _utf8(String text) => Uint8List.fromList(utf8.encode(text));

Uint8List _fakePng(int width, int height) {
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

Archive _archiveFromMap(Map<String, List<int>> entries) {
  final archive = Archive();
  for (final e in entries.entries) {
    archive.addFile(ArchiveFile.bytes(e.key, e.value));
  }
  return archive;
}

void main() {
  group('BoundedMemoryOutputStream', () {
    test('allows writes up to maxBytes and trims oversized backing buffer', () {
      final out = BoundedMemoryOutputStream(
        maxBytes: 16,
        entryPath: 'OEBPS/ch1.xhtml',
        initialSize: 8192,
      );

      out.writeBytes(const <int>[1, 2, 3, 4]);
      out.writeByte(5);
      out.writeUint16(0x0607);
      out.writeUint32(0x08090A0B);
      out.writeRange(Uint8List.fromList(<int>[12, 13, 14]), 0, 2);
      expect(out.length, 13);

      final exact = out.takeExactBytes();
      expect(exact.length, 13);
      expect(exact.buffer.lengthInBytes, 13);
    });

    test('throws SourceParseFailure when reserve or writes exceed maxBytes', () {
      final out = BoundedMemoryOutputStream(
        maxBytes: 8,
        entryPath: 'OEBPS/bomb.bin',
      );

      expect(
        () => out.reserve(9),
        throwsA(isA<SourceParseFailure>()),
      );

      out.writeUint64(1);
      expect(out.length, 8);
      expect(
        () => out.writeByte(0),
        throwsA(isA<SourceParseFailure>()),
      );
      expect(
        () => out.writeBackReference(1, 1),
        throwsA(isA<SourceParseFailure>()),
      );
    });

    test('caps writeStream when streaming InputMemoryStream', () {
      final okOut = BoundedMemoryOutputStream(
        maxBytes: 5,
        entryPath: 'OEBPS/ok.txt',
      );
      okOut.writeStream(InputMemoryStream(Uint8List.fromList(<int>[1, 2, 3])));
      expect(okOut.takeExactBytes(), Uint8List.fromList(<int>[1, 2, 3]));

      final failOut = BoundedMemoryOutputStream(
        maxBytes: 2,
        entryPath: 'OEBPS/too_big.txt',
      );
      expect(
        () => failOut.writeStream(
          InputMemoryStream(Uint8List.fromList(<int>[1, 2, 3])),
        ),
        throwsA(isA<SourceParseFailure>()),
      );
    });
  });

  group('EpubArchiveSecurity & MemoryEpubArchiveIndex', () {
    test('rejects NUL, absolute, Windows drive, and .. traversal paths', () {
      for (final bad in const <String>[
        'a\u0000b.xhtml',
        '/etc/passwd',
        r'C:\Windows\win.ini',
        'OEBPS/../../secret.txt',
      ]) {
        expect(
          () => EpubArchiveSecurity.validateZipEntryName(bad),
          throwsA(isA<SourceParseFailure>()),
          reason: 'Expected rejection for $bad',
        );
      }

      EpubArchiveSecurity.validateZipEntryName('./OEBPS/Text/ch1.xhtml');
    });

    test('ignores __MACOSX entries and prefers exact path over lowercase', () {
      final archive = _archiveFromMap(<String, List<int>>{
        '__MACOSX/._content.opf': _utf8('noise'),
        'OEBPS/Text/Ch1.xhtml': _utf8('<p>Exact</p>'),
        'oebps/text/ch1.xhtml': _utf8('<p>Lower</p>'),
      });
      addTearDown(archive.clearSync);

      final index = MemoryEpubArchiveIndex.fromArchive(archive);
      expect(index.find('__MACOSX/._content.opf'), isNull);
      expect(
        utf8.decode(
          index
              .findAny(const <String>['oebps/text/missing', 'OEBPS/Text/Ch1.xhtml'])!
              .readBytes(),
        ),
        '<p>Exact</p>',
      );
    });
  });

  group('EpubOpfTocParser, EpubTocParser, and EpubCoverExtractor', () {
    test('parses loose HTML-fallback NCX and HTML SVG wrapper cover', () {
      final coverPng = _fakePng(320, 480);
      final archive = _archiveFromMap(<String, List<int>>{
        'META-INF/container.xml': _utf8('''
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/missing.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
'''),
        'OEBPS/fallback.opf': _utf8('''
<package version="2.0" xmlns="http://www.idpf.org/2007/opf">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Fallback OPF</dc:title>
    <meta name="cover" content="cover-page"/>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="cover-page" href="cover.xhtml" media-type="application/xhtml+xml"/>
    <item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="c1"/>
  </spine>
</package>
'''),
        'OEBPS/cover.xhtml': _utf8('''
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:xlink="http://www.w3.org/1999/xlink">
  <body><svg><image xlink:href="images/jacket.png"/></svg></body>
</html>
'''),
        'OEBPS/images/jacket.png': coverPng,
        // Intentionally unclosed <meta> / malformed XML so NCX triggers loose HTML fallback.
        'OEBPS/toc.ncx': _utf8('''
<ncx>
  <meta name="dtb:uid" content="123">
  <navMap>
    <navPoint id="n1">
      <navLabel><text>Loose NCX Chapter</text></navLabel>
      <content src="text/ch1.xhtml"/>
    </navPoint>
  </navMap>
</ncx>
'''),
        'OEBPS/text/ch1.xhtml': _utf8('<html><body><p>Body</p></body></html>'),
      });
      addTearDown(archive.clearSync);

      final index = MemoryEpubArchiveIndex.fromArchive(archive);
      final pkg = EpubOpfTocParser.parsePackage(index);
      expect(pkg.opfPath, 'OEBPS/fallback.opf');
      expect(pkg.metadata.title, 'Fallback OPF');
      expect(pkg.chapters, hasLength(1));
      expect(pkg.chapters.single.title, 'Loose NCX Chapter');
      expect(pkg.chapters.single.archivePath, 'OEBPS/text/ch1.xhtml');

      final cover = EpubCoverExtractor.extractCover(
        index: index,
        opfPath: pkg.opfPath,
        manifest: pkg.manifest,
        byId: pkg.byId,
        metaCoverId: pkg.coverId,
        guideEl: pkg.guideEl,
      );
      expect(cover, isNotNull);
      expect(cover!.archivePath, 'OEBPS/images/jacket.png');
      expect(cover.extension, '.png');
      expect(cover.bytes, coverPng);
    });

    test('resolves inline image marker and caches valid and invalid image probes', () {
      final figPng = _fakePng(400, 300);
      final archive = _archiveFromMap(<String, List<int>>{
        'OEBPS/text/ch1.xhtml': _utf8('<p>Hi</p>'),
        'OEBPS/images/fig.png': figPng,
        'OEBPS/images/empty.png': const <int>[],
      });
      addTearDown(archive.clearSync);

      final index = MemoryEpubArchiveIndex.fromArchive(archive);
      final marker = EpubCoverExtractor.resolveInlineImageMarker(
        index: index,
        chapterPath: 'OEBPS/text/ch1.xhtml',
        rawSrc: '../images/fig.png',
        alt: 'Figure',
      );
      expect(marker, isNotNull);
      expect(
        InlineImageMarker.tryParseLine(marker!),
        const InlineImageRef(
          archivePath: 'OEBPS/images/fig.png',
          width: 400,
          height: 300,
          alt: 'Figure',
        ),
      );
      expect(index.getCachedImageProbe('OEBPS/images/fig.png')?.valid, isTrue);

      final emptyMarker = EpubCoverExtractor.resolveInlineImageMarker(
        index: index,
        chapterPath: 'OEBPS/text/ch1.xhtml',
        rawSrc: '../images/empty.png',
        alt: 'Empty',
      );
      expect(emptyMarker, isNull);
      expect(index.getCachedImageProbe('OEBPS/images/empty.png')?.valid, isFalse);

      // Cached invalid result short-circuits without re-reading.
      expect(
        EpubTocParser.parseNavChapters(
          navEntry: index.find('OEBPS/text/ch1.xhtml')!,
          opfPath: 'OEBPS/content.opf',
          index: index,
        ),
        isEmpty,
      );
    });
  });
}
