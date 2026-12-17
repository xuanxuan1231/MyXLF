import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:xlf/services/network_retry.dart';

void main() {
  test('GET 连接失败时自动重试并最终成功', () async {
    final adapter = _FlakyAdapter(failures: 2);
    final dio = _dio(adapter);
    final response = await dio.get<String>(
      '/test',
      options: Options(responseType: ResponseType.plain),
    );
    expect(response.data, 'ok');
    expect(adapter.calls, 3);
  });

  test('重试次数用尽后抛出最后一次异常', () async {
    final adapter = _FlakyAdapter(failures: 10);
    final dio = _dio(adapter);
    await expectLater(dio.get<String>('/test'), throwsA(isA<DioException>()));
    expect(adapter.calls, 3);
  });

  test('POST 默认不重试', () async {
    final adapter = _FlakyAdapter(failures: 1);
    final dio = _dio(adapter);
    await expectLater(dio.post<String>('/test'), throwsA(isA<DioException>()));
    expect(adapter.calls, 1);
  });

  test('显式标记可重试的只读 POST 会重试', () async {
    final adapter = _FlakyAdapter(failures: 2);
    final dio = _dio(adapter);
    final response = await dio.post<String>(
      '/test',
      options: Options(
        responseType: ResponseType.plain,
        extra: const {kRetryableRequestExtra: true},
      ),
    );
    expect(response.data, 'ok');
    expect(adapter.calls, 3);
  });

  test('no-retry 标记优先于任何重试', () async {
    final adapter = _FlakyAdapter(failures: 1);
    final dio = _dio(adapter);
    await expectLater(
      dio.get<String>(
        '/test',
        options: Options(extra: const {kNoRetryRequestExtra: true}),
      ),
      throwsA(isA<DioException>()),
    );
    expect(adapter.calls, 1);
  });

  test('503 响应在响应拦截阶段也会重试', () async {
    final adapter = _FlakyAdapter(failures: 2, failStatus: 503);
    final dio = Dio(
      BaseOptions(validateStatus: (status) => status != null && status < 600),
    );
    dio.interceptors.add(
      NetworkRetryInterceptor(
        dio,
        baseDelay: Duration.zero,
        random: _ZeroRandom(),
      ),
    );
    dio.httpClientAdapter = adapter;
    final response = await dio.get<String>(
      '/test',
      options: Options(responseType: ResponseType.plain),
    );
    expect(response.statusCode, 200);
    expect(response.data, 'ok');
    expect(adapter.calls, 3);
  });

  test('其他 4xx 不重试', () async {
    final adapter = _FlakyAdapter(failures: 1, failStatus: 400);
    final dio = _dio(adapter);
    await expectLater(dio.get<String>('/test'), throwsA(isA<DioException>()));
    expect(adapter.calls, 1);
  });
}

Dio _dio(_FlakyAdapter adapter) {
  final dio = Dio();
  dio.interceptors.add(
    NetworkRetryInterceptor(
      dio,
      baseDelay: Duration.zero,
      maxDelay: Duration.zero,
      random: _ZeroRandom(),
    ),
  );
  dio.httpClientAdapter = adapter;
  return dio;
}

class _ZeroRandom implements Random {
  @override
  bool nextBool() => false;

  @override
  double nextDouble() => 0;

  @override
  int nextInt(int max) => 0;
}

class _FlakyAdapter implements HttpClientAdapter {
  _FlakyAdapter({required this.failures, this.failStatus});

  int failures;
  final int? failStatus;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    if (calls <= failures) {
      if (failStatus != null) {
        return ResponseBody.fromString(
          'error',
          failStatus!,
          headers: {
            Headers.contentTypeHeader: [Headers.textPlainContentType],
          },
        );
      }
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'offline',
      );
    }
    return ResponseBody.fromString(
      'ok',
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.textPlainContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
