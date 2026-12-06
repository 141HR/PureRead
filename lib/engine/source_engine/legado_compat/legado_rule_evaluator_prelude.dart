part of 'legado_rule_evaluator.dart';

const String _legadoStaticPreludeScript = '''
function __normCryptoArg(v) {
  if (v == null) return null;
  if (Array.isArray(v)) return v;
  if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(v)) {
    return Array.from(v);
  }
  return String(v);
}
function __coerceTarget(t) {
  if (t == null) return null;
  if (typeof t === "string") return t;
  if (typeof t.outerHtml === "function") return t.outerHtml();
  if (Array.isArray(t)) {
    const out = [];
    for (let i = 0; i < t.length; i++) {
      const item = t[i];
      out.push(item && typeof item.outerHtml === "function" ? item.outerHtml() : String(item));
    }
    return out;
  }
  return String(t);
}
function __buildRespCookies(rawCookies) {
  const out = {};
  if (rawCookies && typeof rawCookies === "object") {
    const ks = Object.keys(rawCookies);
    for (let i = 0; i < ks.length; i++) {
      const k = ks[i];
      out[k] = rawCookies[k] == null ? "" : String(rawCookies[k]);
    }
  }
  Object.defineProperty(out, "get", {
    value: function(name) {
      const key = name == null ? "" : String(name);
      return Object.prototype.hasOwnProperty.call(out, key) ? out[key] : null;
    },
    enumerable: false,
    configurable: true
  });
  Object.defineProperty(out, "toString", {
    value: function() {
      const pairs = Object.keys(out).map(function(k) { return k + "=" + out[k]; });
      return "{" + pairs.join(", ") + "}";
    },
    enumerable: false,
    configurable: true
  });
  return out;
}
function __wrapResp(r) {
  const hdrs = (r && r.headers) ? r.headers : {};
  const cks = __buildRespCookies(r && r.cookies);
  const bodyStr = (r && r.body) ? String(r.body) : "";
  const respObj = {
    body: () => bodyStr,
    bodyAsBytes: () => Array.isArray(r && r.bodyBytes) ? r.bodyBytes.slice() : host.strToBytes(bodyStr),
    url: () => (r && r.url) ? String(r.url) : "",
    statusCode: () => (r && r.status) ? r.status : 0,
    code: () => (r && r.status) ? r.status : 0,
    header: (k) => {
      const lk = String(k).toLowerCase();
      return hdrs[lk] || hdrs[k] || "";
    },
    headers: (k) => {
      if (!k) return hdrs;
      const lk = String(k).toLowerCase();
      const v = hdrs[lk] || hdrs[k];
      return v ? [v] : [];
    },
    cookies: () => cks,
    cookie: (k) => cks.get(k),
    raw: () => ({ request: () => ({ url: () => (r && r.url) ? String(r.url) : "" }) })
  };
  Object.defineProperty(respObj, "toString", {
    value: function() { return bodyStr; },
    enumerable: false,
    configurable: true
  });
  Object.defineProperty(respObj, "toJSON", {
    value: function(key) {
      if (key === "") return { __pureReadOuterHtml: bodyStr };
      return bodyStr;
    },
    enumerable: false,
    configurable: true
  });
  return respObj;
}
${LegadoJsoupBridge.jsPrelude}
Object.defineProperty(org.jsoup.nodes.Element.prototype, "toJSON", {
  value: function(key) {
    if (key === "") return { __pureReadOuterHtml: this.outerHtml() };
    return this.outerHtml();
  },
  enumerable: false,
  configurable: true,
  writable: true
});
function __blocksToElements(blocks) {
  const els = new org.jsoup.select.Elements();
  if (!Array.isArray(blocks)) return els;
  for (let i = 0; i < blocks.length; i++) {
    const raw = String(blocks[i]);
    const tm = raw.match(/^\\s*<(tr|td|th|tbody|thead|tfoot)\\b/i);
    if (tm) {
      const leadTag = tm[1].toLowerCase();
      const tdoc = org.jsoup.Jsoup.parse("<table>" + raw + "</table>", baseUrl);
      const picked = tdoc.selectFirst(leadTag);
      if (picked) { els.push(picked); continue; }
    }
    const doc = org.jsoup.Jsoup.parse(raw, baseUrl);
    const bodyEl = doc.selectFirst("body");
    const kids = bodyEl ? bodyEl.children() : doc.children();
    if (kids && kids.length > 0) {
      for (let j = 0; j < kids.length; j++) {
        els.push(kids[j]);
      }
    } else {
      els.push(doc);
    }
  }
  return els;
}
var __deviceIdVal = host.javaDeviceId();
function __makeDeviceIdFn() {
  const fn = function() { return __deviceIdVal; };
  fn.toString = function() { return __deviceIdVal; };
  fn.valueOf = function() { return __deviceIdVal; };
  return fn;
}
function __pureReadMakeJava(cfg) {
  const j = {
    put: (k, v) => host.javaPut(String(k), v == null ? "" : String(v)),
    get: (k) => host.javaGetVar(String(k)),
    ruleUrl: cfg.ruleUrl,
    key: cfg.key,
    androidId: __makeDeviceIdFn(),
    deviceID: __makeDeviceIdFn(),
    deviceId: __makeDeviceIdFn(),
    initUrl: (u) => host.javaInitUrl(u == null ? null : String(u)),
    reGetBook: () => { host.javaReGetBook(); },
    refreshBookUrl: () => { host.javaRefreshBookUrl(); },
    startBrowser: (u, t) => { host.javaStartBrowser(u == null ? "" : String(u), t == null ? "" : String(t)); return null; },
    __asyncAjax: async (u) => await host.legadoAjax(String(u)),
    __asyncAjaxAll: async (urls) => (await host.legadoAjaxAll(Array.isArray(urls) ? urls.map(u => String(u)) : [])).map(__wrapResp),
    __asyncHttpGet: async (u, h) => __wrapResp(await host.legadoHttpGet(String(u), h || null)),
    __asyncHttpPost: async (u, b, h) => __wrapResp(await host.legadoHttpPost(String(u), b == null ? "" : String(b), h || null)),
    __asyncHttpHead: async (u, h) => __wrapResp(await host.legadoHttpHead(String(u), h || null)),
    __asyncHttpGetStrResponse: async (u, h) => __wrapResp(await host.legadoHttpGetStrResponse(u == null ? "" : String(u), h || null)),
    __asyncConnect: async (u, h) => __wrapResp(await host.legadoHttpGet(String(u), h || null)),
    ajax: (u) => "",
    ajaxAll: (urls) => [],
    connect: (u, h) => __wrapResp({}),
    post: (u, b, h) => __wrapResp({}),
    head: (u, h) => __wrapResp({}),
    getStrResponse: (u, h) => __wrapResp({}),
    setContent: (c, u) => { host.javaSetContent(c == null ? "" : String(c), u == null ? null : String(u)); },
    getString: (r, tOrBool, isUrlFlag) => {
      const ruleStr = r == null ? "" : String(r);
      let target = null;
      let isUrl = false;
      if (typeof tOrBool === "boolean") {
        isUrl = tOrBool;
      } else {
        target = __coerceTarget(tOrBool);
        isUrl = Boolean(isUrlFlag);
      }
      const res = host.javaGetString(ruleStr, target);
      return (isUrl && res) ? j.toURL(res).href : res;
    },
    getStringList: (r, tOrBool, isUrlFlag) => {
      const ruleStr = r == null ? "" : String(r);
      let target = null;
      let isUrl = false;
      if (typeof tOrBool === "boolean") {
        isUrl = tOrBool;
      } else {
        target = __coerceTarget(tOrBool);
        isUrl = Boolean(isUrlFlag);
      }
      let list = host.javaGetStringList(ruleStr, target);
      if (!Array.isArray(list)) list = [];
      if (isUrl) {
        list = list.map((item) => item ? j.toURL(item).href : "").filter((item) => item.length > 0);
      }
      return typeof __attachJavaListMethods === "function"
        ? __attachJavaListMethods(list)
        : list;
    },
    getElements: (r, t) => __blocksToElements(host.javaGetElements(r == null ? "" : String(r), __coerceTarget(t))),
    getElement: (r, t) => __blocksToElements(host.javaGetElement(r == null ? "" : String(r), __coerceTarget(t))),
    md5Encode: (s) => host.md5(s == null ? "" : String(s)),
    md5Encode16: (s) => host.md5Encode16(s == null ? "" : String(s)),
    base64Encode: (s) => {
      if (Array.isArray(s) || (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(s))) {
        return host.bytesToBase64(__normCryptoArg(s));
      }
      return host.base64Encode(s == null ? "" : String(s));
    },
    base64Decode: (s, flagsOrCharset) => {
      const str = s == null ? "" : String(s);
      if (typeof flagsOrCharset === "string" && flagsOrCharset.length > 0) {
        return host.bytesToUtf8(host.base64DecodeBytes(str), flagsOrCharset);
      }
      return host.base64Decode(str);
    },
    base64Decoder: (s, flagsOrCharset) => {
      const str = s == null ? "" : String(s);
      if (typeof flagsOrCharset === "string" && flagsOrCharset.length > 0) {
        return host.bytesToUtf8(host.base64DecodeBytes(str), flagsOrCharset);
      }
      return host.base64Decode(str);
    },
    digestHex: (d, alg) => host.digestHex(__normCryptoArg(d), alg == null ? "SHA-256" : String(alg)),
    digestBase64: (d, alg) => host.digestBase64(__normCryptoArg(d), alg == null ? "SHA-256" : String(alg)),
    sha256Encode: (s) => host.digestHex(s == null ? "" : String(s), "SHA-256"),
    sha1Encode: (s) => host.digestHex(s == null ? "" : String(s), "SHA-1"),
    sha512Encode: (s) => host.digestHex(s == null ? "" : String(s), "SHA-512"),
    hexEncodeToString: (s) => host.hexEncode(__normCryptoArg(s)),
    HMacHex: (d, alg, key) => host.hmacHex(__normCryptoArg(d), __normCryptoArg(key), String(alg)),
    HMacBase64: (d, alg, key) => host.hmacBase64(__normCryptoArg(d), __normCryptoArg(key), String(alg)),
    hmacHex: (d, alg, key) => host.hmacHex(__normCryptoArg(d), __normCryptoArg(key), String(alg)),
    hmacBase64: (d, alg, key) => host.hmacBase64(__normCryptoArg(d), __normCryptoArg(key), String(alg)),
    createDigest: (alg) => {
      const _alg = alg == null ? "SHA-256" : String(alg);
      return {
        digestHex: (d) => host.digestHex(__normCryptoArg(d), _alg),
        digestBase64: (d) => host.digestBase64(__normCryptoArg(d), _alg),
        digest: (d) => host.javaDigestBytes(__normCryptoArg(d), _alg),
      };
    },
    createHMac: (alg, key) => {
      const _alg = alg == null ? "HmacSHA256" : String(alg);
      const _k = __normCryptoArg(key);
      return {
        digestHex: (d) => host.hmacHex(__normCryptoArg(d), _k, _alg),
        digestBase64: (d) => host.hmacBase64(__normCryptoArg(d), _k, _alg),
        digest: (d) => host.javaHmacBytes(__normCryptoArg(d), _k, _alg),
      };
    },
    randomUUID: () => host.javaRandomUUID(),
    refreshTocUrl: () => {},
    toURL: (u, b) => {
      const parsed = host.javaToURL(u == null ? "" : String(u), b == null ? null : String(b));
      parsed.toString = () => parsed.href;
      return parsed;
    },
    htmlFormat: (h) => host.javaHtmlFormat(h == null ? "" : String(h)),
    strToBytes: (s) => host.strToBytes(s == null ? "" : String(s)),
    base64DecodeToByteArray: (s) => host.base64DecodeBytes(s == null ? "" : String(s)),
    hexDecodeToByteArray: (s) => host.hexDecodeBytes(s == null ? "" : String(s)),
    aesBase64DecodeToString: (str, key, transformation, iv) => host.aesDecodeBase64(str == null ? "" : String(str), __normCryptoArg(key), transformation == null ? null : String(transformation), __normCryptoArg(iv)),
    aesDecodeToString: (data, key, transformation, iv) => host.symmetricCrypto("decryptStr", transformation == null ? null : String(transformation), __normCryptoArg(key), __normCryptoArg(iv), __normCryptoArg(data)),
    aesBase64Encode: (str, key, transformation, iv) => host.aesEncodeBase64(__normCryptoArg(str), __normCryptoArg(key), transformation == null ? null : String(transformation), __normCryptoArg(iv)),
    aesEncodeToString: (str, key, transformation, iv) => host.aesEncodeBase64(__normCryptoArg(str), __normCryptoArg(key), transformation == null ? null : String(transformation), __normCryptoArg(iv)),
    aesEncodeToBase64String: (str, key, transformation, iv) => host.aesEncodeBase64(__normCryptoArg(str), __normCryptoArg(key), transformation == null ? null : String(transformation), __normCryptoArg(iv)),
    desEncodeToBase64String: (str, key, transformation, iv) => { const _s = transformation == null ? "" : String(transformation).trim(); const _h = _s.split("/")[0].toUpperCase(); const _t = !_s ? ((iv != null && String(iv).length > 0) ? "DES/CBC/PKCS5Padding" : "DES/ECB/PKCS5Padding") : ((_h === "ECB" || _h === "CBC") ? ("DES/" + _s + (_s.indexOf("/") === -1 ? "/PKCS5Padding" : "")) : _s); return host.symmetricCrypto("encryptBase64", _t, __normCryptoArg(key), __normCryptoArg(iv), __normCryptoArg(str)); },
    desBase64DecodeToString: (str, key, transformation, iv) => { const _s = transformation == null ? "" : String(transformation).trim(); const _h = _s.split("/")[0].toUpperCase(); const _t = !_s ? ((iv != null && String(iv).length > 0) ? "DES/CBC/PKCS5Padding" : "DES/ECB/PKCS5Padding") : ((_h === "ECB" || _h === "CBC") ? ("DES/" + _s + (_s.indexOf("/") === -1 ? "/PKCS5Padding" : "")) : _s); return host.symmetricCrypto("decryptBase64Str", _t, __normCryptoArg(key), __normCryptoArg(iv), str == null ? "" : String(str)); },
    tripleDESEncodeBase64Str: (str, key, transformation, iv) => { const _s = transformation == null ? "" : String(transformation).trim(); const _h = _s.split("/")[0].toUpperCase(); const _t = !_s ? ((iv != null && String(iv).length > 0) ? "DESede/CBC/PKCS5Padding" : "DESede/ECB/PKCS5Padding") : ((_h === "ECB" || _h === "CBC") ? ("DESede/" + _s + (_s.indexOf("/") === -1 ? "/PKCS5Padding" : "")) : _s); return host.symmetricCrypto("encryptBase64", _t, __normCryptoArg(key), __normCryptoArg(iv), __normCryptoArg(str)); },
    tripleDESDecodeBase64Str: (str, key, transformation, iv) => { const _s = transformation == null ? "" : String(transformation).trim(); const _h = _s.split("/")[0].toUpperCase(); const _t = !_s ? ((iv != null && String(iv).length > 0) ? "DESede/CBC/PKCS5Padding" : "DESede/ECB/PKCS5Padding") : ((_h === "ECB" || _h === "CBC") ? ("DESede/" + _s + (_s.indexOf("/") === -1 ? "/PKCS5Padding" : "")) : _s); return host.symmetricCrypto("decryptBase64Str", _t, __normCryptoArg(key), __normCryptoArg(iv), str == null ? "" : String(str)); },
    createSymmetricCrypto: (transformation, key, iv) => {
      const _t = transformation == null ? "AES/ECB/PKCS5Padding" : String(transformation);
      const _k = __normCryptoArg(key);
      const _iv = __normCryptoArg(iv);
      host.symmetricCrypto("validate", _t, _k, _iv, null);
      return {
        decryptStr: (data) => host.symmetricCrypto("decryptStr", _t, _k, _iv, __normCryptoArg(data)),
        decrypt: (data) => host.symmetricCrypto("decrypt", _t, _k, _iv, __normCryptoArg(data)),
        decryptBase64Str: (data) => host.symmetricCrypto("decryptBase64Str", _t, _k, _iv, data == null ? "" : String(data)),
        decryptHexStr: (data) => host.symmetricCrypto("decryptHexStr", _t, _k, _iv, data == null ? "" : String(data)),
        decryptBase64: (data) => host.symmetricCrypto("decryptBase64", _t, _k, _iv, data == null ? "" : String(data)),
        decryptHex: (data) => host.symmetricCrypto("decryptHex", _t, _k, _iv, data == null ? "" : String(data)),
        encryptBase64: (str) => host.symmetricCrypto("encryptBase64", _t, _k, _iv, __normCryptoArg(str)),
        encryptHex: (str) => host.symmetricCrypto("encryptHex", _t, _k, _iv, __normCryptoArg(str)),
        encrypt: (str) => host.symmetricCrypto("encrypt", _t, _k, _iv, __normCryptoArg(str)),
      };
    },
    hexDecodeToString: (s) => host.javaHexDecodeToString(s == null ? "" : String(s)),
    encodeURI: (s, enc) => host.javaEncodeURI(s == null ? "" : String(s), enc == null ? null : String(enc)),
    decodeURI: (s) => host.javaDecodeURI(s == null ? "" : String(s)),
    timeFormat: (ts) => host.javaTimeFormat((ts instanceof Date) ? ts.getTime() : (ts || 0)),
    timeFormatUTC: function(ts, fmtOrOff, off) {
      const _ts = (ts instanceof Date) ? ts.getTime() : (ts || 0);
      if (off === undefined) {
        return host.javaTimeFormatUTC(_ts, fmtOrOff == null ? 0 : fmtOrOff);
      }
      return host.javaTimeFormatUTC(_ts, fmtOrOff == null ? "yyyy-MM-dd HH:mm:ss" : String(fmtOrOff), off == null ? 0 : off);
    },
    toNumChapter: (s) => host.javaToNumChapter(s == null ? "" : String(s)),
    t2s: (s) => host.t2s(s == null ? "" : String(s)),
    s2t: (s) => host.s2t(s == null ? "" : String(s)),
    getWebViewUA: () => cfg.webViewUA,
    log: (msg) => { host.log(msg == null ? "" : String(msg)); },
    toast: (msg) => { host.javaToast(msg == null ? "" : String(msg)); },
    longToast: (msg) => { host.javaToast(msg == null ? "" : String(msg)); },
    getCookie: (u, k) => k ? host.cookieGetKey(String(u), String(k)) : host.cookieGetCookie(String(u))
  };
  if (globalThis.__legadoRhinoInstalled && globalThis.Packages && globalThis.Packages.java) {
    j.lang = globalThis.Packages.java.lang;
    j.util = globalThis.Packages.java.util;
  }
  return j;
}
function __pureReadMakeCookie() {
  return {
    getCookie: (u) => host.cookieGetCookie(String(u)),
    getKey: (u, k) => host.cookieGetKey(String(u), String(k)),
    setCookie: (u, v) => { host.cookieSetCookie(String(u), String(v)); },
    removeCookie: (u) => { host.cookieRemoveCookie(String(u)); }
  };
}
function __pureReadMakeBook(cfg) {
  return {
    get name() { return host.bookGetName(); },
    set name(v) { host.bookSetName(v == null ? "" : String(v)); },
    get bookUrl() { return host.bookGetBookUrl(); },
    set bookUrl(v) { host.bookSetBookUrl(v == null ? "" : String(v)); },
    get tocUrl() { return host.bookGetTocUrl(); },
    set tocUrl(v) { host.bookSetTocUrl(v == null ? "" : String(v)); },
    get author() { return host.bookGetAuthor(); },
    set author(v) { host.bookSetAuthor(v == null ? "" : String(v)); },
    get kind() { return host.bookGetKind(); },
    set kind(v) { host.bookSetKind(v == null ? "" : String(v)); },
    get intro() { return host.bookGetIntro(); },
    set intro(v) { host.bookSetIntro(v == null ? "" : String(v)); },
    get coverUrl() { return host.bookGetCoverUrl(); },
    set coverUrl(v) { host.bookSetCoverUrl(v == null ? "" : String(v)); },
    get customIntro() { return host.bookGetCustomIntro(); },
    set customIntro(v) { host.bookSetCustomIntro(v == null ? "" : String(v)); },
    get lastChapterName() { return host.bookGetLastChapterName(); },
    set lastChapterName(v) { host.bookSetLastChapterName(v == null ? "" : String(v)); },
    get canUpdate() { return host.bookGetCanUpdate(); },
    set canUpdate(v) { host.bookSetCanUpdate(Boolean(v)); },
    getCanUpdate: () => host.bookGetCanUpdate(),
    setCanUpdate: (v) => { host.bookSetCanUpdate(Boolean(v)); },
    origin: cfg.rawSourceKey,
    type: cfg.bookSourceType,
    durChapterTitle: cfg.chapterTitle,
    durChapterIndex: cfg.chapterIndex,
    durChapterUrl: cfg.chapterUrl,
    totalChapterNum: cfg.totalChapterNum,
    get variable() { return host.bookGetVariableStr(); },
    set variable(v) { host.bookSetVariableStr(v == null ? "" : String(v)); },
    getVariable: (k) => host.bookGetVar(k == null ? "" : String(k)),
    putVariable: (k, v) => host.bookPutVar(k == null ? "" : String(k), v == null ? "" : String(v)),
    getCustomVariable: () => host.bookGetCustomVariable(),
    putCustomVariable: (v) => host.bookPutCustomVariable(v == null ? "" : String(v)),
    setReverseToc: (v) => { host.bookSetReverseToc(Boolean(v)); },
    setUseReplaceRule: (v) => { host.bookSetUseReplaceRule(Boolean(v)); }
  };
}
function __pureReadMakeCache() {
  return {
    get: (k) => host.cacheGet(k == null ? "" : String(k)),
    put: (k, v, saveSeconds) => { host.cachePut(k == null ? "" : String(k), v == null ? "" : String(v), saveSeconds == null ? null : Number(saveSeconds)); },
    delete: (k) => { host.cacheDelete(k == null ? "" : String(k)); },
    getFromMemory: (k) => host.cacheGet(k == null ? "" : String(k)),
    putMemory: (k, v) => { host.cachePut(k == null ? "" : String(k), v == null ? "" : String(v), null); },
    deleteMemory: (k) => { host.cacheDelete(k == null ? "" : String(k)); },
    getFile: (k) => host.cacheGetFile(k == null ? "" : String(k)),
    putFile: (k, v, saveSeconds) => { host.cachePutFile(k == null ? "" : String(k), v == null ? "" : String(v), saveSeconds == null ? null : Number(saveSeconds)); },
    deleteFile: (k) => { host.cacheDeleteFile(k == null ? "" : String(k)); }
  };
}
function __pureReadMakeSource(cfg) {
  const s = {
    key: cfg.rawSourceKey,
    bookSourceUrl: cfg.rawSourceKey,
    bookSourceName: cfg.bookSourceName,
    bookSourceType: cfg.bookSourceType,
    bookSourceComment: cfg.bookSourceComment,
    variableComment: cfg.variableComment,
    header: cfg.rawHeader,
    loginUrl: cfg.loginUrl,
    getKey: () => cfg.rawSourceKey,
    getVariable: () => host.sourceGetVariable(),
    setVariable: (v) => { host.sourceSetVariable(v == null ? "" : String(v)); },
    put: (k, v) => host.javaPut(String(k), v == null ? "" : String(v)),
    get: (k) => host.javaGetVar(String(k)),
    getHeaderMap: () => {
      const h = cfg.headers || {};
      const out = {};
      const ks = Object.keys(h);
      for (let i = 0; i < ks.length; i++) out[ks[i]] = h[ks[i]];
      return out;
    },
    getLoginInfo: () => "",
    getLoginInfoMap: () => ({}),
    getLoginHeader: () => host.sourceGetLoginHeader(),
    putLoginHeader: (v) => host.sourcePutLoginHeader(v == null ? "" : (typeof v === "string" ? v : JSON.stringify(v))),
    getLoginHeaderMap: () => { try { const h = host.sourceGetLoginHeader(); return h ? JSON.parse(h) : {}; } catch(_) { return {}; } }
  };
  s.getSource = () => s;
  return s;
}
var __pureReadBaselineKeys = Object.create(null);
function __pureReadCaptureBaseline(transientKeys) {
  const skip = Object.create(null);
  if (Array.isArray(transientKeys)) {
    for (let i = 0; i < transientKeys.length; i++) {
      skip[transientKeys[i]] = true;
    }
  }
  const names = Object.getOwnPropertyNames(globalThis);
  for (let i = 0; i < names.length; i++) {
    const k = names[i];
    if (!skip[k]) {
      __pureReadBaselineKeys[k] = true;
    }
  }
}
function __pureReadPrepareEval(cfg) {
  if (cfg.clearCryptoJs) {
    if (Object.prototype.hasOwnProperty.call(globalThis, "CryptoJS")) {
      globalThis.CryptoJS = undefined;
    }
    delete globalThis.__legadoCryptoJsInstalled;
    delete __pureReadBaselineKeys.CryptoJS;
    delete __pureReadBaselineKeys.__legadoCryptoJsInstalled;
  }
  const keep = Object.create(null);
  keep.java = true;
  keep.cookie = true;
  keep.book = true;
  keep.cache = true;
  keep.source = true;
  if (cfg.clearCryptoJs) {
    keep.CryptoJS = true;
  }
  if (Array.isArray(cfg.keepKeys)) {
    for (let i = 0; i < cfg.keepKeys.length; i++) {
      keep[cfg.keepKeys[i]] = true;
    }
  }
  const allNames = Object.getOwnPropertyNames(globalThis);
  for (let i = 0; i < allNames.length; i++) {
    const k = allNames[i];
    if (k === "__pureReadBaselineKeys" || __pureReadBaselineKeys[k] || keep[k]) {
      continue;
    }
    if (!Reflect.deleteProperty(globalThis, k)) {
      globalThis[k] = undefined;
    }
  }
  if (Array.isArray(globalThis.__legadoResultBlocks)) {
    globalThis.result = __blocksToElements(globalThis.__legadoResultBlocks);
  }
  if (typeof globalThis.chapter === "object" && globalThis.chapter !== null) {
    globalThis.chapter.putVariable = function(k, v) {
      return host.chapterPutVar(k == null ? "" : String(k), v == null ? "" : String(v));
    };
    globalThis.chapter.getVariable = function(k) {
      return host.chapterGetVar(k == null ? "" : String(k));
    };
  }
  globalThis.java = __pureReadMakeJava(cfg);
  globalThis.cookie = __pureReadMakeCookie();
  globalThis.book = __pureReadMakeBook(cfg);
  globalThis.cache = __pureReadMakeCache();
  globalThis.source = __pureReadMakeSource(cfg);
}
''';
