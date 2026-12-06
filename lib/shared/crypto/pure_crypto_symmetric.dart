part of 'pure_crypto.dart';

/// Supported symmetric block-cipher algorithms for [PureCrypto].
enum SymmetricAlgorithm { aes, des, desede }

/// Supported symmetric block-cipher chaining modes.
enum SymmetricMode { ecb, cbc }

/// Supported block-cipher padding schemes.
enum SymmetricPadding { pkcs5, pkcs7, zero, none }

/// Parsed symmetric cipher transformation (`ALGORITHM/MODE/PADDING`).
class SymmetricTransformation {
  final SymmetricAlgorithm algorithm;
  final SymmetricMode mode;
  final SymmetricPadding padding;

  const SymmetricTransformation({
    required this.algorithm,
    required this.mode,
    required this.padding,
  });

  int get blockSize => algorithm == SymmetricAlgorithm.aes ? 16 : 8;

  /// Canonical transformation string (`"AES/CBC/PKCS5Padding"`).
  String get canonical {
    final algo = switch (algorithm) {
      SymmetricAlgorithm.aes => 'AES',
      SymmetricAlgorithm.des => 'DES',
      SymmetricAlgorithm.desede => 'DESede',
    };
    final modeName = mode == SymmetricMode.cbc ? 'CBC' : 'ECB';
    final padName = switch (padding) {
      SymmetricPadding.pkcs5 => 'PKCS5Padding',
      SymmetricPadding.pkcs7 => 'PKCS7Padding',
      SymmetricPadding.zero => 'ZeroPadding',
      SymmetricPadding.none => 'NoPadding',
    };
    return '$algo/$modeName/$padName';
  }

  /// Parses transformations such as `"AES/CBC/PKCS5Padding"`, `"AES"`, or
  /// `"DES/ECB/ZeroPadding"`, or `"DESede/CBC/PKCS5Padding"` with explicit
  /// [ArgumentError] on unsupported values.
  factory SymmetricTransformation.parse(
    String? transformation, {
    SymmetricAlgorithm defaultAlgorithm = SymmetricAlgorithm.aes,
    bool hasNonEmptyIv = false,
  }) {
    final raw = (transformation ?? '').trim();
    if (raw.isEmpty) {
      return SymmetricTransformation(
        algorithm: defaultAlgorithm,
        mode: hasNonEmptyIv ? SymmetricMode.cbc : SymmetricMode.ecb,
        padding: SymmetricPadding.pkcs5,
      );
    }

    final parts = raw.split('/').map((p) => p.trim()).toList(growable: false);
    if (parts.length > 3 || parts.any((p) => p.isEmpty)) {
      throw ArgumentError.value(
        transformation,
        'transformation',
        'Expected ALGORITHM or ALGORITHM/MODE/PADDING (e.g. AES/CBC/PKCS5Padding).',
      );
    }

    final algoToken = parts[0].toUpperCase();
    final SymmetricAlgorithm algorithm;
    switch (algoToken) {
      case 'AES':
        algorithm = SymmetricAlgorithm.aes;
      case 'DES':
        algorithm = SymmetricAlgorithm.des;
      case 'DESEDE':
      case '3DES':
      case 'TRIPLE_DES':
      case 'TRIPLEDES':
        algorithm = SymmetricAlgorithm.desede;
      default:
        throw ArgumentError.value(
          transformation,
          'transformation',
          'Unsupported symmetric algorithm "${parts[0]}". Expected AES, DES, or DESede.',
        );
    }

    final modeToken = parts.length >= 2 ? parts[1].toUpperCase() : '';
    final SymmetricMode mode;
    if (modeToken.isEmpty) {
      mode = hasNonEmptyIv ? SymmetricMode.cbc : SymmetricMode.ecb;
    } else {
      switch (modeToken) {
        case 'ECB':
          mode = SymmetricMode.ecb;
        case 'CBC':
          mode = SymmetricMode.cbc;
        default:
          throw ArgumentError.value(
            transformation,
            'transformation',
            'Unsupported block mode "${parts[1]}". Expected ECB or CBC.',
          );
      }
    }

    final padToken = parts.length == 3
        ? parts[2].toUpperCase()
        : 'PKCS5PADDING';
    final SymmetricPadding padding;
    switch (padToken) {
      case 'PKCS5':
      case 'PKCS5PADDING':
        padding = SymmetricPadding.pkcs5;
      case 'PKCS7':
      case 'PKCS7PADDING':
        padding = SymmetricPadding.pkcs7;
      case 'ZERO':
      case 'ZEROS':
      case 'ZEROPADDING':
      case 'ZEROSPADDING':
      case 'ZEROBYTEPADDING':
        padding = SymmetricPadding.zero;
      case 'NO':
      case 'NONE':
      case 'NOPADDING':
        padding = SymmetricPadding.none;
      default:
        throw ArgumentError.value(
          transformation,
          'transformation',
          'Unsupported padding "${parts[2]}". Expected PKCS5Padding, PKCS7Padding, ZeroPadding, or NoPadding.',
        );
    }

    return SymmetricTransformation(
      algorithm: algorithm,
      mode: mode,
      padding: padding,
    );
  }
}

void _validateSymmetricKeyLength(SymmetricAlgorithm algorithm, int length) {
  switch (algorithm) {
    case SymmetricAlgorithm.aes:
      if (length != 16 && length != 24 && length != 32) {
        throw ArgumentError(
          'Invalid AES key length: expected 16, 24, or 32 bytes, got $length bytes.',
        );
      }
    case SymmetricAlgorithm.des:
      if (length != 8) {
        throw ArgumentError(
          'Invalid DES key length: expected 8 bytes, got $length bytes.',
        );
      }
    case SymmetricAlgorithm.desede:
      if (length != 16 && length != 24) {
        throw ArgumentError(
          'Invalid DESede (3DES) key length: expected 16 or 24 bytes, got $length bytes.',
        );
      }
  }
}

Uint8List _normalizeSymmetricIv(List<int>? iv, int blockSize) {
  final out = Uint8List(blockSize);
  if (iv == null || iv.isEmpty) return out;
  final count = iv.length < blockSize ? iv.length : blockSize;
  for (var i = 0; i < count; i++) {
    out[i] = iv[i] & 0xFF;
  }
  return out;
}

Uint8List _asUint8List(List<int> input) {
  if (input is Uint8List) return input;
  final out = Uint8List(input.length);
  for (var i = 0; i < input.length; i++) {
    out[i] = input[i] & 0xFF;
  }
  return out;
}

Uint8List _padSymmetricInput(
  Uint8List data,
  int blockSize,
  SymmetricPadding padding,
) {
  switch (padding) {
    case SymmetricPadding.pkcs5:
    case SymmetricPadding.pkcs7:
      final padLen = blockSize - (data.length % blockSize);
      final out = Uint8List(data.length + padLen);
      out.setRange(0, data.length, data);
      out.fillRange(data.length, out.length, padLen);
      return out;
    case SymmetricPadding.zero:
      if (data.isEmpty) return Uint8List(0);
      final rem = data.length % blockSize;
      if (rem == 0) return data;
      final padLen = blockSize - rem;
      final out = Uint8List(data.length + padLen);
      out.setRange(0, data.length, data);
      return out;
    case SymmetricPadding.none:
      if (data.length % blockSize != 0) {
        throw ArgumentError(
          'NoPadding requires input length (${data.length}) to be a multiple of block size ($blockSize).',
        );
      }
      return data;
  }
}

Uint8List _unpadSymmetricOutput(
  Uint8List decrypted,
  int blockSize,
  SymmetricPadding padding,
) {
  switch (padding) {
    case SymmetricPadding.pkcs5:
    case SymmetricPadding.pkcs7:
      final padLen = decrypted.last;
      if (padLen < 1 || padLen > blockSize || padLen > decrypted.length) {
        throw FormatException(
          'Invalid PKCS5/PKCS7 padding byte: $padLen (blockSize=$blockSize).',
        );
      }
      for (var i = decrypted.length - padLen; i < decrypted.length; i++) {
        if (decrypted[i] != padLen) {
          throw const FormatException(
            'Corrupted PKCS5/PKCS7 padding bytes.',
          );
        }
      }
      return Uint8List.sublistView(decrypted, 0, decrypted.length - padLen);
    case SymmetricPadding.zero:
      var end = decrypted.length;
      while (end > 0 && decrypted[end - 1] == 0) {
        end--;
      }
      return Uint8List.sublistView(decrypted, 0, end);
    case SymmetricPadding.none:
      return decrypted;
  }
}

Uint8List Function(Uint8List block) _buildSymmetricBlockCipher(
  SymmetricAlgorithm algorithm,
  Uint8List key, {
  required bool encrypt,
}) {
  if (algorithm == SymmetricAlgorithm.aes) {
    final nk = key.length ~/ 4;
    final nr = nk + 6;
    final roundKeys = _aesKeyExpansion(key, nk, nr);
    return encrypt
        ? (block) => _aesEncryptBlock(block, roundKeys, nr)
        : (block) => _aesDecryptBlock(block, roundKeys, nr);
  }
  if (algorithm == SymmetricAlgorithm.desede) {
    return _buildDes3BlockCipher(key, encrypt: encrypt);
  }
  final subkeys = _desGenerateSubkeys(key);
  return encrypt
      ? (block) => _desProcessBlock(block, subkeys, encrypt: true)
      : (block) => _desProcessBlock(block, subkeys, encrypt: false);
}
