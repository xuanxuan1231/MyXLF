import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';

/// 标记请求可以安全重试。
///
/// 默认只重试 GET / HEAD / OPTIONS 等幂等方法；POST 等有副作用的请求
/// 必须由调用方显式标记，例如星立方的只读 DWR 查询、未来学苑的只读
/// Web Service 查询。
const String kRetryableRequestExtra = 'xlf_retryable';

/// 显式禁止重试。
///
/// 登录、解锁、提交工单、评分复核提交等请求即使方法可重试，也应带上
/// 此标记，避免超时后重发导致重复副作用或触发账号锁定。
const String kNoRetryRequestExtra = 'xlf_no_retry';

const String _retryAttemptExtra = 'xlf_network_retry_attempt';

/// 是否为可自动重试的网络异常。
///
/// 只覆盖连接失败、超时和明确可重试的 HTTP 状态码；取消、证书错误、
/// 4xx 业务错误等不重试。
bool isRetryableDioException(DioException error) {
  switch (error.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
    case DioExceptionType.connectionError:
      return true;
    case DioExceptionType.badResponse:
      return isRetryableStatusCode(error.response?.statusCode);
    case DioExceptionType.cancel:
    case DioExceptionType.badCertificate:
    case DioExceptionType.unknown:
    case DioExceptionType.transformTimeout:
      return false;
  }
}

/// 明确可重试的 HTTP 状态码。
bool isRetryableStatusCode(int? status) {
  if (status == null) return false;
  return status == 408 ||
      status == 425 ||
      status == 429 ||
      status == 502 ||
      status == 503 ||
      status == 504;
}

/// 网络请求自动重试拦截器。
///
/// 采用指数退避 + 抖动，默认最多额外重试 2 次（共 3 次请求）。
/// 是否允许重试由请求方法、[kRetryableRequestExtra] / [kNoRetryRequestExtra]
/// 共同决定；每次重试都会重新经过完整的拦截器链，因此 Cookie、会话恢复
/// 等逻辑仍然生效。
class NetworkRetryInterceptor extends Interceptor {
  NetworkRetryInterceptor(
    this._dio, {
    this.maxRetries = 2,
    this.baseDelay = const Duration(milliseconds: 300),
    this.maxDelay = const Duration(seconds: 4),
    Random? random,
  }) : _random = random ?? Random();

  final Dio _dio;

  /// 最多额外重试次数（不含首次请求）。
  final int maxRetries;

  final Duration baseDelay;
  final Duration maxDelay;
  final Random _random;

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final options = err.requestOptions;
    if (!_canRetry(options) || !isRetryableDioException(err)) {
      handler.next(err);
      return;
    }
    final attempt = _attemptOf(options);
    if (attempt >= maxRetries) {
      handler.next(err);
      return;
    }
    options.extra[_retryAttemptExtra] = attempt + 1;
    await _delay(
      _delayFor(attempt, err.response?.headers),
      options.cancelToken,
    );
    if (options.cancelToken?.isCancelled ?? false) {
      handler.next(err);
      return;
    }
    try {
      final response = await _dio.fetch<dynamic>(options);
      handler.resolve(response);
    } on DioException catch (e) {
      handler.next(e);
    } catch (_) {
      handler.next(err);
    }
  }

  @override
  Future<void> onResponse(
    Response response,
    ResponseInterceptorHandler handler,
  ) async {
    final options = response.requestOptions;
    if (!_canRetry(options) || !isRetryableStatusCode(response.statusCode)) {
      handler.next(response);
      return;
    }
    final attempt = _attemptOf(options);
    if (attempt >= maxRetries) {
      handler.next(response);
      return;
    }
    options.extra[_retryAttemptExtra] = attempt + 1;
    await _delay(_delayFor(attempt, response.headers), options.cancelToken);
    if (options.cancelToken?.isCancelled ?? false) {
      handler.next(response);
      return;
    }
    try {
      final retried = await _dio.fetch<dynamic>(options);
      handler.resolve(retried);
    } on DioException catch (e) {
      handler.reject(e);
    } catch (_) {
      handler.next(response);
    }
  }

  bool _canRetry(RequestOptions options) {
    if (options.extra[kNoRetryRequestExtra] == true) return false;
    final method = options.method.toUpperCase();
    final idempotent =
        method == 'GET' || method == 'HEAD' || method == 'OPTIONS';
    if (!idempotent && options.extra[kRetryableRequestExtra] != true) {
      return false;
    }
    // 一次性流 / 已编码的 FormData 无法安全重放。
    final data = options.data;
    if (data is Stream || (data is FormData && data.isFinalized)) {
      return false;
    }
    return true;
  }

  int _attemptOf(RequestOptions options) {
    final value = options.extra[_retryAttemptExtra];
    return value is int ? value : 0;
  }

  Duration _delayFor(int attempt, Headers? headers) {
    final retryAfter = _parseRetryAfter(headers?.value('retry-after'));
    if (retryAfter != null) {
      if (retryAfter.isNegative) return Duration.zero;
      return retryAfter > maxDelay ? maxDelay : retryAfter;
    }
    final exponentialMs = baseDelay.inMilliseconds * (1 << attempt);
    final cappedMs = min(exponentialMs, maxDelay.inMilliseconds);
    // 50% - 100% 抖动，避免多个请求同时恢复造成惊群。
    final jitter = 0.5 + _random.nextDouble() * 0.5;
    return Duration(milliseconds: (cappedMs * jitter).round());
  }

  Duration? _parseRetryAfter(String? value) {
    if (value == null) return null;
    final seconds = int.tryParse(value.trim());
    if (seconds == null) return null;
    return Duration(seconds: seconds);
  }

  Future<void> _delay(Duration delay, CancelToken? cancelToken) async {
    if (delay <= Duration.zero) return;
    if (cancelToken == null) {
      await Future<void>.delayed(delay);
      return;
    }
    await Future.any<void>([
      Future<void>.delayed(delay),
      cancelToken.whenCancel.then<void>((_) {}),
    ]);
  }
}
