import 'dart:convert';
import 'dart:typed_data';

part 'pure_crypto_aes.dart';
part 'pure_crypto_des.dart';
part 'pure_crypto_digest.dart';
part 'pure_crypto_symmetric.dart';

/// Pure-Dart RFC 1321 MD5, FIPS-180-4 SHA-1/SHA-256/SHA-512, RFC 2104 HMAC,
/// Base64, Hex, FIPS-197 AES (128/192/256), and FIPS-46 DES utilities with
/// zero external package or Flutter dependencies.
class PureCrypto {
  const PureCrypto._();

  /// Computes the 16-byte RFC 1321 MD5 digest of [bytes].
  static Uint8List md5Bytes(List<int> bytes) => _md5BytesImpl(bytes);

  /// Computes the 32-character lowercase hexadecimal RFC 1321 MD5 digest of
  /// UTF-8 encoded [input].
  static String md5Hex(String input) => hexEncode(md5Bytes(utf8.encode(input)));

  /// Computes the 16-character middle slice (`[8, 24)`) of the MD5 hex digest,
  /// matching Legado's `java.md5Encode16`.
  static String md5Hex16(String input) => md5Hex(input).substring(8, 24);

  /// Computes raw digest bytes for [data] using [algorithm] (`MD5`, `SHA-1`/
  /// `SHA1`, `SHA-256`/`SHA256`, or `SHA-512`/`SHA512`, case-insensitive).
  static Uint8List digestBytes(List<int> data, String algorithm) =>
      _digestByAlgorithm(data, _parseDigestAlgorithm(algorithm));

  /// Computes the lowercase hexadecimal digest of [data] (UTF-8 string or byte
  /// list) using [algorithm].
  static String digestHex(Object? data, String algorithm) =>
      hexEncode(digestBytes(coerceBytes(data, name: 'data'), algorithm));

  /// Computes the Base64-encoded digest of [data] (UTF-8 string or byte list)
  /// using [algorithm].
  static String digestBase64(Object? data, String algorithm) =>
      base64Encode(digestBytes(coerceBytes(data, name: 'data'), algorithm));

  /// Computes raw RFC 2104 HMAC bytes for [data] and [key] using [algorithm]
  /// (`HmacMD5`, `HmacSHA1`, `HmacSHA256`, or `HmacSHA512`, case-insensitive).
  static Uint8List hmacBytes(List<int> data, List<int> key, String algorithm) =>
      _hmacBytesImpl(data, key, algorithm);

  /// Computes the lowercase hexadecimal RFC 2104 HMAC of [data] and [key]
  /// using [algorithm].
  static String hmacHex(Object? data, Object? key, String algorithm) =>
      hexEncode(
        hmacBytes(
          coerceBytes(data, name: 'data'),
          coerceBytes(key, name: 'key'),
          algorithm,
        ),
      );

  /// Computes the Base64-encoded RFC 2104 HMAC of [data] and [key] using
  /// [algorithm].
  static String hmacBase64(Object? data, Object? key, String algorithm) =>
      base64Encode(
        hmacBytes(
          coerceBytes(data, name: 'data'),
          coerceBytes(key, name: 'key'),
          algorithm,
        ),
      );

  /// Encodes [data] (UTF-8 string or byte list) into lowercase hexadecimal.
  static String hexEncodeString(Object? data) =>
      hexEncode(coerceBytes(data, name: 'data'));

  /// Encodes [bytes] into lowercase hexadecimal.
  static String hexEncode(List<int> bytes) {
    final buf = StringBuffer();
    for (final byte in bytes) {
      buf.write((byte & 0xFF).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  /// Decodes a hexadecimal string (ignoring whitespace) into raw bytes.
  static Uint8List hexDecodeBytes(String input) {
    final cleaned = input.replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty) return Uint8List(0);
    if (cleaned.length.isOdd) {
      throw FormatException(
        'Hex string must have an even length (got ${cleaned.length} chars).',
      );
    }
    final out = Uint8List(cleaned.length ~/ 2);
    for (var i = 0; i < cleaned.length; i += 2) {
      final pair = cleaned.substring(i, i + 2);
      final byte = int.tryParse(pair, radix: 16);
      if (byte == null) {
        throw FormatException('Invalid hex byte "$pair" at offset $i.');
      }
      out[i ~/ 2] = byte;
    }
    return out;
  }

  /// Encodes UTF-8 [input] to Base64.
  static String base64EncodeString(String input) =>
      base64Encode(utf8.encode(input));

  /// Decodes a Base64 string (normalizing whitespace/padding) into bytes.
  static Uint8List base64DecodeBytes(String input) {
    var normalized = input.replaceAll(RegExp(r'\s+'), '');
    if (normalized.isEmpty) return Uint8List(0);
    // Support URL-safe Base64 variants transparently.
    normalized = normalized.replaceAll('-', '+').replaceAll('_', '/');
    final mod = normalized.length % 4;
    if (mod == 1) {
      throw const FormatException('Invalid Base64 length.');
    }
    if (mod != 0) {
      normalized = normalized.padRight(normalized.length + (4 - mod), '=');
    }
    return base64Decode(normalized);
  }

  /// Decodes a Base64 string into a UTF-8 string.
  static String base64DecodeString(String input) {
    final bytes = base64DecodeBytes(input);
    if (bytes.isEmpty) return '';
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// Allocates a fresh 8-word SHA-256 initial hash state vector.
  static Uint32List newSha256State() => Uint32List.fromList(_sha256Init);

  /// Compresses one 64-byte big-endian message [block] starting at [offset]
  /// into the 8-word SHA-256 [state] vector.
  static void compressSha256Block(
    Uint32List state,
    Uint8List block, [
    int offset = 0,
    Uint32List? scratch,
  ]) => _compressSha256BlockImpl(state, block, offset, scratch);

  /// Serializes an 8-word SHA-256 [state] vector into 32 big-endian bytes.
  static Uint8List encodeSha256StateBytes(Uint32List state) =>
      _encodeSha256StateBytesImpl(state);

  /// Validates [key] and [transformation] upfront and returns the parsed spec.
  static SymmetricTransformation validateSymmetricConfig({
    required List<int> key,
    required String transformation,
    List<int>? iv,
  }) {
    final spec = SymmetricTransformation.parse(
      transformation,
      hasNonEmptyIv: iv != null && iv.isNotEmpty,
    );
    _validateSymmetricKeyLength(spec.algorithm, key.length);
    return spec;
  }

  /// Encrypts [data] using FIPS-197 AES (128/192/256) or FIPS-46 DES according
  /// to [transformation] (`ECB`/`CBC`, `PKCS5Padding`/`PKCS7Padding`/
  /// `ZeroPadding`/`NoPadding`).
  static Uint8List encryptSymmetric({
    required List<int> data,
    required List<int> key,
    String transformation = 'AES/ECB/PKCS5Padding',
    List<int>? iv,
  }) {
    final spec = validateSymmetricConfig(
      key: key,
      transformation: transformation,
      iv: iv,
    );
    final keyBytes = _asUint8List(key);
    final blockSize = spec.blockSize;
    final padded = _padSymmetricInput(
      _asUint8List(data),
      blockSize,
      spec.padding,
    );
    if (padded.isEmpty) return Uint8List(0);

    final out = Uint8List(padded.length);
    final encryptBlock = _buildSymmetricBlockCipher(
      spec.algorithm,
      keyBytes,
      encrypt: true,
    );

    if (spec.mode == SymmetricMode.ecb) {
      for (var offset = 0; offset < padded.length; offset += blockSize) {
        final block = Uint8List.sublistView(padded, offset, offset + blockSize);
        out.setRange(offset, offset + blockSize, encryptBlock(block));
      }
      return out;
    }

    var chain = _normalizeSymmetricIv(iv, blockSize);
    final xored = Uint8List(blockSize);
    for (var offset = 0; offset < padded.length; offset += blockSize) {
      for (var i = 0; i < blockSize; i++) {
        xored[i] = padded[offset + i] ^ chain[i];
      }
      final cipherBlock = encryptBlock(xored);
      out.setRange(offset, offset + blockSize, cipherBlock);
      chain = cipherBlock;
    }
    return out;
  }

  /// Decrypts [data] using FIPS-197 AES (128/192/256) or FIPS-46 DES according
  /// to [transformation] (`ECB`/`CBC`, `PKCS5Padding`/`PKCS7Padding`/
  /// `ZeroPadding`/`NoPadding`).
  static Uint8List decryptSymmetric({
    required List<int> data,
    required List<int> key,
    String transformation = 'AES/ECB/PKCS5Padding',
    List<int>? iv,
  }) {
    final spec = validateSymmetricConfig(
      key: key,
      transformation: transformation,
      iv: iv,
    );
    final cipherBytes = _asUint8List(data);
    final blockSize = spec.blockSize;

    if (cipherBytes.isEmpty) {
      if (spec.padding == SymmetricPadding.zero ||
          spec.padding == SymmetricPadding.none) {
        return Uint8List(0);
      }
      throw const FormatException(
        'Ciphertext must not be empty for PKCS5/PKCS7 padding.',
      );
    }
    if (cipherBytes.length % blockSize != 0) {
      throw FormatException(
        'Ciphertext length (${cipherBytes.length}) must be a multiple of block size ($blockSize).',
      );
    }

    final keyBytes = _asUint8List(key);
    final decryptBlock = _buildSymmetricBlockCipher(
      spec.algorithm,
      keyBytes,
      encrypt: false,
    );
    final decrypted = Uint8List(cipherBytes.length);

    if (spec.mode == SymmetricMode.ecb) {
      for (var offset = 0; offset < cipherBytes.length; offset += blockSize) {
        final block = Uint8List.sublistView(
          cipherBytes,
          offset,
          offset + blockSize,
        );
        decrypted.setRange(offset, offset + blockSize, decryptBlock(block));
      }
    } else {
      var prev = _normalizeSymmetricIv(iv, blockSize);
      for (var offset = 0; offset < cipherBytes.length; offset += blockSize) {
        final block = Uint8List.sublistView(
          cipherBytes,
          offset,
          offset + blockSize,
        );
        final plainBlock = decryptBlock(block);
        for (var i = 0; i < blockSize; i++) {
          decrypted[offset + i] = plainBlock[i] ^ prev[i];
        }
        prev = block;
      }
    }

    return _unpadSymmetricOutput(decrypted, blockSize, spec.padding);
  }

  /// Encrypts UTF-8 [plainText] with AES and returns a Base64 string.
  static String aesEncryptBase64(
    String plainText,
    String key, {
    String? transformation,
    String? iv,
  }) {
    final spec = _requireAesSpec(transformation, iv);
    final cipher = encryptSymmetric(
      data: utf8.encode(plainText),
      key: utf8.encode(key),
      transformation: spec.canonical,
      iv: iv == null ? null : utf8.encode(iv),
    );
    return base64Encode(cipher);
  }

  /// Decrypts Base64 [base64CipherText] with AES and returns a UTF-8 string.
  static String aesDecryptBase64(
    String base64CipherText,
    String key, {
    String? transformation,
    String? iv,
  }) {
    final spec = _requireAesSpec(transformation, iv);
    final plain = decryptSymmetric(
      data: base64DecodeBytes(base64CipherText),
      key: utf8.encode(key),
      transformation: spec.canonical,
      iv: iv == null ? null : utf8.encode(iv),
    );
    return utf8.decode(plain, allowMalformed: true);
  }

  /// Encrypts UTF-8 [plainText] with AES and returns a lowercase hex string.
  static String aesEncryptHex(
    String plainText,
    String key, {
    String? transformation,
    String? iv,
  }) {
    final spec = _requireAesSpec(transformation, iv);
    final cipher = encryptSymmetric(
      data: utf8.encode(plainText),
      key: utf8.encode(key),
      transformation: spec.canonical,
      iv: iv == null ? null : utf8.encode(iv),
    );
    return hexEncode(cipher);
  }

  /// Decrypts hexadecimal [hexCipherText] with AES and returns a UTF-8 string.
  static String aesDecryptHex(
    String hexCipherText,
    String key, {
    String? transformation,
    String? iv,
  }) {
    final spec = _requireAesSpec(transformation, iv);
    final plain = decryptSymmetric(
      data: hexDecodeBytes(hexCipherText),
      key: utf8.encode(key),
      transformation: spec.canonical,
      iv: iv == null ? null : utf8.encode(iv),
    );
    return utf8.decode(plain, allowMalformed: true);
  }

  static SymmetricTransformation _requireAesSpec(
    String? transformation,
    String? iv,
  ) {
    final spec = SymmetricTransformation.parse(
      transformation,
      defaultAlgorithm: SymmetricAlgorithm.aes,
      hasNonEmptyIv: iv != null && iv.isNotEmpty,
    );
    if (spec.algorithm != SymmetricAlgorithm.aes) {
      throw ArgumentError.value(
        transformation,
        'transformation',
        'AES transformation required (got "$transformation").',
      );
    }
    return spec;
  }

  /// Coerces JS/Dart dynamic values (`String`, `List<int>`, or indexed byte
  /// `Map<String, dynamic>` from `Uint8Array` JSONification) into bytes.
  static Uint8List coerceBytes(Object? value, {String name = 'value'}) {
    if (value == null) return Uint8List(0);
    if (value is Uint8List) return value;
    if (value is String) return Uint8List.fromList(utf8.encode(value));
    if (value is List) {
      final out = Uint8List(value.length);
      for (var i = 0; i < value.length; i++) {
        out[i] = _coerceSingleByte(value[i], index: i, name: name);
      }
      return out;
    }
    if (value is Map) {
      final out = Uint8List(value.length);
      for (var i = 0; i < value.length; i++) {
        final k = i.toString();
        if (!value.containsKey(k)) {
          throw ArgumentError.value(
            value,
            name,
            'Expected String or byte array for $name.',
          );
        }
        out[i] = _coerceSingleByte(value[k], index: i, name: name);
      }
      return out;
    }
    throw ArgumentError.value(
      value,
      name,
      'Expected String or byte array for $name, got ${value.runtimeType}.',
    );
  }

  /// Decodes ciphertext passed as raw bytes (`List<int>`), hexadecimal
  /// `String`, or Base64 `String`.
  static Uint8List decodeCiphertextInput(
    Object? data, {
    required int blockSize,
  }) {
    if (data == null) return Uint8List(0);
    if (data is List || data is Map || data is Uint8List) {
      return coerceBytes(data, name: 'data');
    }
    final raw = data.toString().trim();
    if (raw.isEmpty) return Uint8List(0);
    final compact = raw.replaceAll(RegExp(r'\s+'), '');
    if (compact.length >= blockSize * 2 &&
        compact.length.isEven &&
        (compact.length ~/ 2) % blockSize == 0 &&
        RegExp(r'^[0-9a-fA-F]+$').hasMatch(compact)) {
      return hexDecodeBytes(compact);
    }
    return base64DecodeBytes(compact);
  }

  static int _coerceSingleByte(
    Object? raw, {
    required int index,
    required String name,
  }) {
    if (raw is int && raw >= -128 && raw <= 255) {
      return raw & 0xFF;
    }
    if (raw is num &&
        raw.isFinite &&
        raw == raw.truncateToDouble() &&
        raw >= -128 &&
        raw <= 255) {
      return raw.toInt() & 0xFF;
    }
    throw ArgumentError(
      'Invalid byte value "$raw" at index $index in $name (expected -128..255).',
    );
  }
}
