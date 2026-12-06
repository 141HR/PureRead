import 'dart:typed_data';

import '../value_objects/cancellation_token.dart';

/// Result returned by [SourceHttpGateway.request].
class HttpFetchResult {
  final String body;
  final Uint8List rawBytes;
  final int statusCode;
  final String finalUrl;
  final String detectedCharset;
  final Map<String, String> headers;
  final Map<String, String> cookies;
  final String? redirectLocation;

  HttpFetchResult({
    required this.body,
    required this.statusCode,
    required this.finalUrl,
    required this.detectedCharset,
    required this.headers,
    Uint8List? rawBytes,
    this.cookies = const <String, String>{},
    this.redirectLocation,
  }) : rawBytes = rawBytes ?? Uint8List(0);
}

/// Abstract HTTP and per-host cookie gateway consumed by online book source
/// engines without depending on concrete `dio` / `cookie_jar` packages.
abstract interface class SourceHttpGateway {
  /// Sends an HTTP request with per-host rate limiting, per-host cookies,
  /// cooperative cancellation, deterministic charset decoding, and redirect
  /// validation.
  Future<HttpFetchResult> request(
    String url, {
    String method = 'GET',
    Object? data,
    Map<String, String>? headers,
    String? charsetOverride,
    int? rateLimitMs,
    Duration? timeout,
    bool followRedirects = true,
    bool ignoreHttpErrors = false,
    bool useCookieJar = true,
    CancellationToken? cancelToken,
  });

  /// Returns all stored cookies for the host of [urlOrDomain] formatted as a
  /// `Cookie` header string (`name1=val1; name2=val2`).
  Future<String> getCookie(String urlOrDomain);

  /// Returns the value of cookie [key] for the host of [urlOrDomain], or `''`.
  Future<String> getKey(String urlOrDomain, String key);

  /// Parses and stores [cookieHeaderOrSetCookie] for the host of [urlOrDomain].
  Future<void> setCookie(String urlOrDomain, String cookieHeaderOrSetCookie);

  /// Removes all stored cookies for the host of [urlOrDomain].
  Future<void> removeCookie(String urlOrDomain);

  /// Clears all stored cookies across every host.
  Future<void> clearAllCookies();

  /// Decodes raw bytes using [explicitCharset] / [contentTypeHeader] / sniffed
  /// metadata or deterministic UTF-8 / GB18030 fallback.
  ({String text, String charsetName}) decodeBytes(
    Uint8List bytes, {
    String? explicitCharset,
    String? contentTypeHeader,
  });

  /// Encodes [text] into bytes using [charset] (`gbk`/`gb2312`/`gb18030`,
  /// `latin1`/`iso-8859-1`, or UTF-8 by default).
  List<int> encodeText(String text, {String? charset});
}
