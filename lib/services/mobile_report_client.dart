import 'package:dio/dio.dart';

import '../config.dart';
import 'network_retry.dart';
import 'xlf_exceptions.dart';

/// 标记移动版报告请求：跳过公共会话守卫，由调用方自行处理微信端登录。
const String kAuxRequestExtra = 'xlf_aux_request';

/// 微信端登录所需的最小凭据。
class MobileReportCredentials {
  const MobileReportCredentials({
    required this.username,
    required this.password,
    required this.schoolId,
    required this.classId,
  });

  final String username;
  final String password;
  final String schoolId;
  final String classId;
}

/// 移动版报告传输层。
///
/// 与桌面版接口分开维护：
/// 1. 登录 `/wxtqweb`（明文账号密码 + 班级）；
/// 2. 用 `?showReportForTqWeb` 换取移动报告入口票据；
/// 3. 通过 `showTestReport` 切到目标考试；
/// 4. 通过 `showSubjectStudentReport` 拉取带年级统计的学科报告。
class MobileReportClient {
  MobileReportClient({
    required Dio dio,
    required MobileReportCredentials credentials,
  }) : _dio = dio,
       _credentials = credentials;

  final Dio _dio;
  final MobileReportCredentials _credentials;

  bool _sessionReady = false;

  /// 清除微信端会话标记（登出 / 切换账号时调用）。
  void reset() {
    _sessionReady = false;
  }

  /// 拉取移动版学科报告 HTML。
  Future<String> fetchSubjectReportHtml({
    required String testId,
    required String paperId,
    required String subjectName,
  }) async {
    await _ensureSession();

    var location = await _reportLocation();
    if (location == null) {
      // 微信端会话可能已失效，重登一次再试。
      _sessionReady = false;
      await _ensureSession();
      location = await _reportLocation();
    }
    if (location == null) {
      throw const XlfException('移动版报告入口异常，请稍后重试');
    }

    // 入口页里带着票据 param 与用户信息。
    final totalHtml = await _get(location);
    _ensureAllowed(totalHtml);

    final param = _hiddenValue(totalHtml, 'param');
    if (param == null || param.isEmpty) {
      throw const XlfException('移动版报告缺少访问票据');
    }
    final calls = _subjectCalls(totalHtml);
    if (calls.isEmpty) {
      throw const XlfException('移动版报告缺少用户信息');
    }
    final user = calls.first;

    // 切到目标考试（入口页默认是最新一场）。
    final testHtml = await _postForm('$kMobileReportUrl?showTestReport', {
      'testId': testId,
      'userId': user['userId'] ?? '',
      'userType': user['userType'] ?? '',
      'name': user['name'] ?? '',
      'userName': user['userName'] ?? '',
      'schoolId': user['schoolId'] ?? '',
      'schoolName': user['schoolName'] ?? '',
      'className': user['className'] ?? '',
      'param': param,
    });
    _ensureAllowed(testHtml);

    final args = _subjectCall(
      testHtml,
      paperId: paperId,
      subjectName: subjectName,
    );
    if (args == null) {
      throw const XlfException('移动版报告中未找到该科目');
    }

    final html = await _postForm('$kMobileReportUrl?showSubjectStudentReport', {
      ...args,
      'param': param,
    });
    _ensureAllowed(html);
    return html;
  }

  /// 确保微信端会话可用；必要时用保存的账号密码登录。
  Future<void> _ensureSession() async {
    if (_sessionReady) return;

    final landing = await _get(kWeChatReportCardUrl);
    if (!_isLoginPage(landing)) {
      _sessionReady = true;
      return;
    }

    // 登录表单提交会建立会话，不能自动重试（retryable 默认 false）。
    final response = await _postFormResponse(kWeChatLoginCheckUrl, {
      'j_username': _credentials.username,
      'j_password': _credentials.password,
      if (_credentials.schoolId.isNotEmpty && _credentials.classId.isNotEmpty)
        'select_sty': '${_credentials.classId}_${_credentials.schoolId}',
    }, followRedirects: false);
    final location = response.headers.value('location') ?? '';
    if (location.isEmpty || location.contains('login.jsp')) {
      throw const XlfException('移动版报告登录失败');
    }

    // 用登录后的落地页确认会话真的建立成功。
    final check = await _get(kWeChatReportCardUrl);
    if (_isLoginPage(check)) {
      throw const XlfException('移动版报告登录失败');
    }
    _sessionReady = true;
  }

  /// `?showReportForTqWeb` 返回的移动报告入口地址（绝对 URL）。
  Future<String?> _reportLocation() async {
    final response = await _dio.get(
      '$kWeChatReportCardUrl?showReportForTqWeb',
      options: _options(followRedirects: false),
    );
    final location = response.headers.value('location');
    if (location == null || location.isEmpty) return null;
    // 会话失效时会跳回微信端登录页 / 成绩单入口，而不是移动报告页。
    if (!location.contains('ShowReportForMobileAction')) return null;

    final parsed = Uri.parse(location);
    if (parsed.hasScheme) {
      // 平台返回的是上游绝对地址；统一改写到 API 同源，
      // Web 反向代理部署时才能继续走代理，而不是打回上游主机。
      final base = Uri.parse(kBaseUrl);
      final authority = base.hasPort
          ? '${base.scheme}://${base.host}:${base.port}'
          : '${base.scheme}://${base.host}';
      final query = parsed.hasQuery ? '?${parsed.query}' : '';
      return '$authority${parsed.path}$query';
    }
    if (location.startsWith('/')) {
      return '${Uri.parse(kBaseUrl).origin}$location';
    }
    return location;
  }

  Future<String> _get(String url) async {
    final response = await _dio.get(url, options: _options());
    return response.data.toString();
  }

  Future<String> _postForm(String url, Map<String, String> fields) async {
    // 报告入口 / 切换考试 / 拉取报告都是只读查询，可安全重试。
    final response = await _postFormResponse(url, fields, retryable: true);
    return response.data.toString();
  }

  Future<Response<dynamic>> _postFormResponse(
    String url,
    Map<String, String> fields, {
    bool followRedirects = true,
    bool retryable = false,
  }) {
    return _dio.post(
      url,
      data: fields,
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        responseType: ResponseType.plain,
        followRedirects: followRedirects,
        extra: {
          kAuxRequestExtra: true,
          if (retryable) kRetryableRequestExtra: true,
        },
      ),
    );
  }

  Options _options({bool followRedirects = true}) {
    return Options(
      responseType: ResponseType.plain,
      followRedirects: followRedirects,
      extra: const {kAuxRequestExtra: true},
    );
  }

  static bool _isLoginPage(String html) =>
      html.contains('id="loginForm"') || html.contains("id='loginForm'");

  static void _ensureAllowed(String html) {
    if (html.contains('身份认证失败') ||
        (html.contains('提示页面') && html.contains('操作出现问题'))) {
      throw const XlfException('移动版报告访问被拒绝，请稍后重试');
    }
  }

  /// 读取隐藏域的值（兼容 value 使用单/双引号）。
  static String? _hiddenValue(String html, String name) {
    final tag = RegExp(
      '<input[^>]*name=["\']${RegExp.escape(name)}["\'][^>]*>',
      caseSensitive: false,
    ).firstMatch(html)?.group(0);
    if (tag == null) return null;
    return RegExp(
      'value=["\']([^"\']*)["\']',
      caseSensitive: false,
    ).firstMatch(tag)?.group(1);
  }

  /// 移动版报告用 `subjectReport2(...)` 携带科目入口参数。
  static const List<String> _argNames = [
    'paperId',
    'subjectName',
    'score',
    'scoreTotal',
    'levelId',
    'levelName',
    'userId',
    'userType',
    'name',
    'userName',
    'schoolId',
    'schoolName',
    'testId',
    'className',
    'testScoreLevel',
  ];

  static List<Map<String, String>> _subjectCalls(String html) {
    final calls = <Map<String, String>>[];
    // 只匹配以数字 paperId 开头的调用，避开函数定义。
    final regex = RegExp(r'subjectReport2\((\d+),([\s\S]*?)\);');
    for (final match in regex.allMatches(html)) {
      final args = _splitArgs('${match.group(1)},${match.group(2)}');
      if (args.length < _argNames.length) continue;
      calls.add({
        for (var i = 0; i < _argNames.length; i++) _argNames[i]: args[i],
      });
    }
    return calls;
  }

  static Map<String, String>? _subjectCall(
    String html, {
    required String paperId,
    required String subjectName,
  }) {
    final calls = _subjectCalls(html);
    for (final call in calls) {
      if (call['paperId'] == paperId) return call;
    }
    for (final call in calls) {
      if (call['subjectName'] == subjectName) return call;
    }
    return null;
  }

  /// 按逗号切分 JS 参数，忽略引号内的逗号。
  static List<String> _splitArgs(String text) {
    final args = <String>[];
    final buffer = StringBuffer();
    String? quote;
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (quote != null) {
        if (ch == '\\' && i + 1 < text.length) {
          buffer.write(text[i + 1]);
          i++;
          continue;
        }
        if (ch == quote) {
          quote = null;
          continue;
        }
        buffer.write(ch);
      } else if (ch == '"' || ch == "'") {
        quote = ch;
      } else if (ch == ',') {
        args.add(buffer.toString().trim());
        buffer.clear();
      } else {
        buffer.write(ch);
      }
    }
    args.add(buffer.toString().trim());
    return args;
  }
}
