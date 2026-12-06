import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../../shared/crypto/sha256_digest.dart';

export '../../shared/crypto/sha256_digest.dart';

/// Computes the lowercase SHA-256 hex digest of [filePath] in a background
/// isolate using 64 KiB chunked reads.
Future<String> computeFileSha256Hex(String filePath) {
  return Isolate.run(() => _computeFileSha256HexSync(filePath));
}

String _computeFileSha256HexSync(String filePath) {
  final file = File(filePath);
  final raf = file.openSync(mode: FileMode.read);
  try {
    final buffer = Uint8List(64 * 1024);
    final digest = Sha256Digest();
    while (true) {
      final bytesRead = raf.readIntoSync(buffer);
      if (bytesRead <= 0) break;
      digest.add(Uint8List.sublistView(buffer, 0, bytesRead));
    }
    return digest.finishHex();
  } finally {
    raf.closeSync();
  }
}
