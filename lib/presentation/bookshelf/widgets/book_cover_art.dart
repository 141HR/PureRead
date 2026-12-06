part of '../bookshelf_page.dart';

class _BookCoverArt extends StatefulWidget {
  final Book book;
  final bool compact;

  const _BookCoverArt({required this.book, this.compact = false});

  @override
  State<_BookCoverArt> createState() => _BookCoverArtState();
}

class _BookCoverArtState extends State<_BookCoverArt> {
  static const List<(Color, Color)> _palettes = <(Color, Color)>[
    (Color(0xFF4A6B53), Color(0xFF2D4433)),
    (Color(0xFF5D534A), Color(0xFF39322C)),
    (Color(0xFF3E5A70), Color(0xFF233645)),
    (Color(0xFF6B4C57), Color(0xFF422D35)),
    (Color(0xFF5C6B42), Color(0xFF384227)),
  ];

  bool _fileAvailable = true;
  int _probeEpoch = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_probeCoverFile());
  }

  @override
  void didUpdateWidget(covariant _BookCoverArt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.book.coverPath != widget.book.coverPath) {
      _fileAvailable = true;
      unawaited(_probeCoverFile());
    }
  }

  Future<void> _probeCoverFile() async {
    final trimmed = widget.book.coverPath?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return;
    }
    final epoch = ++_probeEpoch;
    bool exists = false;
    try {
      exists = await File(trimmed).exists();
    } catch (_) {
      exists = false;
    }
    if (!mounted || epoch != _probeEpoch) return;
    if (!exists && _fileAvailable) {
      unawaited(FileImage(File(trimmed)).evict());
      setState(() {
        _fileAvailable = false;
      });
    }
  }

  BoxDecoration _paletteDecoration() {
    final idx = widget.book.title.hashCode.abs() % _palettes.length;
    final (topColor, bottomColor) = _palettes[idx];
    return BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [topColor, bottomColor],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final trimmed = widget.book.coverPath?.trim();
    if (trimmed == null || trimmed.isEmpty || !_fileAvailable) {
      return _buildPlaceholder();
    }
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final decodeWidth = ((widget.compact ? 48.0 : 190.0) * dpr).round();
    final loadingBackdrop = DecoratedBox(decoration: _paletteDecoration());
    return Image.file(
      File(trimmed),
      fit: BoxFit.cover,
      cacheWidth: decodeWidth,
      gaplessPlayback: true,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || frame != null) {
          return child;
        }
        return loadingBackdrop;
      },
      errorBuilder: (_, _, _) => _buildPlaceholder(),
    );
  }

  Widget _buildPlaceholder() {
    final typeTag = switch (widget.book.providerType) {
      ProviderType.localTxt => 'TXT',
      ProviderType.localEpub => 'EPUB',
      ProviderType.jsPlugin || ProviderType.legado => 'BOOK',
    };
    final fallbackAuthor = switch (widget.book.providerType) {
      ProviderType.localTxt => '本地导入',
      ProviderType.localEpub => '本地 EPUB',
      ProviderType.jsPlugin || ProviderType.legado => '在线书籍',
    };

    return Container(
      decoration: _paletteDecoration(),
      padding: EdgeInsets.all(widget.compact ? 4 : 12),
      child: widget.compact
          ? Center(
              child: Text(
                widget.book.title.isEmpty
                    ? '书'
                    : widget.book.title.substring(0, 1),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                ),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  typeTag,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 10,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  widget.book.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                  ),
                ),
                Text(
                  widget.book.author.isEmpty
                      ? fallbackAuthor
                      : widget.book.author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 11),
                ),
              ],
            ),
    );
  }
}
