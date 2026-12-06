import 'dart:math' as math;
import 'dart:typed_data';

import 'pure_crypto.dart';

/// Streaming incremental SHA-256 digester reusing [PureCrypto] block
/// compression so multi-megabyte installers never require full buffering in RAM.
class Sha256Digest {
  final Uint32List _state = PureCrypto.newSha256State();
  final Uint32List _scratch = Uint32List(64);
  final Uint8List _block = Uint8List(64);

  int _blockLen = 0;
  int _totalBytes = 0;
  Uint8List? _cachedDigest;

  /// Feeds [chunk] into the ongoing SHA-256 computation.
  void add(List<int> chunk) {
    if (_cachedDigest != null) {
      throw StateError('Sha256Digest has already been finalized.');
    }
    if (chunk.isEmpty) return;

    final data = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
    _totalBytes += data.length;
    var pos = 0;

    if (_blockLen > 0) {
      final take = math.min(64 - _blockLen, data.length);
      _block.setRange(_blockLen, _blockLen + take, data, 0);
      _blockLen += take;
      pos += take;
      if (_blockLen == 64) {
        PureCrypto.compressSha256Block(_state, _block, 0, _scratch);
        _blockLen = 0;
      }
    }

    while (pos + 64 <= data.length) {
      PureCrypto.compressSha256Block(_state, data, pos, _scratch);
      pos += 64;
    }

    if (pos < data.length) {
      final rem = data.length - pos;
      _block.setRange(0, rem, data, pos);
      _blockLen = rem;
    }
  }

  /// Finalizes padding and returns the 32-byte digest.
  Uint8List finishBytes() {
    final existing = _cachedDigest;
    if (existing != null) return Uint8List.fromList(existing);

    _block[_blockLen++] = 0x80;
    if (_blockLen > 56) {
      _block.fillRange(_blockLen, 64, 0);
      PureCrypto.compressSha256Block(_state, _block, 0, _scratch);
      _blockLen = 0;
    }
    _block.fillRange(_blockLen, 56, 0);

    final bitLen = _totalBytes * 8;
    for (var i = 0; i < 8; i++) {
      _block[56 + i] = (bitLen >>> ((7 - i) * 8)) & 0xFF;
    }
    PureCrypto.compressSha256Block(_state, _block, 0, _scratch);

    final out = PureCrypto.encodeSha256StateBytes(_state);
    _cachedDigest = out;
    return Uint8List.fromList(out);
  }

  /// Finalizes padding and returns the lowercase 64-character hex digest.
  String finishHex() => PureCrypto.hexEncode(finishBytes());
}
