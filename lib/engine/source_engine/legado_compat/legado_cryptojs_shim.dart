import 'dart:convert';

/// Handles JSON CDN-map `jsLib` declarations and provides an on-demand
/// pure-Dart-backed `CryptoJS` shim for QuickJS execution.
class LegadoCryptoJsShim {
  const LegadoCryptoJsShim._();

  /// Inspects [rawJsLib] for JSON CDN map syntax (`{"crypto": "https://..."}`)
  /// so QuickJS does not choke with a top-level object-block `SyntaxError`.
  static ({String sanitizedJsLib, bool requestsCryptoJs}) parseJsLib(
    String? rawJsLib,
  ) {
    final trimmed = rawJsLib?.trim() ?? '';
    if (trimmed.isEmpty) {
      return (sanitizedJsLib: '', requestsCryptoJs: false);
    }

    final lower = trimmed.toLowerCase();
    final mentionsCrypto =
        lower.contains('crypto-js') ||
        lower.contains('cryptojs') ||
        RegExp(r'["\x27]crypto["\x27]\s*:').hasMatch(lower);

    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map || decoded is List) {
          return (sanitizedJsLib: '', requestsCryptoJs: mentionsCrypto);
        }
      } on FormatException {
        // Not valid JSON; treat as JavaScript library code.
      }
    }

    return (
      sanitizedJsLib: trimmed,
      requestsCryptoJs:
          mentionsCrypto || RegExp(r'\bCryptoJS\b').hasMatch(trimmed),
    );
  }

  /// Returns `true` when [jsCode] or [sanitizedJsLib] uses `CryptoJS` or when
  /// the source manifest declared a CryptoJS CDN entry.
  static final RegExp _inlineCryptoJsPattern = RegExp(
    r'(?:\b(?:var|let|const)\s+CryptoJS\s*=|\bCryptoJS\s*=\s*CryptoJS\s*\|\||\bCryptoJS\.lib\.(?:BlockCipherMode|Base|WordArray|Cipher)\b)',
  );

  /// Returns `true` when [text] bundles its own inline CryptoJS core
  /// (e.g. `var CryptoJS = CryptoJS || (function ...)` or `CryptoJS.lib.BlockCipherMode`),
  /// so injecting our partial shim would break it via short-circuiting.
  static bool definesInlineCryptoJs(String text) =>
      _inlineCryptoJsPattern.hasMatch(text);

  /// Returns `true` when [jsCode] or [rawJsLib] uses `CryptoJS` (or the
  /// manifest requested a CryptoJS CDN) AND does not define an inline core.
  static bool needsShim({
    required String jsCode,
    String? rawJsLib,
  }) {
    final parsed = parseJsLib(rawJsLib);
    if (definesInlineCryptoJs(jsCode) ||
        definesInlineCryptoJs(parsed.sanitizedJsLib)) {
      return false;
    }
    return parsed.requestsCryptoJs ||
        RegExp(r'\bCryptoJS\b').hasMatch(jsCode) ||
        RegExp(r'\bCryptoJS\b').hasMatch(parsed.sanitizedJsLib);
  }

  /// Idempotent QuickJS prelude defining `globalThis.CryptoJS` backed by
  /// `host.*` pure-Dart crypto helpers.
  static const String jsPrelude = r'''
(function(g) {
  if (g.__legadoCryptoJsInstalled) return;
  g.__legadoCryptoJsInstalled = true;

  function bytesToWords(bytes) {
    const words = [];
    for (let i = 0; i < bytes.length; i++) {
      words[i >>> 2] |= (bytes[i] & 0xff) << (24 - (i % 4) * 8);
    }
    return words;
  }

  function wordsToBytes(words, sigBytes) {
    const len = typeof sigBytes === 'number' && sigBytes >= 0
      ? sigBytes
      : (Array.isArray(words) ? words.length * 4 : 0);
    const out = new Array(len);
    for (let i = 0; i < len; i++) {
      const w = (words && i >>> 2 < words.length) ? (words[i >>> 2] | 0) : 0;
      out[i] = (w >>> (24 - (i % 4) * 8)) & 0xff;
    }
    return out;
  }

  function coerceToBytes(val) {
    if (val == null) return [];
    if (typeof val === 'string') return host.strToBytes(val);
    if (Array.isArray(val)) return val.map(function(b) { return b & 0xff; });
    if (val && Array.isArray(val.words)) {
      return wordsToBytes(val.words, val.sigBytes);
    }
    if (val && typeof val.length === 'number') {
      const out = [];
      for (let i = 0; i < val.length; i++) out.push(val[i] & 0xff);
      return out;
    }
    return host.strToBytes(String(val));
  }

  class WordArray {
    constructor(words, sigBytes) {
      this.words = Array.isArray(words) ? words.slice() : [];
      this.sigBytes = typeof sigBytes === 'number'
        ? sigBytes
        : this.words.length * 4;
    }
    toString(encoder) {
      if (encoder && typeof encoder.stringify === 'function') {
        return encoder.stringify(this);
      }
      return CryptoJS.enc.Hex.stringify(this);
    }
    clone() {
      return new WordArray(this.words, this.sigBytes);
    }
    concat(other) {
      const merged = coerceToBytes(this).concat(coerceToBytes(other));
      return makeWordArrayFromBytes(merged);
    }
  }

  function makeWordArrayFromBytes(bytes) {
    return new WordArray(bytesToWords(bytes), bytes.length);
  }

  const enc = {
    Utf8: {
      parse: function(str) {
        return makeWordArrayFromBytes(host.strToBytes(str == null ? '' : String(str)));
      },
      stringify: function(wa) {
        return host.bytesToUtf8(coerceToBytes(wa));
      }
    },
    Latin1: {
      parse: function(str) {
        return makeWordArrayFromBytes(host.strToBytes(str == null ? '' : String(str), 'latin1'));
      },
      stringify: function(wa) {
        return host.bytesToUtf8(coerceToBytes(wa), 'latin1');
      }
    },
    Base64: {
      parse: function(str) {
        return makeWordArrayFromBytes(host.base64DecodeBytes(str == null ? '' : String(str)));
      },
      stringify: function(wa) {
        return host.bytesToBase64(coerceToBytes(wa));
      }
    },
    Hex: {
      parse: function(str) {
        return makeWordArrayFromBytes(host.hexDecodeBytes(str == null ? '' : String(str)));
      },
      stringify: function(wa) {
        return host.hexEncode(coerceToBytes(wa));
      }
    }
  };

  const mode = {
    CBC: 'CBC',
    ECB: 'ECB'
  };

  const pad = {
    Pkcs7: 'PKCS7Padding',
    Pkcs5: 'PKCS5Padding',
    ZeroPadding: 'ZeroPadding',
    NoPadding: 'NoPadding'
  };

  const format = {
    Hex: {
      stringify: function(cp) {
        return enc.Hex.stringify(cp && cp.ciphertext ? cp.ciphertext : cp);
      },
      parse: function(str) {
        return { ciphertext: enc.Hex.parse(str) };
      }
    },
    OpenSSL: {
      stringify: function(cp) {
        return enc.Base64.stringify(cp && cp.ciphertext ? cp.ciphertext : cp);
      },
      parse: function(str) {
        return { ciphertext: enc.Base64.parse(str) };
      }
    }
  };

  function makeCipher(algo) {
    return {
      encrypt: function(message, key, cfg) {
        const opts = cfg && typeof cfg === 'object' ? cfg : {};
        const ivBytes = opts.iv != null ? coerceToBytes(opts.iv) : null;
        const m = opts.mode || (ivBytes && ivBytes.length > 0 ? mode.CBC : mode.ECB);
        const p = opts.padding || pad.Pkcs7;
        const transformation = algo + '/' + m + '/' + p;
        const keyBytes = coerceToBytes(key);
        const dataBytes = coerceToBytes(message);
        const cipherBytes = host.symmetricCrypto(
          'encrypt',
          transformation,
          keyBytes,
          ivBytes,
          dataBytes
        );
        const ctWa = makeWordArrayFromBytes(cipherBytes);
        return {
          ciphertext: ctWa,
          key: key,
          iv: opts.iv,
          salt: null,
          formatter: opts.format || format.OpenSSL,
          toString: function(fmt) {
            const chosen = (fmt && typeof fmt.stringify === 'function')
              ? fmt
              : (opts.format && typeof opts.format.stringify === 'function' ? opts.format : null);
            if (chosen) {
              return chosen.stringify(this);
            }
            return enc.Base64.stringify(this.ciphertext);
          }
        };
      },
      decrypt: function(ciphertext, key, cfg) {
        const opts = cfg && typeof cfg === 'object' ? cfg : {};
        const ivBytes = opts.iv != null ? coerceToBytes(opts.iv) : null;
        const m = opts.mode || (ivBytes && ivBytes.length > 0 ? mode.CBC : mode.ECB);
        const p = opts.padding || pad.Pkcs7;
        const transformation = algo + '/' + m + '/' + p;
        const keyBytes = coerceToBytes(key);
        let cipherBytes;
        if (typeof ciphertext === 'string') {
          if (opts.format && typeof opts.format.parse === 'function') {
            const parsed = opts.format.parse(ciphertext);
            cipherBytes = parsed && parsed.ciphertext != null
              ? coerceToBytes(parsed.ciphertext)
              : coerceToBytes(parsed);
          } else {
            cipherBytes = host.base64DecodeBytes(ciphertext);
          }
        } else if (ciphertext && ciphertext.ciphertext != null) {
          cipherBytes = coerceToBytes(ciphertext.ciphertext);
        } else {
          cipherBytes = coerceToBytes(ciphertext);
        }
        const plainBytes = host.symmetricCrypto(
          'decrypt',
          transformation,
          keyBytes,
          ivBytes,
          cipherBytes
        );
        return makeWordArrayFromBytes(plainBytes);
      }
    };
  }

  function makeHash(algo) {
    return function(message) {
      return makeWordArrayFromBytes(host.digestBytes(coerceToBytes(message), algo));
    };
  }

  function makeHmac(algo) {
    return function(message, key) {
      return makeWordArrayFromBytes(
        host.hmacBytes(coerceToBytes(message), coerceToBytes(key), algo)
      );
    };
  }

  const CryptoJS = {
    lib: {
      WordArray: {
        create: function(words, sigBytes) {
          return new WordArray(words, sigBytes);
        }
      }
    },
    enc: enc,
    mode: mode,
    pad: pad,
    format: format,
    AES: makeCipher('AES'),
    DES: makeCipher('DES'),
    TripleDES: makeCipher('DESede'),
    MD5: makeHash('MD5'),
    SHA1: makeHash('SHA-1'),
    SHA256: makeHash('SHA-256'),
    SHA512: makeHash('SHA-512'),
    HmacMD5: makeHmac('HmacMD5'),
    HmacSHA1: makeHmac('HmacSHA1'),
    HmacSHA256: makeHmac('HmacSHA256'),
    HmacSHA512: makeHmac('HmacSHA512')
  };

  if (typeof g.CryptoJS === 'undefined') {
    g.CryptoJS = CryptoJS;
  }
})(globalThis);
''';
}
