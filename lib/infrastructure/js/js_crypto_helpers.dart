import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../shared/crypto/pure_crypto.dart';

export '../../shared/crypto/pure_crypto.dart'
    show
        SymmetricAlgorithm,
        SymmetricMode,
        SymmetricPadding,
        SymmetricTransformation;

/// Infrastructure facade delegating pure-Dart cryptographic primitives to
/// [PureCrypto] while providing gzip compression/decompression via `dart:io`.
class JsCryptoHelpers {
  const JsCryptoHelpers._();

  /// Computes the 16-byte RFC 1321 MD5 digest of [bytes].
  static Uint8List md5Bytes(List<int> bytes) => PureCrypto.md5Bytes(bytes);

  /// Computes the 32-character lowercase hexadecimal RFC 1321 MD5 digest of
  /// UTF-8 encoded [input].
  static String md5Hex(String input) => PureCrypto.md5Hex(input);

  /// Computes the 16-character middle slice (`[8, 24)`) of the MD5 hex digest,
  /// matching Legado's `java.md5Encode16`.
  static String md5Hex16(String input) => PureCrypto.md5Hex16(input);

  /// Computes raw digest bytes for [data] using [algorithm].
  static Uint8List digestBytes(List<int> data, String algorithm) =>
      PureCrypto.digestBytes(data, algorithm);

  /// Computes the lowercase hexadecimal digest of [data] using [algorithm].
  static String digestHex(Object? data, String algorithm) =>
      PureCrypto.digestHex(data, algorithm);

  /// Computes the Base64-encoded digest of [data] using [algorithm].
  static String digestBase64(Object? data, String algorithm) =>
      PureCrypto.digestBase64(data, algorithm);

  /// Computes raw RFC 2104 HMAC bytes for [data] and [key] using [algorithm].
  static Uint8List hmacBytes(List<int> data, List<int> key, String algorithm) =>
      PureCrypto.hmacBytes(data, key, algorithm);

  /// Computes the lowercase hexadecimal RFC 2104 HMAC of [data] and [key]
  /// using [algorithm].
  static String hmacHex(Object? data, Object? key, String algorithm) =>
      PureCrypto.hmacHex(data, key, algorithm);

  /// Computes the Base64-encoded RFC 2104 HMAC of [data] and [key] using
  /// [algorithm].
  static String hmacBase64(Object? data, Object? key, String algorithm) =>
      PureCrypto.hmacBase64(data, key, algorithm);

  /// Encodes [data] (UTF-8 string or byte list) into lowercase hexadecimal.
  static String hexEncodeString(Object? data) =>
      PureCrypto.hexEncodeString(data);

  /// Encodes [bytes] into lowercase hexadecimal.
  static String hexEncode(List<int> bytes) => PureCrypto.hexEncode(bytes);

  /// Decodes a hexadecimal string (ignoring whitespace) into raw bytes.
  static Uint8List hexDecodeBytes(String input) =>
      PureCrypto.hexDecodeBytes(input);

  /// Encodes UTF-8 [input] to Base64.
  static String base64EncodeString(String input) =>
      PureCrypto.base64EncodeString(input);

  /// Decodes a Base64 string (normalizing whitespace/padding) into bytes.
  static Uint8List base64DecodeBytes(String input) =>
      PureCrypto.base64DecodeBytes(input);

  /// Decodes a Base64 string into a UTF-8 string.
  static String base64DecodeString(String input) =>
      PureCrypto.base64DecodeString(input);

  /// Decompresses gzip-compressed [data] bytes, capping output at 16 MiB to
  /// defend against gzip bombs.
  static Uint8List unGzipBytes(List<int> data) {
    if (data.isEmpty) return Uint8List(0);
    const maxOutputBytes = 16 * 1024 * 1024;
    final builder = BytesBuilder(copy: false);
    var total = 0;
    final sink = ByteConversionSink.withCallback((List<int> chunk) {
      total += chunk.length;
      if (total > maxOutputBytes) {
        throw const FormatException('Gzip output exceeds 16 MiB limit.');
      }
      builder.add(chunk);
    });
    final input = gzip.decoder.startChunkedConversion(sink);
    input.add(data);
    input.close();
    return builder.takeBytes();
  }

  /// Compresses [data] bytes using gzip.
  static Uint8List gzipBytes(List<int> data) {
    return Uint8List.fromList(gzip.encode(data));
  }

  /// Validates [key] and [transformation] upfront and returns the parsed spec.
  static SymmetricTransformation validateSymmetricConfig({
    required List<int> key,
    required String transformation,
    List<int>? iv,
  }) => PureCrypto.validateSymmetricConfig(
    key: key,
    transformation: transformation,
    iv: iv,
  );

  /// Encrypts [data] using AES or DES/3DES according to [transformation].
  static Uint8List encryptSymmetric({
    required List<int> data,
    required List<int> key,
    String transformation = 'AES/ECB/PKCS5Padding',
    List<int>? iv,
  }) => PureCrypto.encryptSymmetric(
    data: data,
    key: key,
    transformation: transformation,
    iv: iv,
  );

  /// Decrypts [data] using AES or DES/3DES according to [transformation].
  static Uint8List decryptSymmetric({
    required List<int> data,
    required List<int> key,
    String transformation = 'AES/ECB/PKCS5Padding',
    List<int>? iv,
  }) => PureCrypto.decryptSymmetric(
    data: data,
    key: key,
    transformation: transformation,
    iv: iv,
  );

  /// Encrypts UTF-8 [plainText] with AES and returns a Base64 string.
  static String aesEncryptBase64(
    String plainText,
    String key, {
    String? transformation,
    String? iv,
  }) => PureCrypto.aesEncryptBase64(
    plainText,
    key,
    transformation: transformation,
    iv: iv,
  );

  /// Decrypts Base64 [base64CipherText] with AES and returns a UTF-8 string.
  static String aesDecryptBase64(
    String base64CipherText,
    String key, {
    String? transformation,
    String? iv,
  }) => PureCrypto.aesDecryptBase64(
    base64CipherText,
    key,
    transformation: transformation,
    iv: iv,
  );

  /// Encrypts UTF-8 [plainText] with AES and returns a lowercase hex string.
  static String aesEncryptHex(
    String plainText,
    String key, {
    String? transformation,
    String? iv,
  }) => PureCrypto.aesEncryptHex(
    plainText,
    key,
    transformation: transformation,
    iv: iv,
  );

  /// Decrypts hexadecimal [hexCipherText] with AES and returns a UTF-8 string.
  static String aesDecryptHex(
    String hexCipherText,
    String key, {
    String? transformation,
    String? iv,
  }) => PureCrypto.aesDecryptHex(
    hexCipherText,
    key,
    transformation: transformation,
    iv: iv,
  );

  /// Coerces JS/Dart dynamic values into raw bytes.
  static Uint8List coerceBytes(Object? value, {String name = 'value'}) =>
      PureCrypto.coerceBytes(value, name: name);

  /// Decodes ciphertext passed as raw bytes, hexadecimal, or Base64.
  static Uint8List decodeCiphertextInput(
    Object? data, {
    required int blockSize,
  }) => PureCrypto.decodeCiphertextInput(data, blockSize: blockSize);

  /// Allocates a fresh 8-word SHA-256 initial hash state vector.
  static Uint32List newSha256State() => PureCrypto.newSha256State();

  /// Compresses one 64-byte big-endian message [block] into [state].
  static void compressSha256Block(
    Uint32List state,
    Uint8List block, [
    int offset = 0,
    Uint32List? scratch,
  ]) => PureCrypto.compressSha256Block(state, block, offset, scratch);

  /// Serializes an 8-word SHA-256 [state] vector into 32 big-endian bytes.
  static Uint8List encodeSha256StateBytes(Uint32List state) =>
      PureCrypto.encodeSha256StateBytes(state);
}
