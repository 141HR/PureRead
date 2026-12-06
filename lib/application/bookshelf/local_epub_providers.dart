import 'dart:io';

import 'package:flutter/painting.dart';

export '../../domain/domain.dart' show EpubBookImporter;
export '../di/reader_port_providers.dart' show epubBookImporterProvider;

/// Resolves a [FileImage] for [coverPath] when the path is non-empty and exists
/// on disk, or returns `null` so UI falls back cleanly to a placeholder cover.
ImageProvider? resolveLocalCoverImageProvider(String? coverPath) {
  final trimmed = coverPath?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final file = File(trimmed);
  if (!file.existsSync()) return null;
  return FileImage(file);
}
