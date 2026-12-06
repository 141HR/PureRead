import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/network/source_http_client.dart';

class _HostEchoAdapter implements HttpClientAdapter {
  int requestCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestCount++;
    return ResponseBody.fromString(
      'ok:${options.uri.host}',
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['text/plain; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _DirectUint8ListInterceptor extends Interceptor {
  final Uint8List payload;

  _DirectUint8ListInterceptor(this.payload);

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    handler.resolve(
      Response<List<int>>(
        requestOptions: options,
        data: payload,
        statusCode: 200,
        headers: Headers.fromMap(<String, List<String>>{
          Headers.contentTypeHeader: <String>['text/plain; charset=utf-8'],
        }),
      ),
    );
  }
}

void main() {
  group('HostIsolatedCookieJar bounding & miss behavior', () {
    test(
      'loadForRequest never allocates jar entries on cache miss',
      () async {
        final jar = HostIsolatedCookieJar();
        for (var i = 0; i < 40; i++) {
          final cookies = await jar.loadForRequest(
            Uri.parse('https://miss-$i.example.com/path'),
          );
          expect(cookies, isEmpty);
        }
        expect(jar.trackedHostCount, 0);
        expect(jar.trackedHosts, isEmpty);
      },
    );

    test(
      'saveFromResponse ignores empty cookie lists without allocating',
      () async {
        final jar = HostIsolatedCookieJar();
        await jar.saveFromResponse(
          Uri.parse('https://empty.example.com/a'),
          const <Cookie>[],
        );
        expect(jar.trackedHostCount, 0);
      },
    );

    test(
      'caps host jars at 256 with true LRU eviction on loadForRequest promotion',
      () async {
        final jar = HostIsolatedCookieJar();
        for (var i = 0; i < 256; i++) {
          final uri = Uri.parse('https://h$i.example.com/');
          await jar.saveFromResponse(uri, <Cookie>[Cookie('sid', 'v$i')]);
        }
        expect(jar.trackedHostCount, 256);

        // Promote h0 via loadForRequest before inserting h256.
        final h0Cookies = await jar.loadForRequest(
          Uri.parse('https://h0.example.com/'),
        );
        expect(h0Cookies.map((c) => c.value), <String>['v0']);

        // Adding 10 more hosts must evict h1..h10 while keeping h0 intact.
        for (var i = 256; i < 266; i++) {
          final uri = Uri.parse('https://h$i.example.com/');
          await jar.saveFromResponse(uri, <Cookie>[Cookie('sid', 'v$i')]);
        }
        expect(jar.trackedHostCount, 256);
        expect(jar.trackedHosts.contains('h0.example.com'), isTrue);
        expect(jar.trackedHosts.contains('h1.example.com'), isFalse);
        expect(jar.trackedHosts.contains('h10.example.com'), isFalse);
        expect(jar.trackedHosts.contains('h11.example.com'), isTrue);
        expect(jar.trackedHosts.contains('h265.example.com'), isTrue);

        final promotedAfterEviction = await jar.loadForRequest(
          Uri.parse('https://h0.example.com/'),
        );
        expect(promotedAfterEviction.single.value, 'v0');
        final evicted = await jar.loadForRequest(
          Uri.parse('https://h1.example.com/'),
        );
        expect(evicted, isEmpty);
      },
    );
  });

  group('SourceHttpClient rate-limiter bounding & zero-copy Uint8List', () {
    test('caps _HostRateLimiter host map at 256 entries via LRU', () async {
      final dio = Dio(BaseOptions(responseType: ResponseType.bytes));
      final adapter = _HostEchoAdapter();
      dio.httpClientAdapter = adapter;
      final client = SourceHttpClient(dio: dio);

      try {
        for (var i = 0; i < 256; i++) {
          await client.request(
            'https://rl$i.example.com/page',
            rateLimitMs: 1,
            useCookieJar: false,
          );
        }
        expect(client.trackedRateLimitHostCount, 256);

        // Touch rl0 so rl1 becomes the oldest entry.
        await client.request(
          'https://rl0.example.com/page',
          rateLimitMs: 1,
          useCookieJar: false,
        );
        for (var i = 256; i < 266; i++) {
          await client.request(
            'https://rl$i.example.com/page',
            rateLimitMs: 1,
            useCookieJar: false,
          );
        }

        expect(client.trackedRateLimitHostCount, 256);
        expect(
          client.trackedRateLimitHosts.contains('rl0.example.com'),
          isTrue,
        );
        expect(
          client.trackedRateLimitHosts.contains('rl1.example.com'),
          isFalse,
        );
        expect(
          client.trackedRateLimitHosts.contains('rl265.example.com'),
          isTrue,
        );
        // Miss-only cookie jar was not bypassed or polluted.
        expect(client.cookieJar.trackedHostCount, 0);
        expect(adapter.requestCount, 267);
      } finally {
        client.close();
      }
    });

    test(
      'reuses Uint8List directly without copying when response.data is Uint8List',
      () async {
        final expectedBytes = Uint8List.fromList(utf8.encode('hello-zero-copy'));
        final dio = Dio(BaseOptions(responseType: ResponseType.bytes));
        dio.interceptors.add(_DirectUint8ListInterceptor(expectedBytes));
        final client = SourceHttpClient(dio: dio);

        try {
          final res = await client.request(
            'https://bytes.example.com/data',
            useCookieJar: false,
          );
          expect(identical(res.rawBytes, expectedBytes), isTrue);
          expect(res.body, 'hello-zero-copy');
        } finally {
          client.close();
        }
      },
    );
  });

  group('Phase A regressions remain intact on real loopback HTTP', () {
    test(
      'SSRF block, firstRedirectLocation, and same-host redirect rate limit',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        var hits = 0;
        server.listen((req) async {
          hits++;
          if (req.uri.path == '/hop1') {
            req.response.statusCode = 302;
            req.response.headers.set('location', '/hop2');
            await req.response.close();
            return;
          }
          if (req.uri.path == '/hop2') {
            req.response.statusCode = 302;
            req.response.headers.set('location', '/final');
            await req.response.close();
            return;
          }
          req.response.statusCode = 200;
          req.response.write('reached-final');
          await req.response.close();
        });

        final baseUri = 'http://127.0.0.1:${server.port}';
        final client = SourceHttpClient();
        final blockedClient = SourceHttpClient(blockPrivateHosts: true);
        try {
          await expectLater(
            blockedClient.request('$baseUri/final'),
            throwsA(isA<NetworkFailure>()),
          );

          final noFollow = await client.request(
            '$baseUri/hop1',
            followRedirects: false,
            ignoreHttpErrors: true,
          );
          expect(noFollow.statusCode, 302);
          expect(noFollow.redirectLocation, '/hop2');

          // High rateLimitMs (400ms) across 2 same-host redirects should sleep at
          // most once (~0ms on first request to host, <250ms total).
          final sw = Stopwatch()..start();
          final followed = await client.request(
            '$baseUri/hop1',
            rateLimitMs: 400,
          );
          sw.stop();
          expect(followed.body, 'reached-final');
          expect(followed.redirectLocation, '/hop2');
          expect(sw.elapsedMilliseconds, lessThan(350));
          expect(hits, 4);
        } finally {
          client.close();
          blockedClient.close();
          await server.close(force: true);
        }
      },
    );
  });
}
