/// On-demand pure-Dart-backed safe Rhino compatibility prelude for QuickJS.
///
/// Emulates ONLY the approved safe Rhino subset:
/// - `JavaImporter` & `importPackage` (+ safe `importClass`)
/// - `javax.crypto.{Cipher, SecretKeyFactory}`
/// - `javax.crypto.spec.{SecretKeySpec, DESKeySpec, DESedeKeySpec, IvParameterSpec}`
/// - `java.util.{Base64, Arrays}`
/// - `android.util.Base64`
/// - `android.text.TextUtils`
/// - `java.lang.{String, System.{currentTimeMillis, err.println}, Thread.sleep}`
/// - `cn.hutool.core.util.ZipUtil.unGzip` (+ `gzip`)
/// - `cn.hutool.crypto.digest.DigestUtil.md5` (+ `md5Hex`, `sha*`)
class LegadoRhinoCompatPrelude {
  const LegadoRhinoCompatPrelude._();

  static final RegExp _detectPattern = RegExp(
    r'(?:\bJavaImporter\b|\bimportPackage\b|\bjavax\.crypto\b|\bjava\.util\.(?:Base64|Arrays)\b|\bjava\.lang\.(?:String|System|Thread)\b|\bandroid\.util\.Base64\b|\bandroid\.text\.TextUtils\b|\bcn\.hutool\.(?:core\.util\.ZipUtil|crypto\.digest\.DigestUtil)\b|\bThread\.sleep\b|\bPackages\.(?:javax\.crypto|java\.(?:lang|util)|android\.(?:util|text)|cn\.hutool))',
  );

  /// Returns `true` when [code] references any supported Rhino API.
  static bool needsPrelude(String code) => _detectPattern.hasMatch(code);

  /// Idempotent QuickJS prelude installing `Packages.*`, namespace objects,
  /// `JavaImporter`, and `importPackage`.
  static const String jsPrelude = r'''
(function(g) {
  if (g.__legadoRhinoInstalled) return;
  g.__legadoRhinoInstalled = true;

  const OrigString = g.String;

  if (!Object.prototype.hasOwnProperty.call(OrigString.prototype, 'getBytes')) {
    Object.defineProperty(OrigString.prototype, 'getBytes', {
      value: function(charset) {
        return host.strToBytes(
          OrigString(this),
          charset == null ? '' : OrigString(charset)
        );
      },
      enumerable: false,
      configurable: true,
      writable: true
    });
  }

  function coerceByteList(val) {
    if (val == null) return [];
    if (typeof val === 'string' || val instanceof OrigString) {
      return host.strToBytes(OrigString(val));
    }
    if (Array.isArray(val)) {
      const out = new Array(val.length);
      for (let i = 0; i < val.length; i++) out[i] = val[i] & 0xff;
      return out;
    }
    if (val && typeof val.length === 'number') {
      const out = new Array(val.length);
      for (let i = 0; i < val.length; i++) out[i] = val[i] & 0xff;
      return out;
    }
    if (val && typeof val.getEncoded === 'function') {
      return coerceByteList(val.getEncoded());
    }
    if (val && Array.isArray(val.__keyBytes)) return val.__keyBytes.slice();
    if (val && Array.isArray(val.__ivBytes)) return val.__ivBytes.slice();
    return host.strToBytes(OrigString(val));
  }

  function isByteArrayLike(val) {
    if (val == null || typeof val === 'string' || val instanceof OrigString) {
      return false;
    }
    if (Array.isArray(val)) return true;
    return typeof ArrayBuffer !== 'undefined' && ArrayBuffer.isView(val);
  }

  // java.lang.String callable + constructible
  function JavaString(arg, offsetOrCharset, length, charset) {
    let strVal;
    if (arguments.length === 0) {
      strVal = '';
    } else if (isByteArrayLike(arg)) {
      let bytes = coerceByteList(arg);
      let cs = '';
      if (arguments.length >= 3 && typeof offsetOrCharset === 'number' && typeof length === 'number') {
        const off = Math.max(0, offsetOrCharset | 0);
        const len = Math.max(0, length | 0);
        bytes = bytes.slice(off, off + len);
        cs = charset == null ? '' : OrigString(charset);
      } else if (arguments.length >= 2) {
        cs = offsetOrCharset == null ? '' : OrigString(offsetOrCharset);
      }
      strVal = host.bytesToUtf8(bytes, cs);
    } else {
      strVal = OrigString(arg);
    }
    if (new.target) {
      const boxed = new OrigString(strVal);
      Object.defineProperty(boxed, 'toJSON', {
        value: function(key) {
          if (key === '') return { __pureReadOuterHtml: OrigString(this) };
          return OrigString(this);
        },
        enumerable: false,
        configurable: true,
        writable: true
      });
      return boxed;
    }
    return strVal;
  }
  JavaString.valueOf = function(v) {
    return OrigString(v);
  };
  JavaString.__importName = 'String';

  const System = {
    currentTimeMillis: function() {
      return Date.now();
    },
    err: {
      println: function(msg) {
        host.log('[System.err] ' + (msg == null ? 'null' : OrigString(msg)));
      },
      print: function(msg) {
        host.log('[System.err] ' + (msg == null ? 'null' : OrigString(msg)));
      }
    },
    out: {
      println: function(msg) {
        host.log(msg == null ? 'null' : OrigString(msg));
      },
      print: function(msg) {
        host.log(msg == null ? 'null' : OrigString(msg));
      }
    }
  };
  System.__importName = 'System';

  const Thread = {
    sleep: function(ms) {
      const n = Number(ms);
      if (typeof host.__safeSleep === 'function') {
        return host.__safeSleep(Number.isFinite(n) ? n : 0);
      }
      return Promise.resolve();
    }
  };
  Thread.__importName = 'Thread';

  // javax.crypto.spec.*
  function SecretKeySpec(keyBytes, offsetOrAlgo, len, algo) {
    let bytes = coerceByteList(keyBytes);
    let resolvedAlgo;
    if (arguments.length >= 4) {
      const off = Number(offsetOrAlgo) || 0;
      const count = Number(len) || 0;
      bytes = bytes.slice(off, off + count);
      resolvedAlgo = OrigString(algo == null ? 'AES' : algo);
    } else {
      resolvedAlgo = OrigString(offsetOrAlgo == null ? 'AES' : offsetOrAlgo);
    }
    const inst = {
      __keyBytes: bytes,
      __algo: resolvedAlgo,
      getEncoded: function() { return bytes.slice(); },
      getAlgorithm: function() { return resolvedAlgo; },
      getFormat: function() { return 'RAW'; }
    };
    return inst;
  }
  SecretKeySpec.__importName = 'SecretKeySpec';

  function DESKeySpec(keyBytes, offset) {
    const raw = coerceByteList(keyBytes);
    const off = Number(offset) || 0;
    const sliced = raw.slice(off, off + 8);
    return {
      __keyBytes: sliced,
      __algo: 'DES',
      getKey: function() { return sliced.slice(); },
      getEncoded: function() { return sliced.slice(); },
      getAlgorithm: function() { return 'DES'; }
    };
  }
  DESKeySpec.__importName = 'DESKeySpec';

  function DESedeKeySpec(keyBytes, offset) {
    const raw = coerceByteList(keyBytes);
    const off = Number(offset) || 0;
    const sliced = raw.slice(off, off + 24);
    return {
      __keyBytes: sliced,
      __algo: 'DESede',
      getKey: function() { return sliced.slice(); },
      getEncoded: function() { return sliced.slice(); },
      getAlgorithm: function() { return 'DESede'; }
    };
  }
  DESedeKeySpec.__importName = 'DESedeKeySpec';

  function IvParameterSpec(ivBytes, offset, len) {
    let raw = coerceByteList(ivBytes);
    if (arguments.length >= 3) {
      const off = Number(offset) || 0;
      const count = Number(len) || 0;
      raw = raw.slice(off, off + count);
    }
    return {
      __ivBytes: raw,
      getIV: function() { return raw.slice(); }
    };
  }
  IvParameterSpec.__importName = 'IvParameterSpec';

  function normalizeCipherTransform(raw, hasIv) {
    const s = OrigString(raw || 'AES/ECB/PKCS5Padding').trim();
    const upper = s.toUpperCase();
    const parts = upper.split('/');
    let algo = parts[0] || 'AES';
    if (algo === 'TRIPLE_DES' || algo === 'TRIPLEDES' || algo === '3DES') {
      algo = 'DESede';
    } else if (algo === 'DESEDE') {
      algo = 'DESede';
    }
    let mode = parts.length >= 2 && parts[1] ? parts[1] : (hasIv ? 'CBC' : 'ECB');
    let pad = parts.length >= 3 && parts[2] ? parts[2] : 'PKCS5Padding';
    if (pad === 'ZEROBYTEPADDING' || pad === 'ZEROS' || pad === 'ZEROSPADDING') {
      pad = 'ZeroPadding';
    } else if (pad === 'NOPADDING' || pad === 'NONE') {
      pad = 'NoPadding';
    } else if (pad === 'PKCS7PADDING' || pad === 'PKCS7') {
      pad = 'PKCS7Padding';
    } else if (pad === 'PKCS5PADDING' || pad === 'PKCS5') {
      pad = 'PKCS5Padding';
    }
    return algo + '/' + mode + '/' + pad;
  }

  const Cipher = {
    ENCRYPT_MODE: 1,
    DECRYPT_MODE: 2,
    WRAP_MODE: 3,
    UNWRAP_MODE: 4,
    getInstance: function(transformation) {
      let _mode = 1;
      let _key = [];
      let _iv = null;
      return {
        init: function(opmode, key, params) {
          _mode = Number(opmode) === 2 ? 2 : 1;
          _key = (key && Array.isArray(key.__keyBytes))
            ? key.__keyBytes.slice()
            : coerceByteList(key);
          if (params != null) {
            _iv = (params && Array.isArray(params.__ivBytes))
              ? params.__ivBytes.slice()
              : coerceByteList(params);
          } else {
            _iv = null;
          }
        },
        doFinal: function(input, inputOffset, inputLen) {
          let dataBytes;
          if (input == null) {
            dataBytes = [];
          } else {
            dataBytes = coerceByteList(input);
            if (arguments.length >= 3 && typeof inputOffset === 'number' && typeof inputLen === 'number') {
              const off = Math.max(0, inputOffset | 0);
              const len = Math.max(0, inputLen | 0);
              dataBytes = dataBytes.slice(off, off + len);
            } else if (arguments.length === 2 && typeof inputOffset === 'number') {
              dataBytes = dataBytes.slice(Math.max(0, inputOffset | 0));
            }
          }
          const hasIv = _iv != null && _iv.length > 0;
          const xform = normalizeCipherTransform(transformation, hasIv);
          return host.symmetricCrypto(
            _mode === 2 ? 'decrypt' : 'encrypt',
            xform,
            _key,
            _iv,
            dataBytes
          );
        }
      };
    }
  };
  Cipher.__importName = 'Cipher';

  const SecretKeyFactory = {
    getInstance: function(algo) {
      const _algo = OrigString(algo || 'DES');
      return {
        generateSecret: function(keySpec) {
          const bytes = coerceByteList(keySpec);
          return {
            __keyBytes: bytes,
            __algo: _algo,
            getEncoded: function() { return bytes.slice(); },
            getAlgorithm: function() { return _algo; },
            getFormat: function() { return 'RAW'; }
          };
        }
      };
    }
  };
  SecretKeyFactory.__importName = 'SecretKeyFactory';

  // java.util.Base64
  function makeJavaEncoder(urlSafe, noPadding) {
    return {
      encodeToString: function(bytes) {
        let b64 = host.bytesToBase64(coerceByteList(bytes));
        if (urlSafe) {
          b64 = b64.replace(/\+/g, '-').replace(/\//g, '_');
        }
        if (noPadding) {
          b64 = b64.replace(/=+$/, '');
        }
        return b64;
      },
      encode: function(bytes) {
        return host.strToBytes(this.encodeToString(bytes));
      },
      withoutPadding: function() {
        return makeJavaEncoder(urlSafe, true);
      }
    };
  }
  const JavaBase64 = {
    getEncoder: function() { return makeJavaEncoder(false, false); },
    getUrlEncoder: function() { return makeJavaEncoder(true, false); },
    getMimeEncoder: function() { return makeJavaEncoder(false, false); },
    getDecoder: function() {
      return {
        decode: function(input) {
          const str = typeof input === 'string'
            ? input
            : host.bytesToUtf8(coerceByteList(input));
          return host.base64DecodeBytes(str);
        }
      };
    },
    getUrlDecoder: function() { return this.getDecoder(); },
    getMimeDecoder: function() { return this.getDecoder(); }
  };
  JavaBase64.__importName = 'Base64';

  // java.util.Arrays
  const Arrays = {
    copyOf: function(original, newLength) {
      const src = Array.isArray(original) ? original : coerceByteList(original);
      const n = Math.max(0, Number(newLength) | 0);
      const out = new Array(n);
      const defaultVal =
        src.length === 0 || typeof src[0] === 'number' ? 0 : null;
      for (let i = 0; i < n; i++) {
        out[i] = i < src.length ? src[i] : defaultVal;
      }
      return out;
    },
    copyOfRange: function(original, from, to) {
      const src = Array.isArray(original) ? original : coerceByteList(original);
      const f = Math.max(0, Number(from) | 0);
      const t = Math.max(f, Number(to) | 0);
      const out = new Array(t - f);
      for (let i = f; i < t; i++) {
        out[i - f] = i < src.length ? src[i] : 0;
      }
      return out;
    },
    fill: function(arr, fromOrVal, toIdx, val) {
      if (!Array.isArray(arr)) return;
      if (arguments.length === 2) {
        arr.fill(fromOrVal);
      } else if (arguments.length >= 4) {
        arr.fill(val, Number(fromOrVal) | 0, Number(toIdx) | 0);
      }
    },
    equals: function(a, b) {
      if (a === b) return true;
      if (!a || !b || a.length !== b.length) return false;
      for (let i = 0; i < a.length; i++) {
        if (a[i] !== b[i]) return false;
      }
      return true;
    },
    toString: function(a) {
      if (a == null) return 'null';
      return '[' + Array.from(a).join(', ') + ']';
    },
    asList: function() {
      if (arguments.length === 1 && Array.isArray(arguments[0])) {
        return arguments[0].slice();
      }
      return Array.from(arguments);
    }
  };
  Arrays.__importName = 'Arrays';

  // android.util.Base64
  const AndroidBase64 = {
    DEFAULT: 0,
    NO_PADDING: 1,
    NO_WRAP: 2,
    CRLF: 4,
    URL_SAFE: 8,
    NO_CLOSE: 16,
    encodeToString: function(input, flags) {
      const f = Number(flags) || 0;
      let b64 = host.bytesToBase64(coerceByteList(input));
      if ((f & 8) !== 0) {
        b64 = b64.replace(/\+/g, '-').replace(/\//g, '_');
      }
      if ((f & 1) !== 0) {
        b64 = b64.replace(/=+$/, '');
      }
      return b64;
    },
    encode: function(input, flags) {
      return host.strToBytes(AndroidBase64.encodeToString(input, flags));
    },
    decode: function(input, flags) {
      const str = typeof input === 'string'
        ? input
        : host.bytesToUtf8(coerceByteList(input));
      return host.base64DecodeBytes(str);
    }
  };
  AndroidBase64.__importName = 'Base64';

  // android.text.TextUtils
  const TextUtils = {
    isEmpty: function(str) {
      return str == null || OrigString(str).length === 0;
    },
    isDigitsOnly: function(str) {
      return /^\d*$/.test(str == null ? '' : OrigString(str));
    },
    join: function(delimiter, tokens) {
      const d = delimiter == null ? '' : OrigString(delimiter);
      if (tokens == null) return '';
      return Array.from(tokens).join(d);
    },
    equals: function(a, b) {
      if (a == null && b == null) return true;
      if (a == null || b == null) return false;
      return OrigString(a) === OrigString(b);
    },
    htmlEncode: function(s) {
      return OrigString(s == null ? '' : s)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
    }
  };
  TextUtils.__importName = 'TextUtils';

  // cn.hutool.*
  const ZipUtil = {
    unGzip: function(data, charset) {
      const bytes = coerceByteList(data);
      const unzipped = host.gunzipBytes(bytes);
      if (arguments.length >= 2 && charset != null) {
        return host.bytesToUtf8(unzipped, OrigString(charset));
      }
      return unzipped;
    },
    gzip: function(data, charset) {
      const bytes = typeof data === 'string'
        ? host.strToBytes(data, charset == null ? '' : OrigString(charset))
        : coerceByteList(data);
      return host.gzipBytes(bytes);
    }
  };
  ZipUtil.__importName = 'ZipUtil';

  const DigestUtil = {
    md5: function(data) {
      return host.digestBytes(coerceByteList(data), 'MD5');
    },
    md5Hex: function(data) {
      return host.digestHex(coerceByteList(data), 'MD5');
    },
    sha1: function(data) {
      return host.digestBytes(coerceByteList(data), 'SHA-1');
    },
    sha1Hex: function(data) {
      return host.digestHex(coerceByteList(data), 'SHA-1');
    },
    sha256: function(data) {
      return host.digestBytes(coerceByteList(data), 'SHA-256');
    },
    sha256Hex: function(data) {
      return host.digestHex(coerceByteList(data), 'SHA-256');
    },
    sha512: function(data) {
      return host.digestBytes(coerceByteList(data), 'SHA-512');
    },
    sha512Hex: function(data) {
      return host.digestHex(coerceByteList(data), 'SHA-512');
    }
  };
  DigestUtil.__importName = 'DigestUtil';

  // Package hierarchy assembly
  const pkgJavaLang = { String: JavaString, System: System, Thread: Thread };
  const pkgJavaUtil = { Base64: JavaBase64, Arrays: Arrays };
  const pkgJavaxCrypto = { Cipher: Cipher, SecretKeyFactory: SecretKeyFactory };
  const pkgJavaxCryptoSpec = {
    SecretKeySpec: SecretKeySpec,
    DESKeySpec: DESKeySpec,
    DESedeKeySpec: DESedeKeySpec,
    IvParameterSpec: IvParameterSpec
  };
  const pkgAndroidUtil = { Base64: AndroidBase64 };
  const pkgAndroidText = { TextUtils: TextUtils };
  const pkgHutoolUtil = { ZipUtil: ZipUtil };
  const pkgHutoolDigest = { DigestUtil: DigestUtil };

  function ensureObj(parent, key) {
    if (!parent[key] || typeof parent[key] !== 'object') {
      parent[key] = {};
    }
    return parent[key];
  }

  function mergeNS(target, src) {
    const keys = Object.keys(src);
    for (let i = 0; i < keys.length; i++) {
      target[keys[i]] = src[keys[i]];
    }
    return target;
  }

  const rootJava = ensureObj(g, 'java');
  // NOTE: Do not overwrite Legado's `var java = { ... }` bridge itself! Only attach
  // `java.lang` / `java.util` if scripts reference `java.lang.*` directly.
  mergeNS(ensureObj(rootJava, 'lang'), pkgJavaLang);
  mergeNS(ensureObj(rootJava, 'util'), pkgJavaUtil);

  const rootJavax = ensureObj(g, 'javax');
  const rootJavaxCrypto = mergeNS(ensureObj(rootJavax, 'crypto'), pkgJavaxCrypto);
  mergeNS(ensureObj(rootJavaxCrypto, 'spec'), pkgJavaxCryptoSpec);

  const rootAndroid = ensureObj(g, 'android');
  mergeNS(ensureObj(rootAndroid, 'util'), pkgAndroidUtil);
  mergeNS(ensureObj(rootAndroid, 'text'), pkgAndroidText);

  const rootCn = ensureObj(g, 'cn');
  const rootHutool = ensureObj(rootCn, 'hutool');
  mergeNS(ensureObj(ensureObj(rootHutool, 'core'), 'util'), pkgHutoolUtil);
  mergeNS(ensureObj(ensureObj(rootHutool, 'crypto'), 'digest'), pkgHutoolDigest);

  const P = ensureObj(g, 'Packages');
  const pJava = ensureObj(P, 'java');
  mergeNS(ensureObj(pJava, 'lang'), pkgJavaLang);
  mergeNS(ensureObj(pJava, 'util'), pkgJavaUtil);

  const pJavax = ensureObj(P, 'javax');
  const pJavaxCrypto = mergeNS(ensureObj(pJavax, 'crypto'), pkgJavaxCrypto);
  mergeNS(ensureObj(pJavaxCrypto, 'spec'), pkgJavaxCryptoSpec);

  const pAndroid = ensureObj(P, 'android');
  mergeNS(ensureObj(pAndroid, 'util'), pkgAndroidUtil);
  mergeNS(ensureObj(pAndroid, 'text'), pkgAndroidText);

  const pCn = ensureObj(P, 'cn');
  const pHutool = ensureObj(pCn, 'hutool');
  mergeNS(ensureObj(ensureObj(pHutool, 'core'), 'util'), pkgHutoolUtil);
  mergeNS(ensureObj(ensureObj(pHutool, 'crypto'), 'digest'), pkgHutoolDigest);

  function copyPackageExports(target, pkgs) {
    for (let i = 0; i < pkgs.length; i++) {
      const pkg = pkgs[i];
      if (!pkg || typeof pkg !== 'object') continue;
      const keys = Object.keys(pkg);
      for (let j = 0; j < keys.length; j++) {
        target[keys[j]] = pkg[keys[j]];
      }
    }
  }

  function JavaImporter() {
    const scope = {};
    Object.defineProperty(scope, 'importPackage', {
      value: function() {
        copyPackageExports(scope, arguments);
        return scope;
      },
      enumerable: false,
      configurable: true
    });
    Object.defineProperty(scope, 'importClass', {
      value: function() {
        for (let i = 0; i < arguments.length; i++) {
          const cls = arguments[i];
          if (cls && cls.__importName) {
            scope[cls.__importName] = cls;
          }
        }
        return scope;
      },
      enumerable: false,
      configurable: true
    });
    copyPackageExports(scope, arguments);
    return scope;
  }

  g.JavaImporter = JavaImporter;
  g.importPackage = function() {
    copyPackageExports(g, arguments);
  };
  const prevImportClass = typeof g.importClass === 'function' ? g.importClass : null;
  g.importClass = function() {
    for (let i = 0; i < arguments.length; i++) {
      const cls = arguments[i];
      if (cls && cls.__importName) {
        g[cls.__importName] = cls;
      }
    }
    if (prevImportClass) prevImportClass.apply(g, arguments);
  };
})(globalThis);
''';
}
