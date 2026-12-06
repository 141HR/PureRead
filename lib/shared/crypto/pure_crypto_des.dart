part of 'pure_crypto.dart';

const List<int> _desIp = <int>[
  58, 50, 42, 34, 26, 18, 10, 2, 60, 52, 44, 36, 28, 20, 12, 4,
  62, 54, 46, 38, 30, 22, 14, 6, 64, 56, 48, 40, 32, 24, 16, 8,
  57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
  61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7,
];

const List<int> _desFp = <int>[
  40, 8, 48, 16, 56, 24, 64, 32, 39, 7, 47, 15, 55, 23, 63, 31,
  38, 6, 46, 14, 54, 22, 62, 30, 37, 5, 45, 13, 53, 21, 61, 29,
  36, 4, 44, 12, 52, 20, 60, 28, 35, 3, 43, 11, 51, 19, 59, 27,
  34, 2, 42, 10, 50, 18, 58, 26, 33, 1, 41, 9, 49, 17, 57, 25,
];

const List<int> _desE = <int>[
  32, 1, 2, 3, 4, 5, 4, 5, 6, 7, 8, 9,
  8, 9, 10, 11, 12, 13, 12, 13, 14, 15, 16, 17,
  16, 17, 18, 19, 20, 21, 20, 21, 22, 23, 24, 25,
  24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32, 1,
];

const List<int> _desP = <int>[
  16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10,
  2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25,
];

const List<int> _desPc1 = <int>[
  57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18,
  10, 2, 59, 51, 43, 35, 27, 19, 11, 3, 60, 52, 44, 36,
  63, 55, 47, 39, 31, 23, 15, 7, 62, 54, 46, 38, 30, 22,
  14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 28, 20, 12, 4,
];

const List<int> _desPc2 = <int>[
  14, 17, 11, 24, 1, 5, 3, 28, 15, 6, 21, 10,
  23, 19, 12, 4, 26, 8, 16, 7, 27, 20, 13, 2,
  41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48,
  44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32,
];

const List<int> _desKeyShifts = <int>[
  1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1,
];

const List<List<int>> _desSBoxes = <List<int>>[
  <int>[
    14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7,
    0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
    4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
    15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13,
  ],
  <int>[
    15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10,
    3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5,
    0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
    13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9,
  ],
  <int>[
    10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8,
    13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
    13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
    1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12,
  ],
  <int>[
    7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15,
    13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
    10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
    3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14,
  ],
  <int>[
    2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9,
    14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
    4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
    11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3,
  ],
  <int>[
    12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11,
    10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
    9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
    4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13,
  ],
  <int>[
    4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1,
    13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
    1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
    6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12,
  ],
  <int>[
    13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7,
    1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
    7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
    2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11,
  ],
];

Uint8List Function(Uint8List block) _buildDes3BlockCipher(
  Uint8List key, {
  required bool encrypt,
}) {
  final k1 = Uint8List.sublistView(key, 0, 8);
  final k2 = Uint8List.sublistView(key, 8, 16);
  final k3 = key.length >= 24 ? Uint8List.sublistView(key, 16, 24) : k1;
  final s1 = _desGenerateSubkeys(k1);
  final s2 = _desGenerateSubkeys(k2);
  final s3 = _desGenerateSubkeys(k3);
  return encrypt
      ? (block) => _desProcessBlock(
          _desProcessBlock(
            _desProcessBlock(block, s1, encrypt: true),
            s2,
            encrypt: false,
          ),
          s3,
          encrypt: true,
        )
      : (block) => _desProcessBlock(
          _desProcessBlock(
            _desProcessBlock(block, s3, encrypt: false),
            s2,
            encrypt: true,
          ),
          s1,
          encrypt: false,
        );
}

int _getByteBit1Based(Uint8List bytes, int bit1Based) {
  final idx = bit1Based - 1;
  return (bytes[idx >> 3] >>> (7 - (idx & 7))) & 1;
}

int _getIntBit1Based(int value, int bit1Based, int totalBits) {
  return (value >>> (totalBits - bit1Based)) & 1;
}

List<int> _desGenerateSubkeys(Uint8List key) {
  var c = 0;
  var d = 0;
  for (var i = 0; i < 28; i++) {
    c = (c << 1) | _getByteBit1Based(key, _desPc1[i]);
    d = (d << 1) | _getByteBit1Based(key, _desPc1[28 + i]);
  }

  final subkeys = List<int>.filled(16, 0);
  for (var round = 0; round < 16; round++) {
    final shift = _desKeyShifts[round];
    c = ((c << shift) | (c >>> (28 - shift))) & 0x0FFFFFFF;
    d = ((d << shift) | (d >>> (28 - shift))) & 0x0FFFFFFF;

    var subkey = 0;
    for (var i = 0; i < 48; i++) {
      final pos = _desPc2[i];
      final bit = pos <= 28
          ? _getIntBit1Based(c, pos, 28)
          : _getIntBit1Based(d, pos - 28, 28);
      subkey = (subkey << 1) | bit;
    }
    subkeys[round] = subkey;
  }
  return subkeys;
}

Uint8List _desProcessBlock(
  Uint8List block,
  List<int> subkeys, {
  required bool encrypt,
}) {
  var l = 0;
  var r = 0;
  for (var i = 0; i < 32; i++) {
    l = (l << 1) | _getByteBit1Based(block, _desIp[i]);
    r = (r << 1) | _getByteBit1Based(block, _desIp[32 + i]);
  }

  for (var round = 0; round < 16; round++) {
    final subkey = encrypt ? subkeys[round] : subkeys[15 - round];
    final nextL = r;
    final nextR = (l ^ _desFeistel(r, subkey)) & 0xFFFFFFFF;
    l = nextL;
    r = nextR;
  }

  // Final swap: (R16 || L16) before inverse initial permutation FP.
  final out = Uint8List(8);
  for (var i = 0; i < 64; i++) {
    final pos = _desFp[i];
    final bit = pos <= 32
        ? _getIntBit1Based(r, pos, 32)
        : _getIntBit1Based(l, pos - 32, 32);
    if (bit != 0) {
      out[i >> 3] |= 1 << (7 - (i & 7));
    }
  }
  return out;
}

int _desFeistel(int r, int subkey48) {
  var expanded = 0;
  for (var i = 0; i < 48; i++) {
    expanded = (expanded << 1) | _getIntBit1Based(r, _desE[i], 32);
  }
  final xored = expanded ^ subkey48;

  var sOut = 0;
  for (var box = 0; box < 8; box++) {
    final chunk = (xored >>> (42 - box * 6)) & 0x3F;
    final row = ((chunk & 0x20) >>> 4) | (chunk & 0x01);
    final col = (chunk >>> 1) & 0x0F;
    sOut = (sOut << 4) | _desSBoxes[box][row * 16 + col];
  }

  var pOut = 0;
  for (var i = 0; i < 32; i++) {
    pOut = (pOut << 1) | _getIntBit1Based(sOut, _desP[i], 32);
  }
  return pOut & 0xFFFFFFFF;
}
