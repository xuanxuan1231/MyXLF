import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';

import '../config.dart';
import '../models/models.dart';
import 'mobile_report_client.dart';
import 'aes_crypto.dart';
import 'app_log.dart';
import 'dio_platform.dart';
import 'network_retry.dart';
import 'parsers.dart';
import 'xlf_exceptions.dart';
import 'xlf_telemetry.dart';

export 'xlf_exceptions.dart';

/// 登录结果（含平台返回的用户基本信息）。
class LoginResult {
  LoginResult({
    required this.schoolName,
    required this.className,
    required this.userId,
    required this.schoolId,
    required this.classId,
  });

  final String schoolName;
  final String className;
  final String userId;
  final String schoolId;
  final String classId;

  /// 从已保存档案构造登录结果；只登录未来学苑的档案没有星立方信息时
  /// 各字段为空，页面会回退到档案自身保存的资料。
  factory LoginResult.fromAccount(Account account) {
    return LoginResult(
      schoolName: account.schoolName ?? '',
      className: account.className ?? '',
      userId: account.userId ?? '',
      schoolId: account.schoolId ?? '',
      classId: account.classId ?? '',
    );
  }
}

/// 校验用户重新输入的密码；返回一次校验结果。
typedef XlfReauthVerifier = Future<XlfReauthResult> Function(String password);

/// 会话过期后的交互式重新登录入口（由界面层注入）。
typedef XlfReauthPrompt =
    Future<bool> Function(String username, XlfReauthVerifier verify);

/// 重新登录成功后保存新密码（由界面层注入）。
typedef XlfCredentialsRefreshed =
    Future<void> Function(String username, String password);

/// 登录来源，作为 `Login Succeeded` / `Login Failed` 事件属性 `source`，
/// 用于区分用户主动登录与自动流程（装机 / 切换账号 / 会话恢复）。
enum LoginSource {
  manual('manual'),
  auto('auto'),
  switchAccount('switch_account'),
  sessionRecovery('session_recovery');

  const LoginSource(this.value);

  /// 上报给 PostHog 的取值（snake_case，避免依赖枚举名）。
  final String value;
}

/// MyXLF 客户端：负责登录、会话保持与页面抓取。
class XlfClient {
  XlfClient._();

  static final XlfClient instance = XlfClient._();

  late Dio _dio;
  final CookieJar _cookieJar = CookieJar();

  /// 当前登录账号（用于会话过期后静默重登）。
  String? _username;
  String? _password;

  /// 登录时平台返回的学校 / 班级 / 用户 ID。
  ///
  /// 微信端登录需要用它选择班级（`classId_schoolId`）。用户 ID 还用于区分
  /// 同名甚至同密码的不同学生，不能只看登录名。
  String? _schoolId;
  String? _classId;
  String? _userId;

  /// 移动版报告传输层；与桌面版会话分开维护。
  MobileReportClient? _mobileClient;

  /// 会话恢复的并发合并：多个过期请求共享同一次恢复结果。
  Future<XlfException?>? _sessionRecoveryFuture;

  /// 已确认被锁定的账号，避免反复自动尝试登录。显式登录成功后会清除。
  String? _lockedUsername;
  String? _lockedMessage;

  /// 保存的密码已被平台拒绝后，不要继续拿它自动重登，直接询问用户。
  bool _credentialsRejected = false;

  /// 典型答卷缓存：避免题号导航与题目详情重复请求同一份页面。
  final Map<String, TypicalAnswerSheet> _typicalSheetCache = {};
  final Map<String, List<TypicalAnswerImage>> _typicalImageCache = {};

  /// 会话过期时弹出「重新登录」对话框；未注入时只能提示登录失效。
  XlfReauthPrompt? reauthPrompt;

  /// 账号被锁定时展示明确提示；未注入时静默处理。
  Future<void> Function(String message)? accountLockedNotice;

  /// 用户重新登录成功后写回安全存储。
  XlfCredentialsRefreshed? onCredentialsRefreshed;

  Dio get dio => _dio;

  /// 当前登录账号。
  String? get currentUsername => _username;

  /// 当前登录账号的平台用户 ID / 学校 ID（登录成功后才有）。
  String? get currentUserId => _userId;
  String? get currentSchoolId => _schoolId;

  /// 可用于隔离离线缓存的稳定身份；缺少平台 ID 时退回登录名。
  String get currentCacheIdentity {
    final id = _userId?.trim() ?? '';
    if (id.isEmpty) return _username ?? '';
    final school = _schoolId?.trim() ?? '';
    return school.isEmpty ? 'id:$id' : 'school:$school:$id';
  }

  /// 当前会话是否属于指定的星立方用户。
  ///
  /// [userId] 为空表示调用方无法提供 ID，此时只能由调用方再用登录名兜底。
  bool matchesCurrentXlfUser({String? userId, String? schoolId}) {
    final targetId = userId?.trim() ?? '';
    if (targetId.isEmpty) return _username != null;
    final currentId = _userId?.trim() ?? '';
    if (currentId.isEmpty || currentId != targetId) return false;
    final targetSchool = schoolId?.trim() ?? '';
    final currentSchool = _schoolId?.trim() ?? '';
    if (targetSchool.isNotEmpty &&
        currentSchool.isNotEmpty &&
        targetSchool != currentSchool) {
      return false;
    }
    return true;
  }

  /// 初始化（可重复调用以重置网络层）。
  void init() {
    _dio = Dio(
      BaseOptions(
        baseUrl: kBaseUrl,
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 30),
        followRedirects: true,
        // 测试服务器为自签名证书，需要忽略证书校验。
        validateStatus: (status) => status != null && status < 500,
      ),
    );

    // 平台差异：移动端 / 桌面端忽略自签名证书；Web 交给浏览器并携带凭据。
    configureHttpClient(_dio);

    // Web 的 Cookie 由浏览器管理（且禁止脚本写入 Cookie 头），
    // 不能再用本地 CookieJar 拼接请求头。
    if (!useBrowserCookieStore) {
      _dio.interceptors.add(CookieManager(_cookieJar));
    }
    // 会话过期检测 + 静默重登（须在 CookieManager 之后注册，以便重试时带上新 Cookie）。
    _dio.interceptors.add(_SessionGuardInterceptor(this));
    // 网络自动重试：仅幂等请求，登录等带副作用的请求显式排除。
    _dio.interceptors.add(NetworkRetryInterceptor(_dio));
    // 网络诊断：只记录失败与慢请求，且不包含查询参数 / 请求体。
    _dio.interceptors.add(_NetworkLogInterceptor());
  }

  /// 会话代数：每次登出自增。
  ///
  /// 登录在入队时记录当时的值，提交身份前比对；不一致说明期间已经登出，
  /// 本次登录结果必须丢弃，否则会出现「界面已回到登录页但客户端仍处于登录状态」。
  int _sessionGeneration = 0;

  /// 清空会话 Cookie（切换账号或退出时使用）。
  Future<void> clearSession() async {
    // 立即作废所有在途 / 排队中的登录，避免它们完成后又把身份写回来。
    _sessionGeneration++;
    // 再等它们结束才清 Cookie：否则登录响应可能在清理之后又写入会话。
    await _loginQueue;
    await _cookieJar.deleteAll();
    _username = null;
    _password = null;
    _schoolId = null;
    _classId = null;
    _userId = null;
    _mobileClient = null;
    _lockedUsername = null;
    _lockedMessage = null;
    _credentialsRejected = false;
    _typicalSheetCache.clear();
    _typicalImageCache.clear();
    AppLog.instance.info('已清除登录会话');
  }

  /// 清除 Cookie，但保留当前账号身份，供 [login] 重新认证使用。
  Future<void> _clearCookies() async {
    _mobileClient?.reset();
    await _cookieJar.deleteAll();
  }

  /// 会话 Cookie 的作用范围（登录与业务请求都在同一主机）。
  static final Uri _cookieScope = Uri.parse(kBaseUrl);

  /// 抓取 Cookie 快照时探测的地址。
  ///
  /// Cookie 按路径前缀匹配，只探测站点根地址（`/tqweb`）会漏掉
  /// `Path=/tqweb/demo` 等更深路径下的 Cookie，因此逐个覆盖。
  static final List<Uri> _cookieProbeScopes = [
    _cookieScope,
    Uri.parse(kLoginUrl),
    Uri.parse(kDwrFindUnitUrl),
    Uri.parse(kHomeUrl),
    Uri.parse(kStudentReportUrl),
    Uri.parse(kSubjectReportUrl),
    Uri.parse(kAccountInfoUrl),
    Uri.parse(kWeChatReportCardUrl),
  ];

  /// 备份当前会话 Cookie（登录失败时回滚用）。
  Future<List<Cookie>> _snapshotCookies() async {
    final seen = <String>{};
    final cookies = <Cookie>[];
    for (final scope in _cookieProbeScopes) {
      List<Cookie> found;
      try {
        found = await _cookieJar.loadForRequest(scope);
      } catch (_) {
        continue;
      }
      for (final cookie in found) {
        // 同一 Cookie 可能被多个探测地址命中，按名称 / 域 / 路径去重。
        if (seen.add('${cookie.name}|${cookie.domain}|${cookie.path}')) {
          cookies.add(cookie);
        }
      }
    }
    return cookies;
  }

  /// 恢复之前备份的会话 Cookie（登录失败回滚用）。
  Future<void> _restoreCookies(List<Cookie> cookies) async {
    try {
      // 先清掉失败尝试写入的 Cookie：只追加的话，深层路径上的新会话
      // （例如 Path=/tqweb/demo）会残留下来，后续请求可能带上半死的会话。
      await _cookieJar.deleteAll();
      if (cookies.isEmpty) return;
      // 写入不受路径过滤，Cookie 自带的 domain / path 会原样保留。
      await _cookieJar.saveFromResponse(_cookieScope, cookies);
    } catch (_) {
      // 恢复失败时等同于未登录状态，由界面层的错误提示兜底。
    }
  }

  /// 记录账号锁定状态。
  ///
  /// 只对本机当前账号生效：切换到其他账号失败时不应污染当前会话的锁定标记。
  void _noteLocked(String username, String message) {
    if (_username != null && _username != username) return;
    _lockedUsername = username;
    _lockedMessage = message;
  }

  /// 判断响应是否为「会话过期」页面（登录页或提示页）。
  bool _isSessionExpired(Response response) {
    final data = response.data;
    if (data is! String) return false;
    if (data.contains('j_acegi_security_check')) return true;
    if (data.contains('no_popem_error.jsp')) return true;
    if (data.contains('提示页面') && data.contains('操作出现问题')) return true;
    return false;
  }

  /// 会话过期后自动恢复；并发请求共享同一次恢复结果。
  Future<XlfException?> _recoverSession() {
    return _sessionRecoveryFuture ??= _doRecoverSession().whenComplete(() {
      _sessionRecoveryFuture = null;
    });
  }

  /// 成功登录的次数，用于识别「恢复会话期间账号已被切换」。
  int _loginEpoch = 0;

  Future<XlfException?> _doRecoverSession() async {
    final username = _username;
    final storedPassword = _password;
    if (username == null || storedPassword == null) {
      return const XlfSessionExpiredException();
    }
    AppLog.instance.info('会话已过期，开始自动恢复');
    // 记录恢复开始时的会话代数：期间一旦登出，本次恢复必须整体作废，
    // 不能再用残留的账号信息（包括弹对话框）把会话登回来。
    final generation = _sessionGeneration;
    final epoch = _loginEpoch;

    // 有登录正在进行（例如用户主动切换账号）时先等它结束，
    // 否则旧账号的恢复会把刚切好的新账号又换回去。
    await _loginQueue;
    if (generation != _sessionGeneration) {
      return const XlfSessionExpiredException();
    }
    if (_loginEpoch != epoch) {
      // 期间登录成功（含切换账号）：当前会话已是新的，直接重试原请求。
      return null;
    }
    if (_username != username || _password != storedPassword) {
      return const XlfSessionExpiredException();
    }

    if (_lockedUsername == username) {
      final error = XlfAccountLockedException(
        _lockedMessage ?? kAccountLockedMessage,
      );
      await _notifyLocked(error.message);
      return error;
    }

    // 1. 先尝试保存的密码。密码已被拒绝过就不再重复尝试。
    if (!_credentialsRejected) {
      try {
        await login(
          username,
          storedPassword,
          source: LoginSource.sessionRecovery,
          // 同名账号可能对应多个学籍，必须回到当前会话原本的学籍。
          preferredUserId: _userId,
          preferredSchoolId: _schoolId,
        );
        AppLog.instance.info('会话已自动恢复');
        return null;
      } on XlfAccountLockedException catch (e) {
        _lockedUsername = username;
        _lockedMessage = e.message;
        await _notifyLocked(e.message);
        return e;
      } on XlfSessionExpiredException {
        // 重登期间发生登出：这是会话作废，不是密码错误，不能拿去弹框。
        return const XlfSessionExpiredException();
      } on XlfAuthException {
        _credentialsRejected = true;
        AppLog.instance.warn('保存的密码已失效，需要重新输入');
      } on XlfAccountSelectionRequiredException {
        // 旧档案无法确定学籍：交给用户重新登录并选择，不能静默换一个。
        return const XlfSessionExpiredException('该账号对应多个学籍，请重新登录并选择');
      } on XlfException catch (e) {
        // 网络 / 平台格式异常：不要误报成密码错误，交给页面重试。
        AppLog.instance.warn(
          '会话自动恢复失败',
          attributes: {'type': e.runtimeType.toString()},
        );
        return e;
      }
    }

    // 静默重登可能已经失败很久，用户此时可能已经登出：不要再弹框。
    if (generation != _sessionGeneration) {
      return const XlfSessionExpiredException();
    }

    // 2. 保存的密码失效，原地请用户重新输入，而不是跳回登录页。
    final prompt = reauthPrompt;
    if (prompt == null) {
      return const XlfSessionExpiredException();
    }

    XlfException? terminalFailure;
    final succeeded = await prompt(username, (password) async {
      // 对话框打开期间用户已登出：即便提交了密码也不能把会话登回来。
      if (generation != _sessionGeneration) {
        return const XlfReauthResult.terminal();
      }
      if (password.isEmpty) {
        return const XlfReauthResult.retry('请输入密码');
      }
      try {
        // 用户在恢复对话框里重新输入密码：来源记为 manual。
        await login(
          username,
          password,
          source: LoginSource.manual,
          preferredUserId: _userId,
          preferredSchoolId: _schoolId,
        );
        await _persistRefreshedPassword(username, password);
        return const XlfReauthResult.success();
      } on XlfSessionExpiredException {
        // 提交期间发生登出：关闭对话框，不要继续重试。
        terminalFailure = const XlfSessionExpiredException();
        return const XlfReauthResult.terminal(kSessionExpiredMessage);
      } on XlfAccountLockedException catch (e) {
        _lockedUsername = username;
        _lockedMessage = e.message;
        terminalFailure = e;
        return XlfReauthResult.terminal(e.message);
      } on XlfAuthException catch (e) {
        // 密码仍然错误：保留对话框让用户重试。
        return XlfReauthResult.retry(e.message);
      } on XlfException catch (e) {
        terminalFailure = e;
        return XlfReauthResult.terminal(e.message);
      } catch (e) {
        final failure = XlfException('登录失败：$e');
        terminalFailure = failure;
        return XlfReauthResult.terminal(failure.message);
      }
    });

    if (succeeded) {
      _credentialsRejected = false;
      _lockedUsername = null;
      _lockedMessage = null;
      AppLog.instance.info('会话已通过重新登录恢复');
      return null;
    }
    if (terminalFailure != null) {
      if (terminalFailure is XlfAccountLockedException) {
        await _notifyLocked(terminalFailure!.message);
      }
      return terminalFailure;
    }
    return const XlfSessionExpiredException();
  }

  Future<void> _notifyLocked(String message) async {
    final notice = accountLockedNotice;
    if (notice == null) return;
    try {
      await notice(message);
    } catch (_) {
      // 提示失败不应影响原请求的错误处理。
    }
  }

  Future<void> _persistRefreshedPassword(
    String username,
    String password,
  ) async {
    final save = onCredentialsRefreshed;
    if (save == null) return;
    try {
      await save(username, password);
    } catch (_) {
      // 密码保存失败时当前会话仍然有效；下次启动前由账号页提示。
    }
  }

  /// 使用当前登录账号主动重新登录。
  ///
  /// 供业务层在会话异常（例如考试列表被服务端清空）时恢复，
  /// 密码失效时会原地请求用户重新输入。未登录时抛出 [XlfException]。
  Future<void> relogin() async {
    final failure = await _recoverSession();
    if (failure != null) throw failure;
  }

  // ---------------------------------------------------------------------------
  // 解锁
  // ---------------------------------------------------------------------------

  /// 使用平台解锁码立即解除账号锁定。
  ///
  /// 平台把解锁码当作「临时密码」处理：用 `findUnitOrClassMessage` 提交
  /// 加密后的解锁码即可解除锁定，成功时返回 `type == 0` 且没有错误文案。
  /// 解锁码只参与本次请求：不写入账号档案、安全存储、日志或遥测。
  ///
  /// 成功返回 true；解锁码错误 / 已失效等失败会抛出 [XlfException]。
  ///
  /// [source] 只用于统计（事件属性），不影响解锁行为。
  Future<bool> unlockAccount(
    String username,
    String unlockCode, {
    LoginSource source = LoginSource.manual,
  }) {
    final generation = _sessionGeneration;
    final future = _loginQueue.then(
      (_) => _doUnlockAccount(username, unlockCode, generation, source),
    );
    _loginQueue = future.then<void>((_) {}, onError: (_) {});
    return future;
  }

  Future<bool> _doUnlockAccount(
    String username,
    String unlockCode,
    int generation,
    LoginSource source,
  ) async {
    if (generation != _sessionGeneration) {
      throw const XlfSessionExpiredException();
    }
    final name = username.trim();
    final code = unlockCode.trim();
    if (name.isEmpty) {
      throw const XlfException('请输入用户名');
    }
    if (code.isEmpty) {
      throw const XlfException('请输入解锁码');
    }

    // 解锁不应该打断当前已登录的账号：请求结束后恢复原会话 Cookie。
    final previousCookies = await _snapshotCookies();
    final startedAt = DateTime.now();
    XlfTelemetry.unlockStarted(source: source.value);
    try {
      // 平台允许把解锁码填在密码框里：用解锁码代替密码查询学籍，
      // 成功时会解除锁定并返回一个空的 type=0 结果。
      await _get('/login.jsp', loginRequest: true);
      final encName = AesCrypto.instance.encrypt(name);
      final encCode = AesCrypto.instance.encrypt(code);
      final units = await _dwrFindUnitOrClass(
        encName,
        encCode,
        loginRequest: true,
      );

      final unlocked = units.any(isUnlockSuccessUnit);
      if (!unlocked) {
        final unit = units.isNotEmpty ? units.first : const <String, dynamic>{};
        final failure = loginFailureFromUnit(unit);
        if (failure is XlfAccountLockedException) {
          _noteLocked(name, failure.message);
          throw failure;
        }
        throw const XlfAuthException('解锁码不正确或已失效');
      }

      if (_lockedUsername == name) {
        _lockedUsername = null;
        _lockedMessage = null;
      }
      AppLog.instance.info('账号解锁成功');
      XlfTelemetry.unlockSucceeded(
        source: source.value,
        durationMs: DateTime.now().difference(startedAt).inMilliseconds,
      );
      return true;
    } catch (e) {
      if (e is XlfAccountLockedException) {
        _noteLocked(name, e.message);
      }
      AppLog.instance.warn(
        '账号解锁失败',
        attributes: {'type': e.runtimeType.toString()},
      );
      // 登出导致的作废不是解锁失败，不计入失败率。
      if (e is! XlfSessionExpiredException) {
        XlfTelemetry.unlockFailed(
          source: source.value,
          durationMs: DateTime.now().difference(startedAt).inMilliseconds,
          reason: XlfTelemetry.unlockFailureReason(e),
          errorType: XlfTelemetry.errorType(e),
        );
      }
      rethrow;
    } finally {
      if (generation == _sessionGeneration) {
        await _restoreCookies(previousCookies);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 登录
  // ---------------------------------------------------------------------------

  /// 登录请求队列：「切换账号」与「会话恢复」都可能触发登录，
  /// 串行执行避免并发登录互相覆盖 Cookie 与账号身份。
  Future<void> _loginQueue = Future<void>.value();

  /// 登录。成功返回用户基本信息；失败抛出 [XlfException]。
  ///
  /// 登录失败不会影响当前账号：切换账号被拒绝时，
  /// 原会话 Cookie 会被完整恢复，数据抓取继续可用。
  ///
  /// [source] 只用于统计（事件属性），不影响登录行为。
  ///
  /// 同一登录名和密码可能对应多个学籍。此时：
  /// - 调用方已通过 [selection] 指定学籍（用户在选择框里选过）时直接使用；
  /// - 自动登录 / 切换账号通过 [preferredUserId]（可带 [preferredSchoolId]）
  ///   指定档案原本的学籍，绝不再取平台返回的第一个；
  /// - 其余情况抛出 [XlfAccountSelectionRequiredException]，由界面让用户选择。
  ///
  /// [forceIdentitySelection] 用于升级迁移：即使档案已经保存了用户 ID，
  /// 也忽略它，只要平台返回多个学籍就要求用户确认一次（修复旧版本写错
  /// 学籍的档案）。它不会改变密码校验或登录表单的提交方式。
  ///
  /// [expectedUserId] 用于自动流程：登录成功后若平台返回的 `userId` 与档案
  /// 保存的不一致，抛出 [XlfIdentityMismatchException]，避免把另一个学生的
  /// 身份写回档案。它与 [forceIdentitySelection] 互斥，强制确认学籍时忽略。
  Future<LoginResult> login(
    String username,
    String password, {
    LoginSource source = LoginSource.manual,
    XlfLoginCandidate? selection,
    String? preferredUserId,
    String? preferredSchoolId,
    String? expectedUserId,
    bool forceIdentitySelection = false,
  }) {
    // 在入队时记录会话代数：排队期间若发生登出，本次登录必须作废。
    final generation = _sessionGeneration;
    final future = _loginQueue.then(
      (_) => _doLogin(
        username,
        password,
        generation,
        source,
        selection: selection,
        preferredUserId: preferredUserId,
        preferredSchoolId: preferredSchoolId,
        expectedUserId: expectedUserId,
        forceIdentitySelection: forceIdentitySelection,
      ),
    );
    _loginQueue = future.then<void>((_) {}, onError: (_) {});
    return future;
  }

  Future<LoginResult> _doLogin(
    String username,
    String password,
    int generation,
    LoginSource source, {
    XlfLoginCandidate? selection,
    String? preferredUserId,
    String? preferredSchoolId,
    String? expectedUserId,
    bool forceIdentitySelection = false,
  }) async {
    // 入队后已被登出：直接放弃，不触碰当前会话。
    if (generation != _sessionGeneration) {
      throw const XlfSessionExpiredException();
    }
    final startedAt = DateTime.now();
    AppLog.instance.debug('开始登录');

    // 备份当前会话 Cookie 与清理会话都放在 try 内：它们本身失败时也要
    // 留下「登录失败」日志，否则用户看不到原因、客服也无从排查。
    List<Cookie>? previousCookies;
    try {
      previousCookies = await _snapshotCookies();
      await _clearCookies();

      // 1. 访问登录页，建立会话（拿到 JSESSIONID / DWRSESSIONID）。
      await _get('/login.jsp', loginRequest: true);

      // 2. AES 加密用户名密码。
      final encName = AesCrypto.instance.encrypt(username);
      final encPass = AesCrypto.instance.encrypt(password);

      // 3. 通过 DWR 查询学校/班级信息（同时校验账号密码）。
      //    同一账号可能返回多个学籍，必须逐个解析而不能只取第一个。
      final units = await _dwrFindUnitOrClass(
        encName,
        encPass,
        loginRequest: true,
      );
      final candidates = <XlfLoginCandidate>[
        for (final unit in units)
          if (((unit['userId'] as num?)?.toString() ?? '').isNotEmpty)
            XlfLoginCandidate(
              schoolId: (unit['schoolId'] as num?)?.toString() ?? '',
              classId: (unit['classId'] as num?)?.toString() ?? '',
              userId: (unit['userId'] as num?)?.toString() ?? '',
              schoolName: (unit['schoolName'] as String?) ?? '',
              className: (unit['className'] as String?) ?? '',
            ),
      ];
      if (candidates.isEmpty) {
        final unit = units.isNotEmpty ? units.first : const <String, dynamic>{};
        // 平台允许把解锁码填在密码框里。此时锁定已解除，但没有返回学籍；
        // 必须提示用户重新输入真正的密码，不能当成普通密码错误。
        if (isUnlockSuccessUnit(unit)) {
          throw const XlfUnlockSucceededException();
        }
        final unitFailure = loginFailureFromUnit(unit);
        if (unitFailure != null) {
          if (unitFailure is XlfAccountLockedException) {
            _noteLocked(username, unitFailure.message);
          }
          throw unitFailure;
        }
        throw const XlfException('平台未返回学籍信息，请稍后重试');
      }

      final chosen = _selectLoginCandidate(
        candidates,
        selection: selection,
        preferredUserId: forceIdentitySelection ? null : preferredUserId,
        preferredSchoolId: forceIdentitySelection ? null : preferredSchoolId,
        source: source,
        forced: forceIdentitySelection,
      );
      final schoolId = chosen.schoolId;
      final classId = chosen.classId;
      final userId = chosen.userId;
      final schoolName = chosen.schoolName;
      final className = chosen.className;

      // 4. 提交登录表单（Acegi），成功后重定向到首页。
      final resp = await _postForm(
        kLoginCheckUrl,
        {
          'j_username': encName,
          'j_password': encPass,
          'authType': kStudentAuthType,
          'schoolId': schoolId,
          'classId': classId,
          'isLogin': '1',
          'ifsecond': '2',
          'loginNum': '0',
          'ifChangeSelectSchool': '1',
          'validCheckCode': '0',
          'pass': '',
          'ifSave': '1',
        },
        followRedirects: false,
        loginRequest: true,
      );

      final location = resp.headers.value('location') ?? '';
      final redirectFailure = loginFailureFromRedirect(location);
      if (redirectFailure != null) {
        if (redirectFailure is XlfAccountLockedException) {
          _noteLocked(username, redirectFailure.message);
        }
        throw redirectFailure;
      }

      // 某些锁定 / 错误会以 200 的登录页 + 红色错误提示返回。
      final pageFailure = loginFailureFromPage(
        resp.data?.toString() ?? '',
        location: location,
      );
      if (pageFailure != null) {
        if (pageFailure is XlfAccountLockedException) {
          _noteLocked(username, pageFailure.message);
        }
        throw pageFailure;
      }

      // 5. 登录成功后访问首页，确认会话有效并拿到考试列表入口。
      final homeResp = await _getResponse(kHomeUrl, loginRequest: true);
      final home = homeResp.data.toString();
      if (home.contains('login.jsp')) {
        final homeFailure =
            loginFailureFromPage(home, location: homeResp.realUri.toString()) ??
            const XlfAuthException('登录失败，请检查账号密码');
        if (homeFailure is XlfAccountLockedException) {
          _noteLocked(username, homeFailure.message);
        }
        throw homeFailure;
      }

      // 登录期间发生了登出：放弃本次结果（此时 Cookie 是新登录的，
      // 但身份已被 clearSession 清空，不能再写回去）。
      if (generation != _sessionGeneration) {
        throw const XlfSessionExpiredException();
      }

      // 自动流程要求回到档案保存的学籍：凭据有效但平台返回了另一个学生时，
      // 绝不能把对方的数据写进档案，也不应记成一次成功登录。
      final expectedId = forceIdentitySelection
          ? ''
          : (expectedUserId?.trim() ?? '');
      final actualId = userId.trim();
      if (expectedId.isNotEmpty &&
          actualId.isNotEmpty &&
          expectedId != actualId) {
        // 平台已确认密码有效、账号未锁定，本次失败只关乎身份：
        // 清掉旧的锁定 / 密码失效标记，避免后续请求继续走锁定提示。
        _lockedUsername = null;
        _lockedMessage = null;
        _credentialsRejected = false;
        XlfTelemetry.identityMismatch(source: source.value);
        throw const XlfIdentityMismatchException();
      }

      _username = username;
      _password = password;
      _schoolId = schoolId;
      _classId = classId;
      _userId = userId;
      _mobileClient = null;
      _lockedUsername = null;
      _lockedMessage = null;
      _credentialsRejected = false;
      _loginEpoch++;

      final durationMs = DateTime.now().difference(startedAt).inMilliseconds;
      AppLog.instance.info(
        '登录成功',
        attributes: {
          'duration_ms': durationMs,
          'has_school': schoolName.isNotEmpty,
          'has_class': className.isNotEmpty,
        },
      );
      // 日志留给工单排查，事件用于统计登录成功率与耗时；两者都保留。
      XlfTelemetry.loginSucceeded(
        source: source.value,
        durationMs: durationMs,
        hasSchool: schoolName.isNotEmpty,
        hasClass: className.isNotEmpty,
      );

      return LoginResult(
        schoolName: schoolName,
        className: className,
        userId: userId,
        schoolId: schoolId,
        classId: classId,
      );
    } catch (e) {
      // 登录失败：回滚会话 Cookie，当前账号不受影响。
      // 若期间已登出，则不能回滚（那会把刚清掉的会话又恢复出来）。
      final durationMs = DateTime.now().difference(startedAt).inMilliseconds;
      // 需要用户选择学籍、用密码框解锁成功、或平台返回了另一个学生，
      // 都不是登录失败：不写「登录失败」日志，也不计入失败率。
      final needsSelection = e is XlfAccountSelectionRequiredException;
      final unlocked = e is XlfUnlockSucceededException;
      final identityMismatch = e is XlfIdentityMismatchException;
      if (e is XlfAccountLockedException) {
        XlfTelemetry.accountLocked(
          source: source.value,
          hasAutoUnlock: e.autoUnlockAt != null,
          canUnlock: username.trim().isNotEmpty,
        );
      }
      if (unlocked) {
        XlfTelemetry.unlockViaPassword(
          source: source.value,
          durationMs: durationMs,
        );
      }
      if (!needsSelection && !unlocked && !identityMismatch) {
        AppLog.instance.log(
          e is XlfAuthException || e is XlfAccountLockedException
              ? AppLogLevel.warn
              : AppLogLevel.error,
          '登录失败',
          attributes: {
            'type': e.runtimeType.toString(),
            'duration_ms': durationMs,
          },
        );
        // 登出导致的作废不是真正的失败：只留在本机日志，不污染登录失败率。
        if (e is! XlfSessionExpiredException) {
          XlfTelemetry.loginFailed(
            source: source.value,
            reason: loginFailureReason(e),
            errorType: e.runtimeType.toString(),
            durationMs: durationMs,
          );
        }
      }
      final cookies = previousCookies;
      if (cookies != null && generation == _sessionGeneration) {
        await _restoreCookies(cookies);
      }
      rethrow;
    }
  }

  /// 在平台返回的多个学籍中选出本次要登录的一个。
  ///
  /// 这里的原则是「绝不猜」：用户选过就只认所选；自动登录只认档案保存的
  /// 用户 ID；两者都没有且存在多个学籍时，必须让界面提示用户选择。
  XlfLoginCandidate _selectLoginCandidate(
    List<XlfLoginCandidate> candidates, {
    XlfLoginCandidate? selection,
    String? preferredUserId,
    String? preferredSchoolId,
    required LoginSource source,
    required bool forced,
  }) {
    if (selection != null) {
      final matches = candidates
          .where(
            (candidate) =>
                candidate.userId == selection.userId &&
                (selection.schoolId.isEmpty ||
                    candidate.schoolId.isEmpty ||
                    candidate.schoolId == selection.schoolId) &&
                (selection.classId.isEmpty ||
                    candidate.classId == selection.classId),
          )
          .toList();
      if (matches.length == 1) return matches.single;
      throw const XlfAuthException('所选学籍已失效，请重新登录后选择');
    }

    final targetId = preferredUserId?.trim() ?? '';
    if (targetId.isNotEmpty) {
      final matches = candidates
          .where(
            (candidate) => candidate.matches(
              userId: targetId,
              schoolId: preferredSchoolId,
            ),
          )
          .toList();
      if (matches.length == 1) return matches.single;
      // 档案保存的学籍已经不在平台返回结果里（毕业 / 转学 / 旧版本写错）。
      // 不能随便挑另一个，交给界面让用户确认并重新保存身份。
      XlfTelemetry.identitySelectionRequired(
        source: source.value,
        candidateCount: candidates.length,
        preferredMissing: true,
        forced: forced,
      );
      throw XlfAccountSelectionRequiredException(
        candidates,
        preferredUserIdMissing: true,
      );
    }

    if (candidates.length > 1) {
      XlfTelemetry.identitySelectionRequired(
        source: source.value,
        candidateCount: candidates.length,
        preferredMissing: false,
        forced: forced,
      );
      throw XlfAccountSelectionRequiredException(candidates);
    }
    return candidates.single;
  }

  /// DWR 调用：查询用户学校/班级信息。
  ///
  /// 返回该账号对应的全部学籍；同一登录名/密码可能同时命中多个学部。
  Future<List<Map<String, dynamic>>> _dwrFindUnitOrClass(
    String encName,
    String encPass, {
    bool loginRequest = false,
  }) async {
    final text = await _dwrCall(
      scriptName: 'SelectUserUtil',
      methodName: 'findUnitOrClassMessage',
      params: [
        'string:${Uri.encodeComponent(encName)}',
        'string:${Uri.encodeComponent(encPass)}',
        'number:$kStudentAuthType',
      ],
      page: '/tqweb/login.jsp',
      loginRequest: loginRequest,
    );
    return _parseDwrReplyList(text);
  }

  /// DWR 调用：设置当前要查看的考试（返回是否允许查看）。
  Future<bool> _dwrDoModifyCurrentTest(String testId) async {
    final text = await _dwrCall(
      scriptName: 'ServiceUtil',
      methodName: 'doModifyCurrentTest',
      params: ['number:$testId'],
      page: '/tqweb/demo/MainAction.a?loginDispatcher',
    );
    // 响应形如 handleCallback("0","0",true)
    final m = RegExp(
      r'handleCallback\("0","0",(true|false)\)',
    ).firstMatch(text);
    return m != null && m.group(1) == 'true';
  }

  /// 通用 DWR 调用：完成 generateId 握手后发起实际调用，返回响应文本。
  Future<String> _dwrCall({
    required String scriptName,
    required String methodName,
    required List<String> params,
    required String page,
    bool loginRequest = false,
  }) async {
    return _guard(() async {
      final sessionId = await _dwrGenerateId(page, loginRequest: loginRequest);
      final scriptSessionId = '$sessionId/${_randomId()}';

      final body = <String>[
        'callCount=1',
        'nextReverseAjaxIndex=0',
        'c0-scriptName=$scriptName',
        'c0-methodName=$methodName',
        'c0-id=0',
        for (var i = 0; i < params.length; i++) 'c0-param$i=${params[i]}',
        'batchId=0',
        'instanceId=0',
        'page=${Uri.encodeComponent(page)}',
        'scriptSessionId=$scriptSessionId',
        '',
      ].join('\n');

      final resp = await _dio.post(
        '$kBaseUrl/dwr/call/plaincall/$scriptName.$methodName.dwr',
        data: body,
        options: _dwrOptions(loginRequest: loginRequest),
      );
      return resp.data.toString();
    });
  }

  /// DWR 握手：获取脚本会话 ID。
  Future<String> _dwrGenerateId(
    String page, {
    bool loginRequest = false,
  }) async {
    return _guard(() async {
      final body = [
        'callCount=1',
        'nextReverseAjaxIndex=0',
        'c0-scriptName=__System',
        'c0-methodName=generateId',
        'c0-id=0',
        'batchId=0',
        'instanceId=0',
        'page=${Uri.encodeComponent(page)}',
        'scriptSessionId=',
        '',
      ].join('\n');

      final resp = await _dio.post(
        '$kBaseUrl/dwr/call/plaincall/__System.generateId.dwr',
        data: body,
        options: _dwrOptions(loginRequest: loginRequest),
      );

      final text = resp.data.toString();
      final m = RegExp(r'handleCallback\("0","0","([^"]+)"\)').firstMatch(text);
      if (m == null) {
        AppLog.instance.warn('DWR 握手响应格式异常');
        throw const XlfException('平台返回格式异常，请稍后重试');
      }
      return m.group(1)!;
    });
  }

  /// DWR 请求公共 Options（必须携带 Referer，否则服务器会拒绝）。
  Options _dwrOptions({bool loginRequest = false}) {
    return Options(
      headers: {
        'Content-Type': 'text/plain; charset=utf-8',
        'Referer': kLoginUrl,
        'Accept': '*/*',
      },
      responseType: ResponseType.plain,
      extra: loginRequest
          ? const {
              'xlf_login_request': true,
              // 校验账号密码 / 解锁码的 DWR 请求不能自动重试：
              // 超时后重发可能放大失败次数并触发账号锁定。
              kNoRetryRequestExtra: true,
            }
          : const {kRetryableRequestExtra: true},
    );
  }

  /// 解析 DWR 响应中的对象列表（DWR 返回的是 JS 对象字面量，需先转为 JSON）。
  ///
  /// `findUnitOrClassMessage` 可能一次返回多个学籍，因此这里保留整个数组，
  /// 由调用方决定是让用户选择还是按档案身份匹配，不能只取第一个。
  List<Map<String, dynamic>> _parseDwrReplyList(String text) {
    const marker = 'handleCallback("0","0",';
    var start = text.indexOf(marker);
    var markerLen = marker.length;
    if (start == -1) {
      const marker2 = 'remote.handleCallback("0","0",';
      start = text.indexOf(marker2);
      markerLen = marker2.length;
      if (start == -1) {
        AppLog.instance.warn('DWR 响应缺少 handleCallback');
        throw const XlfException('平台返回格式异常，请稍后重试');
      }
    }
    final jsonStart = start + markerLen;
    final jsonEnd = text.lastIndexOf(']);');
    if (jsonEnd <= jsonStart) {
      AppLog.instance.warn('DWR 响应缺少 JSON 结束标记');
      throw const XlfException('平台返回格式异常，请稍后重试');
    }
    final jsonStr = _jsToJson(text.substring(jsonStart, jsonEnd + 1));
    try {
      final decoded = jsonDecode(jsonStr);
      if (decoded is List) {
        return [
          for (final item in decoded)
            if (item is Map) item.cast<String, dynamic>(),
        ];
      }
      if (decoded is Map) {
        return [decoded.cast<String, dynamic>()];
      }
      throw const FormatException('DWR 响应不是对象');
    } catch (_) {
      // DWR 的 JS 字面量可能包含尚未支持的写法（如 other 形式的 new Date），
      // 统一转换为友好提示，避免把 FormatException 原文抛到界面上。
      AppLog.instance.warn('DWR 响应无法解析为 JSON');
      throw const XlfException('平台返回格式异常，请稍后重试');
    }
  }

  /// 将 JS 对象字面量（键不带引号、日期为 `new Date(毫秒)`）转为 JSON。
  ///
  /// DWR 会把日期序列化为 `new Date(1793191761000)`，键名不带引号，
  /// 都需要先转换才能交给 [jsonDecode]。
  String _jsToJson(String js) => dwrJsToJson(js);

  String _randomId() {
    final r = Random();
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    return List.generate(24, (_) => chars[r.nextInt(chars.length)]).join();
  }

  // ---------------------------------------------------------------------------
  // 页面抓取
  // ---------------------------------------------------------------------------

  /// 首页考试列表（支持按学年/学期筛选）。
  Future<String> fetchHomeHtml({
    String? schoolYearId,
    String? testSemester,
  }) async {
    final filtered = schoolYearId != null || testSemester != null;
    final startedAt = DateTime.now();
    AppLog.instance.debug('请求考试列表', attributes: {'filtered': filtered});
    if (filtered) {
      final resp = await _postForm('$kBaseUrl/demo/MainAction.a', {
        if (schoolYearId != null) 'schoolYearId': schoolYearId,
        if (testSemester != null) 'testSemester': testSemester,
      });
      final html = resp.data.toString();
      _logPageResponse('考试列表', html, startedAt);
      return html;
    }
    final html = await _get(kHomeUrl);
    _logPageResponse('考试列表', html, startedAt);
    return html;
  }

  /// 总分分析报告（含成绩单、综述、优势弱势科目）。
  Future<String> fetchTotalReportHtml(String testId) async {
    final startedAt = DateTime.now();
    // 需先设置「当前考试」，服务器才会返回报告。
    final ok = await _dwrDoModifyCurrentTest(testId);
    if (!ok) {
      AppLog.instance.warn('当前考试不可查看', attributes: {'test_id': testId});
      throw const XlfException('您不能浏览这次考试的报表');
    }
    final resp = await _postForm(
      '$kStudentReportUrl?doShowStudentReport&test_id=$testId',
      {},
    );
    final html = resp.data.toString();
    _logPageResponse('总分报告', html, startedAt, testId: testId);
    return html;
  }

  /// 学科分析报告。
  ///
  /// [preferMobile] 为 true 时优先走手机版（含逐题年级最高 / 平均 / 得分率），
  /// 失败或关闭该增强功能时回退到桌面版，保证功能可用。
  Future<String> fetchSubjectReportHtml(
    SubjectLink link, {
    bool preferMobile = true,
  }) async {
    final startedAt = DateTime.now();

    final mobile = preferMobile ? _mobileReportClient() : null;
    if (mobile != null) {
      try {
        final html = await mobile.fetchSubjectReportHtml(
          testId: link.testId,
          paperId: link.paperId,
          subjectName: link.subjectName,
        );
        if (html.trim().isNotEmpty) {
          _logPageResponse(
            '学科报告(手机版)',
            html,
            startedAt,
            testId: link.testId,
            paperId: link.paperId,
          );
          return html;
        }
      } catch (e) {
        AppLog.instance.warn(
          '手机版学科报告获取失败，回退桌面版',
          attributes: {'error': e.runtimeType.toString()},
        );
      }
    } else if (preferMobile) {
      AppLog.instance.debug('缺少微信端登录信息，直接使用桌面版学科报告');
    } else {
      AppLog.instance.debug('已关闭逐题年级统计，使用桌面版学科报告');
    }

    final resp = await _postForm(
      '$kSubjectReportUrl?showSubjectStudentReport',
      link.toForm(),
    );
    final html = resp.data.toString();
    _logPageResponse(
      '学科报告',
      html,
      startedAt,
      testId: link.testId,
      paperId: link.paperId,
    );
    return html;
  }

  /// 懒创建移动版报告客户端；缺少学校 / 班级信息时返回 null。
  MobileReportClient? _mobileReportClient() {
    final username = _username;
    final password = _password;
    final schoolId = _schoolId;
    final classId = _classId;
    if (username == null ||
        password == null ||
        schoolId == null ||
        classId == null ||
        schoolId.isEmpty ||
        classId.isEmpty) {
      return null;
    }
    return _mobileClient ??= MobileReportClient(
      dio: _dio,
      credentials: MobileReportCredentials(
        username: username,
        password: password,
        schoolId: schoolId,
        classId: classId,
      ),
    );
  }

  void _logPageResponse(
    String label,
    String html,
    DateTime startedAt, {
    String? testId,
    String? paperId,
  }) {
    AppLog.instance.debug(
      '$label响应',
      attributes: {
        'bytes': utf8.encode(html).length,
        'duration_ms': DateTime.now().difference(startedAt).inMilliseconds,
        if (testId != null) 'test_id': testId,
        if (paperId != null) 'paper_id': paperId,
      },
    );
  }

  /// 账户信息页（读取用户名等基本信息）。
  Future<String> fetchAccountInfoHtml() async {
    final startedAt = DateTime.now();
    final html = await _get(kAccountInfoUrl);
    _logPageResponse('账户信息', html, startedAt);
    return html;
  }

  /// 网页版登录历史页（最近 30 天登录日志）。
  Future<String> fetchLoginHistoryHtml() async {
    final startedAt = DateTime.now();
    final html = await _get('$kBaseUrl/demo/DemoAction.a?doShowLoginList');
    _logPageResponse('登录历史', html, startedAt);
    return html;
  }

  /// 获取答卷（答题卡原图）图片地址。
  ///
  /// 典型答卷请使用 [fetchTypicalAnswerSheet] 或
  /// [fetchTypicalAnswerImagesForQuestion]，它们会保留按题分组信息。
  Future<List<String>> fetchAnswerSheetImages(AnswerSheetForm form) async {
    final resp = await _postForm(
      '$kBaseUrl/report/ShowStudentImgsAction.a?findStudentImgs',
      form.toForm(),
    );
    final urls = Parsers.parseImageUrls(resp.data.toString());
    AppLog.instance.debug('已解析答卷图片', attributes: {'images': urls.length});
    return urls;
  }

  /// 获取典型答卷的题号导航与默认小题的图片。
  Future<TypicalAnswerSheet> fetchTypicalAnswerSheet(
    AnswerSheetForm form,
  ) async {
    final baseKey = _typicalCacheKey(form);
    final cached = _typicalSheetCache[baseKey];
    if (cached != null) return cached;

    final resp = await _postForm(
      '$kBaseUrl/report/ShowStudentImgsAction.a?showItemTypicalImg',
      form.toForm(),
    );
    final sheet = Parsers.parseTypicalAnswerSheet(resp.data.toString());
    AppLog.instance.debug(
      '已解析典型答卷导航',
      attributes: {'items': sheet.items.length},
    );
    _typicalSheetCache[baseKey] = sheet;
    for (final item in sheet.items) {
      if (item.hasImages) {
        _typicalImageCache['$baseKey|${item.itemId}'] = item.images;
      }
    }
    return sheet;
  }

  /// 按小题 ID 获取典型答卷图片。
  Future<List<TypicalAnswerImage>> fetchTypicalAnswerImages(
    AnswerSheetForm form,
    String itemId,
  ) async {
    final baseKey = _typicalCacheKey(form);
    final cacheKey = '$baseKey|$itemId';
    final cached = _typicalImageCache[cacheKey];
    if (cached != null) return cached;

    final resp = await _postForm(
      '$kBaseUrl/report/ShowStudentImgsAction.a?showItemTypicalImg',
      form.toForm(itemId: itemId),
    );
    final images = Parsers.parseTypicalAnswerImages(resp.data.toString());
    _typicalImageCache[cacheKey] = images;
    final sheet = _typicalSheetCache[baseKey];
    if (sheet != null) {
      _typicalSheetCache[baseKey] = sheet.withItemImages(itemId, images);
    }
    return images;
  }

  /// 按题号获取典型答卷图片；会自动补齐题号到小题 ID 的映射。
  Future<List<TypicalAnswerImage>> fetchTypicalAnswerImagesForQuestion(
    AnswerSheetForm form,
    String number,
  ) async {
    final sheet = await fetchTypicalAnswerSheet(form);
    final item = sheet.itemForNumber(number);
    if (item == null) return const [];
    if (item.hasImages) return item.images;
    if (item.itemId.isEmpty) return const [];
    return fetchTypicalAnswerImages(form, item.itemId);
  }

  String _typicalCacheKey(AnswerSheetForm form) {
    return '${form.testId}|${form.paperId}|${form.classNo}|'
        '${form.studentName}|${form.schoolName}';
  }

  /// 抓取图片二进制数据（用于自签名证书环境下的图片展示）。
  Future<Uint8List> fetchImageBytes(String url) async {
    return _guard(() async {
      final resp = await _dio.get<dynamic>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final bytes = resp.data as Uint8List;
      AppLog.instance.debug('已下载图片', attributes: {'bytes': bytes.length});
      return bytes;
    });
  }

  // ---------------------------------------------------------------------------
  // 底层请求封装
  // ---------------------------------------------------------------------------

  /// 把 Dio 异常转换为面向用户的 [XlfException]。
  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on DioException catch (e) {
      final inner = e.error;
      if (inner is XlfException) throw inner;
      throw XlfNetworkException(_networkMessage(e));
    }
  }

  String _networkMessage(DioException error) {
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.transformTimeout => '连接服务器超时，请稍后重试',
      DioExceptionType.badResponse =>
        error.response?.statusCode == null
            ? '服务器响应异常，请稍后重试'
            : '服务器响应异常（${error.response!.statusCode}）',
      DioExceptionType.cancel => '请求已取消',
      DioExceptionType.badCertificate => '服务器证书校验失败',
      DioExceptionType.connectionError ||
      DioExceptionType.unknown => kNetworkErrorMessage,
    };
  }

  Future<Response<dynamic>> _getResponse(
    String url, {
    bool followRedirects = true,
    bool loginRequest = false,
  }) {
    return _guard(
      () => _dio.get(
        url,
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: followRedirects,
          extra: loginRequest ? const {'xlf_login_request': true} : null,
        ),
      ),
    );
  }

  Future<String> _get(
    String url, {
    bool followRedirects = true,
    bool loginRequest = false,
  }) async {
    final resp = await _getResponse(
      url,
      followRedirects: followRedirects,
      loginRequest: loginRequest,
    );
    return resp.data.toString();
  }

  Future<Response<dynamic>> _postForm(
    String url,
    Map<String, String> fields, {
    bool followRedirects = true,
    bool loginRequest = false,
  }) {
    return _guard(
      () => _dio.post(
        url,
        data: fields,
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          responseType: ResponseType.plain,
          followRedirects: followRedirects,
          extra: loginRequest
              ? const {
                  'xlf_login_request': true,
                  // 登录表单提交会建立会话，不能自动重试。
                  kNoRetryRequestExtra: true,
                }
              : const {kRetryableRequestExtra: true},
        ),
      ),
    );
  }
}

/// 将 DWR 返回的 JS 对象字面量转为可解析的 JSON。
///
/// DWR 的输出不是合法 JSON：键名不带引号、日期被写成
/// `new Date(毫秒时间戳)`、字符串可能使用单引号、值可能为 `undefined`。
///
/// 这里用逐字符扫描而不是正则替换：字符串字面量会被整体拷贝，
/// 因此学校名等文本里即使出现 `, type:` 之类的形态也不会被误当成对象键。
String dwrJsToJson(String js) {
  final out = StringBuffer();
  var i = 0;
  while (i < js.length) {
    final ch = js[i];

    // 字符串字面量：整体转换，内部内容不参与键名识别。
    if (ch == '"' || ch == "'") {
      i = _writeJsString(js, i, out);
      continue;
    }

    // new Date(1793191761000) → 1793191761000
    if (ch == 'n') {
      final date = _jsDatePattern.matchAsPrefix(js, i);
      if (date != null) {
        out.write(date.group(1));
        i = date.end;
        continue;
      }
    }

    // 数字字面量：整体拷贝，避免科学计数法中的 e 被当成标识符。
    if (ch == '-' || _jsDigit.hasMatch(ch)) {
      final number = _jsNumberPattern.matchAsPrefix(js, i);
      if (number != null) {
        out.write(number.group(0));
        i = number.end;
        continue;
      }
    }

    // 裸标识符：可能是对象键，也可能是 true / false / null / undefined。
    if (_jsIdentStart.hasMatch(ch)) {
      var end = i + 1;
      while (end < js.length && _jsIdentPart.hasMatch(js[end])) {
        end++;
      }
      final word = js.substring(i, end);
      final next = _skipJsSpace(js, end);
      if (next != null && js[next] == ':') {
        out.write('"$word"'); // 对象键
      } else if (word == 'undefined' || word == 'NaN' || word == 'Infinity') {
        out.write('null');
      } else if (word == 'true' || word == 'false' || word == 'null') {
        out.write(word);
      } else {
        // DWR 偶尔返回不带引号的字符串值，按字符串处理。
        out.write('"$word"');
      }
      i = end;
      continue;
    }

    out.write(ch);
    i++;
  }
  return out.toString();
}

final RegExp _jsDatePattern = RegExp(r'new\s+Date\s*\(\s*(-?\d+)\s*\)');
final RegExp _jsNumberPattern = RegExp(
  r'-?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?',
);
final RegExp _jsDigit = RegExp(r'\d');
final RegExp _jsIdentStart = RegExp(r'[A-Za-z_$]');
final RegExp _jsIdentPart = RegExp(r'[A-Za-z0-9_$]');

/// 返回 [index] 之后第一个非空白字符的位置。
int? _skipJsSpace(String js, int index) {
  var i = index;
  while (i < js.length && js[i].trim().isEmpty) {
    i++;
  }
  return i < js.length ? i : null;
}

/// 将 [start] 处的 JS 字符串字面量写入 [out]，返回字面量之后的位置。
int _writeJsString(String js, int start, StringBuffer out) {
  final quote = js[start];
  out.write('"');
  var i = start + 1;
  while (i < js.length) {
    final ch = js[i];
    if (ch == r'\') {
      if (i + 1 >= js.length) break;
      final escaped = js[i + 1];
      if (escaped == quote) {
        // JS 允许转义引号；JSON 只接受 \"，其余引号需去掉反斜杠。
        out.write(escaped == '"' ? r'\"' : "'");
      } else {
        out.write('\\');
        out.write(escaped);
      }
      i += 2;
      continue;
    }
    if (ch == quote) {
      out.write('"');
      return i + 1;
    }
    // 单引号字符串里的双引号需要转义，才能成为合法的 JSON 字符串。
    out.write(ch == '"' ? r'\"' : ch);
    i++;
  }
  // 未闭合的字符串：补上引号，交给 jsonDecode 统一报错。
  out.write('"');
  return js.length;
}

/// 网络诊断拦截器：记录失败与慢请求。
///
/// 只记录 HTTP 方法、路径、状态码与耗时，不记录查询参数、请求体或响应体，
/// 避免把账号、姓名、成绩等业务数据带进诊断日志。
class _NetworkLogInterceptor extends Interceptor {
  static const String _startedKey = 'xlf_request_started_us';
  static const int _slowThresholdMs = 5000;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.extra[_startedKey] = DateTime.now().microsecondsSinceEpoch;
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final started = response.requestOptions.extra[_startedKey];
    if (started is int) {
      final elapsedMs =
          (DateTime.now().microsecondsSinceEpoch - started) ~/ 1000;
      if (elapsedMs >= _slowThresholdMs) {
        AppLog.instance.warn(
          '慢请求 ${response.requestOptions.method} '
          '${response.requestOptions.uri.path}',
          attributes: {
            'duration_ms': elapsedMs,
            'status': response.statusCode ?? 0,
          },
        );
      }
    }
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    // 主动取消（页面关闭、请求被替换）不是故障，不写日志。
    if (err.type == DioExceptionType.cancel) {
      handler.next(err);
      return;
    }
    final options = err.requestOptions;
    final status = err.response?.statusCode;
    // 5xx 视为服务端故障（error）；超时、连接失败与 4xx 属于可重试 / 可恢复
    // 的问题（warn），避免把用户网络问题误报成应用错误。
    final serverError = status != null && status >= 500;
    AppLog.instance.log(
      serverError ? AppLogLevel.error : AppLogLevel.warn,
      '${serverError ? '服务器错误' : '网络请求失败'} '
      '${options.method} ${options.uri.path}',
      attributes: {'type': err.type.name, if (status != null) 'status': status},
    );
    handler.next(err);
  }
}

/// 会话守卫拦截器：检测会话过期，自动恢复后重试一次原请求。
class _SessionGuardInterceptor extends Interceptor {
  _SessionGuardInterceptor(this._client);

  final XlfClient _client;

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final options = response.requestOptions;
    // 登录流程内的请求不拦截；已重试过的请求不再重试，避免死循环。
    if (options.extra['xlf_login_request'] == true ||
        options.extra[kAuxRequestExtra] == true ||
        options.extra['xlf_session_retried'] == true) {
      handler.next(response);
      return;
    }
    if (!_client._isSessionExpired(response)) {
      handler.next(response);
      return;
    }
    AppLog.instance.warn(
      '会话已过期，尝试恢复后重试',
      attributes: {'path': options.uri.path},
    );
    _retry(response, handler);
  }

  Future<void> _retry(
    Response response,
    ResponseInterceptorHandler handler,
  ) async {
    XlfException? failure;
    try {
      failure = await _client._recoverSession();
    } catch (e) {
      // 恢复流程本身（含界面注入的对话框）出错时也必须结束本次请求，
      // 否则 handler 永远不会被调用，调用方会一直挂在网络请求上。
      failure = e is XlfException ? e : const XlfSessionExpiredException();
    }
    if (failure != null) {
      handler.reject(
        DioException(
          requestOptions: response.requestOptions,
          response: response,
          type: DioExceptionType.badResponse,
          error: failure,
        ),
      );
      return;
    }
    try {
      final options = response.requestOptions;
      options.extra['xlf_session_retried'] = true;
      final retried = await _client._dio.fetch(options);
      if (_client._isSessionExpired(retried)) {
        handler.reject(
          DioException(
            requestOptions: options,
            response: retried,
            type: DioExceptionType.badResponse,
            error: const XlfSessionExpiredException(),
          ),
        );
        return;
      }
      handler.resolve(retried);
    } on DioException catch (e) {
      handler.reject(e);
    } catch (_) {
      handler.next(response);
    }
  }
}
