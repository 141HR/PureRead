part of 'pure_crypto.dart';

enum _DigestAlgorithm {
  md5(64),
  sha1(64),
  sha256(64),
  sha512(128);

  final int blockSize;
  const _DigestAlgorithm(this.blockSize);
}

const List<int> _md5Shifts = <int>[
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
];

const List<int> _md5K = <int>[
  0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee,
  0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
  0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be,
  0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
  0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa,
  0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
  0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed,
  0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
  0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c,
  0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
  0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05,
  0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
  0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039,
  0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
  0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
  0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
];

const List<int> _sha256Init = <int>[
  0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
  0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
];

const List<int> _sha256Constants = <int>[
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
  0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
  0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
  0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
  0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
  0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
  0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
  0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
  0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

Uint8List _md5BytesImpl(List<int> bytes) {
  final msgLen = bytes.length;
  final bitLen = msgLen * 8;
  final rem = (msgLen + 9) % 64;
  final padLen = rem == 0 ? 0 : 64 - rem;
  final totalLen = msgLen + 9 + padLen;

  final padded = Uint8List(totalLen);
  padded.setRange(0, msgLen, bytes);
  padded[msgLen] = 0x80;

  for (var i = 0; i < 8; i++) {
    padded[totalLen - 8 + i] = (bitLen >>> (8 * i)) & 0xFF;
  }

  var a0 = 0x67452301;
  var b0 = 0xefcdab89;
  var c0 = 0x98badcfe;
  var d0 = 0x10325476;

  final words = Uint32List(16);
  for (var offset = 0; offset < totalLen; offset += 64) {
    for (var i = 0; i < 16; i++) {
      final j = offset + i * 4;
      words[i] =
          padded[j] |
          (padded[j + 1] << 8) |
          (padded[j + 2] << 16) |
          (padded[j + 3] << 24);
    }

    var a = a0;
    var b = b0;
    var c = c0;
    var d = d0;

    for (var i = 0; i < 64; i++) {
      int f;
      int g;
      if (i < 16) {
        f = (b & c) | ((~b) & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | ((~d) & c);
        g = (5 * i + 1) & 15;
      } else if (i < 48) {
        f = b ^ c ^ d;
        g = (3 * i + 5) & 15;
      } else {
        f = c ^ (b | (~d));
        g = (7 * i) & 15;
      }

      f &= 0xFFFFFFFF;
      final temp = (a + f + _md5K[i] + words[g]) & 0xFFFFFFFF;
      a = d;
      d = c;
      c = b;
      b = (b + _rotl32(temp, _md5Shifts[i])) & 0xFFFFFFFF;
    }

    a0 = (a0 + a) & 0xFFFFFFFF;
    b0 = (b0 + b) & 0xFFFFFFFF;
    c0 = (c0 + c) & 0xFFFFFFFF;
    d0 = (d0 + d) & 0xFFFFFFFF;
  }

  final digest = Uint8List(16);
  _writeUint32Le(digest, 0, a0);
  _writeUint32Le(digest, 4, b0);
  _writeUint32Le(digest, 8, c0);
  _writeUint32Le(digest, 12, d0);
  return digest;
}

Uint8List _hmacBytesImpl(List<int> data, List<int> key, String algorithm) {
  final algo = _parseHmacAlgorithm(algorithm);
  final blockSize = algo.blockSize;
  final keyBytes = key.length > blockSize
      ? _digestByAlgorithm(key, algo)
      : key;

  final paddedKey = Uint8List(blockSize);
  paddedKey.setRange(0, keyBytes.length, keyBytes);

  final inner = Uint8List(blockSize + data.length);
  for (var i = 0; i < blockSize; i++) {
    inner[i] = paddedKey[i] ^ 0x36;
  }
  inner.setRange(blockSize, inner.length, data);
  final innerHash = _digestByAlgorithm(inner, algo);

  final outer = Uint8List(blockSize + innerHash.length);
  for (var i = 0; i < blockSize; i++) {
    outer[i] = paddedKey[i] ^ 0x5c;
  }
  outer.setRange(blockSize, outer.length, innerHash);
  return _digestByAlgorithm(outer, algo);
}

_DigestAlgorithm _parseDigestAlgorithm(String algorithm) {
  switch (algorithm.trim().toUpperCase()) {
    case 'MD5':
      return _DigestAlgorithm.md5;
    case 'SHA-1':
    case 'SHA1':
      return _DigestAlgorithm.sha1;
    case 'SHA-256':
    case 'SHA256':
      return _DigestAlgorithm.sha256;
    case 'SHA-512':
    case 'SHA512':
      return _DigestAlgorithm.sha512;
    default:
      throw ArgumentError.value(
        algorithm,
        'algorithm',
        'Unsupported digest algorithm "$algorithm". Expected MD5, SHA-1, SHA-256, or SHA-512.',
      );
  }
}

_DigestAlgorithm _parseHmacAlgorithm(String algorithm) {
  switch (algorithm.trim().toUpperCase()) {
    case 'HMACMD5':
    case 'HMAC-MD5':
    case 'HMAC_MD5':
      return _DigestAlgorithm.md5;
    case 'HMACSHA1':
    case 'HMAC-SHA1':
    case 'HMAC_SHA1':
    case 'HMACSHA-1':
    case 'HMAC-SHA-1':
      return _DigestAlgorithm.sha1;
    case 'HMACSHA256':
    case 'HMAC-SHA256':
    case 'HMAC_SHA256':
    case 'HMACSHA-256':
    case 'HMAC-SHA-256':
      return _DigestAlgorithm.sha256;
    case 'HMACSHA512':
    case 'HMAC-SHA512':
    case 'HMAC_SHA512':
    case 'HMACSHA-512':
    case 'HMAC-SHA-512':
      return _DigestAlgorithm.sha512;
    default:
      throw ArgumentError.value(
        algorithm,
        'algorithm',
        'Unsupported HMAC algorithm "$algorithm". Expected HmacMD5, HmacSHA1, HmacSHA256, or HmacSHA512.',
      );
  }
}

Uint8List _digestByAlgorithm(List<int> bytes, _DigestAlgorithm algorithm) {
  return switch (algorithm) {
    _DigestAlgorithm.md5 => _md5BytesImpl(bytes),
    _DigestAlgorithm.sha1 => _sha1Bytes(bytes),
    _DigestAlgorithm.sha256 => _sha256Bytes(bytes),
    _DigestAlgorithm.sha512 => _sha512Bytes(bytes),
  };
}

Uint8List _padMessageBigEndian(List<int> bytes, int blockSize) {
  final msgLen = bytes.length;
  final lenFieldBytes = blockSize == 128 ? 16 : 8;
  final minTail = 1 + lenFieldBytes;
  final rem = (msgLen + minTail) % blockSize;
  final padZeros = rem == 0 ? 0 : blockSize - rem;
  final totalLen = msgLen + minTail + padZeros;

  final padded = Uint8List(totalLen);
  padded.setRange(0, msgLen, bytes);
  padded[msgLen] = 0x80;

  final lowBits = msgLen << 3;
  final highBits = msgLen >>> 61;
  if (lenFieldBytes == 16) {
    _writeUint64Be(padded, totalLen - 16, highBits);
    _writeUint64Be(padded, totalLen - 8, lowBits);
  } else {
    _writeUint64Be(padded, totalLen - 8, lowBits);
  }
  return padded;
}

Uint8List _sha1Bytes(List<int> bytes) {
  final padded = _padMessageBigEndian(bytes, 64);
  var h0 = 0x67452301;
  var h1 = 0xefcdab89;
  var h2 = 0x98badcfe;
  var h3 = 0x10325476;
  var h4 = 0xc3d2e1f0;

  final w = Uint32List(80);
  for (var offset = 0; offset < padded.length; offset += 64) {
    for (var t = 0; t < 16; t++) {
      w[t] = _readUint32Be(padded, offset + t * 4);
    }
    for (var t = 16; t < 80; t++) {
      w[t] = _rotl32(w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16], 1);
    }

    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;

    for (var t = 0; t < 80; t++) {
      final int f;
      final int k;
      if (t < 20) {
        f = (b & c) | ((~b) & d);
        k = 0x5a827999;
      } else if (t < 40) {
        f = b ^ c ^ d;
        k = 0x6ed9eba1;
      } else if (t < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8f1bbcdc;
      } else {
        f = b ^ c ^ d;
        k = 0xca62c1d6;
      }
      final temp =
          (_rotl32(a, 5) + (f & 0xFFFFFFFF) + e + k + w[t]) & 0xFFFFFFFF;
      e = d;
      d = c;
      c = _rotl32(b, 30);
      b = a;
      a = temp;
    }

    h0 = (h0 + a) & 0xFFFFFFFF;
    h1 = (h1 + b) & 0xFFFFFFFF;
    h2 = (h2 + c) & 0xFFFFFFFF;
    h3 = (h3 + d) & 0xFFFFFFFF;
    h4 = (h4 + e) & 0xFFFFFFFF;
  }

  final digest = Uint8List(20);
  _writeUint32Be(digest, 0, h0);
  _writeUint32Be(digest, 4, h1);
  _writeUint32Be(digest, 8, h2);
  _writeUint32Be(digest, 12, h3);
  _writeUint32Be(digest, 16, h4);
  return digest;
}

void _compressSha256BlockImpl(
  Uint32List state,
  Uint8List block, [
  int offset = 0,
  Uint32List? scratch,
]) {
  final w = scratch ?? Uint32List(64);
  for (var t = 0; t < 16; t++) {
    w[t] = _readUint32Be(block, offset + t * 4);
  }
  for (var t = 16; t < 64; t++) {
    final s0 =
        _rotr32(w[t - 15], 7) ^ _rotr32(w[t - 15], 18) ^ (w[t - 15] >>> 3);
    final s1 =
        _rotr32(w[t - 2], 17) ^ _rotr32(w[t - 2], 19) ^ (w[t - 2] >>> 10);
    w[t] = (w[t - 16] + s0 + w[t - 7] + s1) & 0xFFFFFFFF;
  }

  var a = state[0];
  var b = state[1];
  var c = state[2];
  var d = state[3];
  var e = state[4];
  var f = state[5];
  var g = state[6];
  var h = state[7];

  for (var t = 0; t < 64; t++) {
    final sum1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
    final ch = (e & f) ^ ((~e) & g);
    final temp1 =
        (h + sum1 + (ch & 0xFFFFFFFF) + _sha256Constants[t] + w[t]) &
        0xFFFFFFFF;
    final sum0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
    final maj = (a & b) ^ (a & c) ^ (b & c);
    final temp2 = (sum0 + (maj & 0xFFFFFFFF)) & 0xFFFFFFFF;

    h = g;
    g = f;
    f = e;
    e = (d + temp1) & 0xFFFFFFFF;
    d = c;
    c = b;
    b = a;
    a = (temp1 + temp2) & 0xFFFFFFFF;
  }

  state[0] = (state[0] + a) & 0xFFFFFFFF;
  state[1] = (state[1] + b) & 0xFFFFFFFF;
  state[2] = (state[2] + c) & 0xFFFFFFFF;
  state[3] = (state[3] + d) & 0xFFFFFFFF;
  state[4] = (state[4] + e) & 0xFFFFFFFF;
  state[5] = (state[5] + f) & 0xFFFFFFFF;
  state[6] = (state[6] + g) & 0xFFFFFFFF;
  state[7] = (state[7] + h) & 0xFFFFFFFF;
}

Uint8List _encodeSha256StateBytesImpl(Uint32List state) {
  final digest = Uint8List(32);
  for (var i = 0; i < 8; i++) {
    _writeUint32Be(digest, i * 4, state[i]);
  }
  return digest;
}

Uint8List _sha256Bytes(List<int> bytes) {
  final padded = _padMessageBigEndian(bytes, 64);
  final state = PureCrypto.newSha256State();
  final w = Uint32List(64);

  for (var offset = 0; offset < padded.length; offset += 64) {
    _compressSha256BlockImpl(state, padded, offset, w);
  }

  return _encodeSha256StateBytesImpl(state);
}

final List<int> _sha512Constants = _computeSha512Constants();

List<int> _computeSha512Constants() {
  final constants = List<int>.filled(80, 0);
  final three = BigInt.from(3);
  var count = 0;
  var candidate = 2;
  while (count < 80) {
    var isPrime = true;
    for (var d = 2; d * d <= candidate; d++) {
      if (candidate % d == 0) {
        isPrime = false;
        break;
      }
    }
    if (isPrime) {
      var intPart = 1;
      while ((intPart + 1) * (intPart + 1) * (intPart + 1) <= candidate) {
        intPart++;
      }
      final scaled = BigInt.from(candidate) << 192;
      var x = BigInt.from(intPart + 1) << 64;
      while (true) {
        final next = ((x * BigInt.two) + (scaled ~/ (x * x))) ~/ three;
        if (next >= x) break;
        x = next;
      }
      final frac = x - (BigInt.from(intPart) << 64);
      constants[count++] = frac.toSigned(64).toInt();
    }
    candidate++;
  }
  return List<int>.unmodifiable(constants);
}

Uint8List _sha512Bytes(List<int> bytes) {
  final padded = _padMessageBigEndian(bytes, 128);
  final state = <int>[
    0x6a09e667f3bcc908,
    0xbb67ae8584caa73b,
    0x3c6ef372fe94f82b,
    0xa54ff53a5f1d36f1,
    0x510e527fade682d1,
    0x9b05688c2b3e6c1f,
    0x1f83d9abfb41bd6b,
    0x5be0cd19137e2179,
  ];
  final w = List<int>.filled(80, 0);
  final kTable = _sha512Constants;

  for (var offset = 0; offset < padded.length; offset += 128) {
    for (var t = 0; t < 16; t++) {
      w[t] = _readUint64Be(padded, offset + t * 8);
    }
    for (var t = 16; t < 80; t++) {
      final s0 =
          _rotr64(w[t - 15], 1) ^ _rotr64(w[t - 15], 8) ^ (w[t - 15] >>> 7);
      final s1 =
          _rotr64(w[t - 2], 19) ^ _rotr64(w[t - 2], 61) ^ (w[t - 2] >>> 6);
      w[t] = w[t - 16] + s0 + w[t - 7] + s1;
    }

    var a = state[0];
    var b = state[1];
    var c = state[2];
    var d = state[3];
    var e = state[4];
    var f = state[5];
    var g = state[6];
    var h = state[7];

    for (var t = 0; t < 80; t++) {
      final sum1 = _rotr64(e, 14) ^ _rotr64(e, 18) ^ _rotr64(e, 41);
      final ch = (e & f) ^ ((~e) & g);
      final temp1 = h + sum1 + ch + kTable[t] + w[t];
      final sum0 = _rotr64(a, 28) ^ _rotr64(a, 34) ^ _rotr64(a, 39);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = sum0 + maj;

      h = g;
      g = f;
      f = e;
      e = d + temp1;
      d = c;
      c = b;
      b = a;
      a = temp1 + temp2;
    }

    state[0] += a;
    state[1] += b;
    state[2] += c;
    state[3] += d;
    state[4] += e;
    state[5] += f;
    state[6] += g;
    state[7] += h;
  }

  final digest = Uint8List(64);
  for (var i = 0; i < 8; i++) {
    _writeUint64Be(digest, i * 8, state[i]);
  }
  return digest;
}

int _rotl32(int value, int shift) {
  final v = value & 0xFFFFFFFF;
  return ((v << shift) | (v >>> (32 - shift))) & 0xFFFFFFFF;
}

int _rotr32(int value, int shift) {
  final v = value & 0xFFFFFFFF;
  return ((v >>> shift) | (v << (32 - shift))) & 0xFFFFFFFF;
}

int _rotr64(int value, int shift) =>
    (value >>> shift) | (value << (64 - shift));

int _readUint32Be(Uint8List bytes, int offset) {
  return ((bytes[offset] & 0xFF) << 24) |
      ((bytes[offset + 1] & 0xFF) << 16) |
      ((bytes[offset + 2] & 0xFF) << 8) |
      (bytes[offset + 3] & 0xFF);
}

void _writeUint32Be(Uint8List out, int offset, int value) {
  out[offset] = (value >>> 24) & 0xFF;
  out[offset + 1] = (value >>> 16) & 0xFF;
  out[offset + 2] = (value >>> 8) & 0xFF;
  out[offset + 3] = value & 0xFF;
}

int _readUint64Be(Uint8List bytes, int offset) {
  return ((bytes[offset] & 0xFF) << 56) |
      ((bytes[offset + 1] & 0xFF) << 48) |
      ((bytes[offset + 2] & 0xFF) << 40) |
      ((bytes[offset + 3] & 0xFF) << 32) |
      ((bytes[offset + 4] & 0xFF) << 24) |
      ((bytes[offset + 5] & 0xFF) << 16) |
      ((bytes[offset + 6] & 0xFF) << 8) |
      (bytes[offset + 7] & 0xFF);
}

void _writeUint64Be(Uint8List out, int offset, int value) {
  out[offset] = (value >>> 56) & 0xFF;
  out[offset + 1] = (value >>> 48) & 0xFF;
  out[offset + 2] = (value >>> 40) & 0xFF;
  out[offset + 3] = (value >>> 32) & 0xFF;
  out[offset + 4] = (value >>> 24) & 0xFF;
  out[offset + 5] = (value >>> 16) & 0xFF;
  out[offset + 6] = (value >>> 8) & 0xFF;
  out[offset + 7] = value & 0xFF;
}

void _writeUint32Le(Uint8List out, int offset, int value) {
  out[offset] = value & 0xFF;
  out[offset + 1] = (value >>> 8) & 0xFF;
  out[offset + 2] = (value >>> 16) & 0xFF;
  out[offset + 3] = (value >>> 24) & 0xFF;
}
