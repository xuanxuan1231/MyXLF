import 'dart:convert';

import 'package:dio/dio.dart';

import '../config.dart';
import '../models/icourse_models.dart';
import 'app_log.dart';
import 'icourse_client.dart';
import 'network_retry.dart';

/// 评分复核提交结果。
class IcourseDisputeSubmitResult {
  const IcourseDisputeSubmitResult({
    required this.success,
    required this.message,
  });

  final bool success;
  final String message;
}

/// 评分复核（成绩异议）服务。
///
/// 站点插件 `local_dispute` 没有加入 `moodle_mobile_app` Web Service，
/// 只能通过网页的 `core/ajax` 调用。这里使用登录时保存的 privatetoken
/// 静默换取一个网页会话，再调用插件接口；整个过程不需要用户再次登录，
/// 也不依赖网页登录会话是否过期。
class IcourseDisputeService {
  IcourseDisputeService._();

  static final IcourseDisputeService instance = IcourseDisputeService._();

  static const String _userAgent = 'MoodleMobile';
  static const Duration _sessionTtl = Duration(minutes: 45);
  static const Duration _autologinLockout = Duration(minutes: 6);

  _DisputeSession? _session;
  DateTime? _lockedUntil;
  String? _lockoutToken;

  bool get _canRequest {
    final client = IcourseClient.instance;
    return client.canUseWebPlugin && client.profile?.userId != null;
  }

  /// 一次测验的复核记录。
  ///
  /// 网页端只会在教师处理（改分）后返回记录，未处理的异议不会出现在这里。
  Future<List<IcourseDisputeRecord>> fetchHistory({
    required int attemptId,
    required int courseModule,
  }) async {
    if (!_canRequest) return const [];
    final session = await _ensureSession();
    final html = await _fetchReviewHtml(
      session,
      attemptId: attemptId,
      courseModule: courseModule,
    );
    return IcourseDisputeRecord.parseHistory(html);
  }

  /// 提交成绩异议。
  Future<IcourseDisputeSubmitResult> submitDispute({
    required int courseModule,
    required int attemptId,
    required int slot,
    required int questionId,
    double? selfGrade,
    String selfComment = '',
  }) async {
    if (!_canRequest) {
      throw const IcourseAuthException('评分复核需要重新登录未来学苑');
    }
    final args = <String, dynamic>{
      'cmid': courseModule,
      'attemptid': attemptId,
      'slot': slot,
      'questionid': questionId,
      if (selfGrade != null) 'selfgrade': selfGrade,
      'selfcomment': selfComment,
    };
    final payload = [
      {'index': 0, 'methodname': 'local_dispute_submit_dispute', 'args': args},
    ];

    final session = await _ensureSession();
    final first = await _postAjax(session, payload);
    if (!_looksLikeLoginPage(first)) {
      return _parseSubmitResponse(first);
    }

    // 网页会话被站点清理时，重新换一次会话再试。
    _session = null;
    final retrySession = await _ensureSession(forceKey: true);
    final second = await _postAjax(retrySession, payload);
    return _parseSubmitResponse(second);
  }

  Future<_DisputeSession> _ensureSession({bool forceKey = false}) async {
    final client = IcourseClient.instance;
    final token = client.token?.trim() ?? '';
    final privateToken = client.privateToken?.trim() ?? '';
    final userId = client.profile?.userId;
    if (token.isEmpty || privateToken.isEmpty || userId == null) {
      throw const IcourseAuthException('评分复核需要重新登录未来学苑');
    }
    final cached = _session;
    if (!forceKey &&
        cached != null &&
        cached.token == token &&
        !cached.isExpired) {
      return cached;
    }
    if (_lockedUntil != null && _lockoutToken != token) {
      _lockedUntil = null;
      _lockoutToken = null;
    }
    if (_lockedUntil != null && DateTime.now().isBefore(_lockedUntil!)) {
      final minutes = _lockedUntil!.difference(DateTime.now()).inMinutes + 1;
      throw IcourseException(
        'Moodle 限制每 6 分钟生成一次自动登录密钥，请约 $minutes 分钟后再试',
        code: 'autologinkeygenerationlockout',
      );
    }

    final key = await _requestAutologinKey(token, privateToken);
    final session = await _autologin(key: key, userId: userId, token: token);
    _session = session;
    return session;
  }

  /// 创建带自动重试拦截器的临时 Dio。
  ///
  /// 默认只有 GET 重试；自动登录密钥与评分异议提交都是 POST，不会自动重发。
  Dio _createDio(BaseOptions options) {
    final dio = Dio(options);
    dio.interceptors.add(NetworkRetryInterceptor(dio));
    return dio;
  }

  Future<String> _requestAutologinKey(String token, String privateToken) async {
    final dio = _createDio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 30),
        followRedirects: true,
        validateStatus: (status) => status != null && status < 500,
        headers: {'User-Agent': _userAgent},
      ),
    );
    try {
      final response = await dio.post<String>(
        kIcourseRestUrl,
        data: {
          'wstoken': token,
          'wsfunction': 'tool_mobile_get_autologin_key',
          'moodlewsrestformat': 'json',
          'privatetoken': privateToken,
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          responseType: ResponseType.plain,
          // 生成密钥有 6 分钟冷却限制，超时不能自动重发。
          extra: const {kNoRetryRequestExtra: true},
        ),
      );
      final map = _decodeJsonObject(response.data ?? '');
      final code = map['errorcode']?.toString() ?? '';
      if (code == 'autologinkeygenerationlockout') {
        _lockedUntil = DateTime.now().add(_autologinLockout);
        _lockoutToken = token;
        throw const IcourseException(
          'Moodle 限制每 6 分钟生成一次自动登录密钥，请稍后再试',
          code: 'autologinkeygenerationlockout',
        );
      }
      if (map['exception'] != null || code == 'invalidprivatetoken') {
        throw IcourseAuthException(
          _messageOf(map, fallback: '评分复核登录凭证已失效，请重新登录未来学苑'),
          code: code,
        );
      }
      final key = map['key']?.toString().trim() ?? '';
      if (key.isEmpty) {
        throw const IcourseException('未来学苑没有返回可用的自动登录密钥');
      }
      return key;
    } on DioException catch (e) {
      throw IcourseNetworkException(_networkMessage(e));
    }
  }

  Future<_DisputeSession> _autologin({
    required String key,
    required int userId,
    required String token,
  }) async {
    final dio = _createDio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 30),
        followRedirects: false,
        validateStatus: (status) => status != null && status < 400,
        headers: {'User-Agent': _userAgent},
      ),
    );
    final uri = Uri.parse(
      '$kIcourseBaseUrl/admin/tool/mobile/autologin.php',
    ).replace(queryParameters: {'userid': '$userId', 'key': key});
    try {
      final response = await dio.get<String>(
        uri.toString(),
        options: Options(responseType: ResponseType.plain),
      );
      final cookie = _cookieOf(response.headers);
      if (cookie.isEmpty) {
        throw const IcourseException('未来学苑没有返回登录会话');
      }
      final location =
          response.headers.value('location') ?? '$kIcourseBaseUrl/';
      final redirect = Uri.tryParse(location) ?? Uri.parse('$kIcourseBaseUrl/');
      final target = redirect.hasScheme
          ? redirect
          : Uri.parse(kIcourseBaseUrl).resolveUri(redirect);
      final html = await _getHtml(target.toString(), cookie);
      if (_looksLikeLoginPage(html)) {
        throw const IcourseAuthException('未来学苑自动登录失败，请重新登录');
      }
      final sesskey = _sesskeyOf(html);
      if (sesskey.isEmpty) {
        throw const IcourseException('未来学苑登录会话无效，请稍后重试');
      }
      return _DisputeSession(
        token: token,
        cookie: cookie,
        sesskey: sesskey,
        createdAt: DateTime.now(),
      );
    } on DioException catch (e) {
      throw IcourseNetworkException(_networkMessage(e));
    }
  }

  Future<String> _fetchReviewHtml(
    _DisputeSession session, {
    required int attemptId,
    required int courseModule,
  }) async {
    final uri = Uri.parse('$kIcourseBaseUrl/mod/quiz/review.php').replace(
      queryParameters: {
        'attempt': '$attemptId',
        if (courseModule > 0) 'cmid': '$courseModule',
      },
    );
    final html = await _getHtml(uri.toString(), session.cookie);
    if (_looksLikeLoginPage(html)) {
      _session = null;
      final retry = await _ensureSession(forceKey: true);
      final retryHtml = await _getHtml(uri.toString(), retry.cookie);
      if (_looksLikeLoginPage(retryHtml)) {
        throw const IcourseAuthException('未来学苑登录会话已过期，请重新登录');
      }
      return retryHtml;
    }
    return html;
  }

  Future<String> _getHtml(String url, String cookie) async {
    final dio = _createDio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 30),
        followRedirects: true,
        validateStatus: (status) => status != null && status < 500,
        headers: {'User-Agent': _userAgent, 'Cookie': cookie},
      ),
    );
    try {
      final response = await dio.get<String>(
        url,
        options: Options(responseType: ResponseType.plain),
      );
      return response.data ?? '';
    } on DioException catch (e) {
      AppLog.instance.warn(
        '未来学苑评分复核页面请求失败',
        attributes: {
          'type': e.type.name,
          'status': '${e.response?.statusCode ?? ''}',
        },
      );
      throw IcourseNetworkException(_networkMessage(e));
    }
  }

  Future<String> _postAjax(
    _DisputeSession session,
    List<Map<String, dynamic>> payload,
  ) async {
    final dio = _createDio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 30),
        followRedirects: true,
        validateStatus: (status) => status != null && status < 500,
        headers: {'User-Agent': _userAgent, 'Cookie': session.cookie},
      ),
    );
    final uri = Uri.parse(
      '$kIcourseBaseUrl/lib/ajax/service.php',
    ).replace(queryParameters: {'sesskey': session.sesskey});
    try {
      final response = await dio.post<String>(
        uri.toString(),
        data: jsonEncode(payload),
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.plain,
          // 提交成绩异议有副作用，不能自动重发。
          extra: const {kNoRetryRequestExtra: true},
        ),
      );
      return response.data ?? '';
    } on DioException catch (e) {
      throw IcourseNetworkException(_networkMessage(e));
    }
  }

  IcourseDisputeSubmitResult _parseSubmitResponse(String text) {
    if (_looksLikeLoginPage(text)) {
      throw const IcourseAuthException('未来学苑登录会话已过期，请重新登录');
    }
    try {
      final decoded = jsonDecode(text);
      if (decoded is List && decoded.isNotEmpty) {
        final first = decoded.first;
        if (first is Map) {
          if (first['error'] == true) {
            final exception = first['exception'];
            if (exception is Map) {
              final code = exception['errorcode']?.toString() ?? '';
              final message = exception['message']?.toString() ?? '提交失败';
              if (code == 'accessexception' || code == 'servicerequireslogin') {
                throw IcourseAuthException(message, code: code);
              }
              throw IcourseException(message, code: code);
            }
            throw const IcourseException('提交失败，请稍后重试');
          }
          final data = first['data'];
          if (data is Map) {
            return IcourseDisputeSubmitResult(
              success: data['success'] == true,
              message: data['message']?.toString() ?? '提交成功',
            );
          }
        }
      }
    } on FormatException {
      // 落到下面统一提示。
    }
    throw const IcourseException('提交失败，请稍后重试');
  }

  Map<String, dynamic> _decodeJsonObject(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        return decoded.map((key, value) => MapEntry(key.toString(), value));
      }
    } catch (_) {
      // 继续使用空对象，由调用方给出通用错误。
    }
    return const {};
  }

  String _messageOf(Map<String, dynamic> map, {required String fallback}) {
    final message = map['message']?.toString().trim() ?? '';
    return message.isEmpty ? fallback : message;
  }

  String _cookieOf(Headers headers) {
    final values = headers.map['set-cookie'] ?? const <String>[];
    // 同一个 Cookie 名可能出现多次（例如先删除旧会话、再写入新会话），
    // 与浏览器行为一致：保留最后一个值。
    final cookies = <String, String>{};
    for (final value in values) {
      for (final part in value.split(',')) {
        final first = part.split(';').first.trim();
        final equals = first.indexOf('=');
        if (equals <= 0) continue;
        final name = first.substring(0, equals).trim();
        if (name.toLowerCase() == 'expires') continue;
        final lower = part.toLowerCase();
        final deleted =
            first.toLowerCase().endsWith('=deleted') ||
            lower.contains('max-age=0') ||
            lower.contains('expires=thu, 01 jan 1970');
        if (deleted) {
          cookies.remove(name);
        } else {
          cookies[name] = first;
        }
      }
    }
    return cookies.values.join('; ');
  }

  String _sesskeyOf(String html) {
    for (final pattern in [
      RegExp(r'"sesskey"\s*:\s*"([^"]+)"'),
      RegExp(r'name="sesskey"\s+value="([^"]+)"'),
      RegExp(r'sesskey=([A-Za-z0-9]+)'),
    ]) {
      final match = pattern.firstMatch(html);
      if (match != null) return match.group(1) ?? '';
    }
    return '';
  }

  bool _looksLikeLoginPage(String text) {
    if (!text.trimLeft().startsWith('<')) return false;
    return text.contains('page-login-index') ||
        text.contains('name="logintoken"') ||
        text.contains('class="loginform"');
  }

  String _networkMessage(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.sendTimeout:
        return '连接未来学苑超时，请稍后重试';
      case DioExceptionType.connectionError:
        return '无法连接未来学苑，请检查网络';
      default:
        return '未来学苑请求失败，请稍后重试';
    }
  }
}

class _DisputeSession {
  _DisputeSession({
    required this.token,
    required this.cookie,
    required this.sesskey,
    required this.createdAt,
  });

  final String token;
  final String cookie;
  final String sesskey;
  final DateTime createdAt;

  bool get isExpired =>
      DateTime.now().difference(createdAt) > IcourseDisputeService._sessionTtl;
}

/// 供界面日志使用：不要把 cookie / token 写进日志。
void logDisputeError(String action, Object error) {
  AppLog.instance.warn(
    '未来学苑评分复核$action失败',
    attributes: {'error': error.toString()},
  );
}
