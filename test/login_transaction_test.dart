import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:xlf/services/app_log.dart';
import 'package:xlf/services/telemetry.dart';
import 'package:xlf/services/xlf_client.dart';

/// 用可控的假服务器验证登录的事务性：
/// 切换账号被拒绝时，原账号的身份与会话都必须原封不动。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeServer server;

  setUp(() async {
    XlfClient.instance.init();
    await XlfClient.instance.clearSession();
    server = _FakeServer();
    XlfClient.instance.dio.httpClientAdapter = server;
  });

  tearDown(() {
    XlfClient.instance.reauthPrompt = null;
    XlfClient.instance.accountLockedNotice = null;
    XlfClient.instance.onCredentialsRefreshed = null;
  });

  test('登录失败回滚会话 Cookie，当前账号与其会话保持有效', () async {
    // 1. 以 A 登录成功。
    final result = await XlfClient.instance.login('A', 'pass-A');
    expect(result.schoolName, '测试中学');
    expect(XlfClient.instance.currentUsername, 'A');

    // 2. 切换到凭据失效的 B：被拒绝。
    server.credentialsValid = false;
    server.loginCookie = 'JSESSIONID=B-broken; Path=/';
    await expectLater(
      XlfClient.instance.login('B', 'stale-password'),
      throwsA(isA<XlfAuthException>()),
    );

    // 3. 身份没有被切走。
    expect(XlfClient.instance.currentUsername, 'A', reason: '切换失败后必须仍是原账号');

    // 4. 会话 Cookie 回滚为 A 的，后续请求照常可用。
    server.lastCookie = null;
    await XlfClient.instance.fetchHomeHtml();
    expect(
      server.lastCookie,
      contains('JSESSIONID=A-session'),
      reason: '登录失败必须恢复原会话；否则切换失败会连带把当前账号踢下线',
    );
    expect(server.lastCookie, isNot(contains('B-broken')));
  });

  test('成功切换账号后使用新账号的会话', () async {
    await XlfClient.instance.login('A', 'pass-A');
    expect(XlfClient.instance.currentUsername, 'A');

    server.loginCookie = 'JSESSIONID=B-ok; Path=/';
    await XlfClient.instance.login('B', 'pass-B');
    expect(XlfClient.instance.currentUsername, 'B');

    server.lastCookie = null;
    await XlfClient.instance.fetchHomeHtml();
    expect(server.lastCookie, contains('JSESSIONID=B-ok'));
  });

  test('切换到被锁定的账号不污染当前账号的锁定状态', () async {
    await XlfClient.instance.login('A', 'pass-A');

    // 目标账号返回锁定提示。
    server.lockMessage = '您的帐户已经锁定，请于 0 分钟 0 秒后登录。';
    await expectLater(
      XlfClient.instance.login('B', 'pass-B'),
      throwsA(isA<XlfAccountLockedException>()),
    );

    // 当前账号（A）的会话仍可用，不会因为 B 的锁定而拒绝服务。
    server.lockMessage = null;
    final home = await XlfClient.instance.fetchHomeHtml();
    expect(home, isNot(contains('login.jsp')));
  });

  test('切换账号期间触发的会话恢复不会把账号换回去', () async {
    await XlfClient.instance.login('A', 'pass-A');

    server.loginCookie = 'JSESSIONID=B-ok; Path=/';
    // 切换到 B 的同时，旧账号的请求触发了会话恢复。
    final switching = XlfClient.instance.login('B', 'pass-B');
    final recovery = XlfClient.instance.relogin();

    await switching;
    await recovery;

    expect(
      XlfClient.instance.currentUsername,
      'B',
      reason: '恢复流程属于旧账号，不能覆盖刚完成切换的新账号',
    );
    server.lastCookie = null;
    await XlfClient.instance.fetchHomeHtml();
    expect(server.lastCookie, contains('JSESSIONID=B-ok'));
  });

  test('登出会等进行中的登录结束，且最终保持登出状态', () async {
    await XlfClient.instance.login('A', 'pass-A');
    server.loginCookie = 'JSESSIONID=B-ok; Path=/';

    // 让切换登录停在 DWR 请求上，模拟网络延迟。
    final gate = Completer<void>();
    server.gate = gate;
    final switching = XlfClient.instance.login('B', 'pass-B');
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final logout = XlfClient.instance.clearSession();
    gate.complete();
    // 登出前已经发起的登录被作废，不会把身份写回来。
    await expectLater(switching, throwsA(isA<XlfSessionExpiredException>()));
    await logout;

    expect(
      XlfClient.instance.currentUsername,
      isNull,
      reason: '登出后不能因为更早发起的切换登录而重新变成已登录',
    );
    server.lastCookie = null;
    await XlfClient.instance.fetchHomeHtml();
    expect(server.lastCookie, isNull, reason: '登出后不应再携带会话 Cookie');
  });

  test('登出会作废仍在排队的登录', () async {
    await XlfClient.instance.login('A', 'pass-A');

    // B 正在请求，C 还在队列里等待。
    final gate = Completer<void>();
    server.gate = gate;
    final first = XlfClient.instance.login('B', 'pass-B');
    final second = XlfClient.instance.login('C', 'pass-C');
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final logout = XlfClient.instance.clearSession();
    gate.complete();

    await expectLater(first, throwsA(isA<XlfSessionExpiredException>()));
    await expectLater(second, throwsA(isA<XlfSessionExpiredException>()));
    await logout;
    expect(XlfClient.instance.currentUsername, isNull);
  });

  test('会话恢复期间登出：不再弹重新登录框，也不会被登回去', () async {
    await XlfClient.instance.login('A', 'pass-A');

    var prompts = 0;
    XlfClient.instance.reauthPrompt = (username, verify) async {
      prompts++;
      return false;
    };

    // 静默重登停在 DWR 请求上，此时用户点了退出登录。
    final gate = Completer<void>();
    server.gate = gate;
    final recovery = XlfClient.instance.relogin();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final logout = XlfClient.instance.clearSession();
    gate.complete();

    await expectLater(recovery, throwsA(isA<XlfSessionExpiredException>()));
    await logout;

    expect(prompts, 0, reason: '登出后不应再用残留账号弹重新登录框');
    expect(XlfClient.instance.currentUsername, isNull);
  });

  test('重新登录对话框打开期间登出：提交密码不会把会话登回来', () async {
    await XlfClient.instance.login('A', 'pass-A');

    // 保存的密码已失效：恢复流程会停在「请输入密码」对话框。
    server.credentialsValid = false;
    XlfClient.instance.reauthPrompt = (username, verify) async {
      // 用户看到对话框时（例如通过其他入口）已经完成登出。
      await XlfClient.instance.clearSession();
      expect(XlfClient.instance.currentUsername, isNull);

      // 对话框中输入密码并提交，不能再把会话登回来。
      server.credentialsValid = true;
      final result = await verify('new-pass');
      return result.success;
    };

    await expectLater(
      XlfClient.instance.relogin(),
      throwsA(isA<XlfSessionExpiredException>()),
    );
    expect(
      XlfClient.instance.currentUsername,
      isNull,
      reason: '登出必须优先于残留对话框里的重新登录',
    );
  });

  test('DWR 返回无法解析时给出友好提示而非 FormatException', () async {
    server.rawUnitReply = 'handleCallback("0","0",[{type:1,broken:});';
    await expectLater(
      XlfClient.instance.login('A', 'pass-A'),
      throwsA(
        isA<XlfException>().having(
          (e) => e.message,
          'message',
          contains('平台返回格式异常'),
        ),
      ),
    );
  });

  group('账号解锁', () {
    const unlockOkReply =
        'handleCallback("0","0",[{type:0,errorMessage:"",lockTime:null,'
        'userId:null}]);';
    const unlockBadReply =
        'handleCallback("0","0",[{type:0,errorMessage:"用户名或密码错误。"}]);';

    test('解锁码按平台约定提交到 findUnitOrClassMessage，成功后可以重新登录', () async {
      server.lockMessage = '您的帐户已经锁定，请于 30 分钟后登录。';
      await expectLater(
        XlfClient.instance.login('A', 'pass-A'),
        throwsA(isA<XlfAccountLockedException>()),
      );

      server.lockMessage = null;
      server.unlockReply = unlockOkReply;
      final unlocked = await XlfClient.instance.unlockAccount(
        'A',
        'unlock-code',
      );
      expect(unlocked, isTrue);
      expect(server.unlockBodies, isNotEmpty);
      expect(server.unlockBodies.last, contains('findUnitOrClassMessage'));
      // 解锁码只以加密后的形式出现在请求里，客户端不会写日志或本地存储。
      expect(server.unlockBodies.last, isNot(contains('unlock-code')));

      server.unlockReply = null;
      final result = await XlfClient.instance.login('A', 'pass-A');
      expect(result.userId, '3');
    });

    test('解锁码错误时给出可重试提示', () async {
      server.unlockReply = unlockBadReply;
      await expectLater(
        XlfClient.instance.unlockAccount('A', 'bad-code'),
        throwsA(
          isA<XlfAuthException>().having(
            (e) => e.message,
            'message',
            '解锁码不正确或已失效',
          ),
        ),
      );
    });

    test('在密码框输入解锁码时提示重新输入密码且不计入登录失败', () async {
      AppLog.instance.resetForTest();
      AppLog.instance.forwardToPostHog = false;
      server.rawUnitReply = unlockOkReply;

      await expectLater(
        XlfClient.instance.login('A', 'unlock-code'),
        throwsA(isA<XlfUnlockSucceededException>()),
      );

      final logMessages = AppLog.instance.recent().map(
        (entry) => entry.message,
      );
      expect(logMessages, isNot(contains('登录失败')));
      AppLog.instance.resetForTest();
    });

    test('解锁过程不会把解锁码写进诊断日志', () async {
      AppLog.instance.resetForTest();
      AppLog.instance.forwardToPostHog = false;
      server.unlockReply = unlockBadReply;
      const code = 'never-log-this-code';

      await expectLater(
        XlfClient.instance.unlockAccount('A', code),
        throwsA(isA<XlfException>()),
      );

      final logText = AppLog.instance
          .recent()
          .map((entry) => entry.toLine())
          .join('\n');
      expect(logText, isNot(contains(code)));
      AppLog.instance.resetForTest();
    });
  });

  group('登录埋点', () {
    setUp(() {
      AppLog.instance.resetForTest();
      AppLog.instance.forwardToPostHog = false;
      TelemetryService.instance.resetForTest();
    });

    tearDown(() {
      AppLog.instance.resetForTest();
      TelemetryService.instance.resetForTest();
    });

    Map<String, Map<String, Object>?> recordEvents() {
      final events = <String, Map<String, Object>?>{};
      TelemetryService.instance.debugCaptureSpy = (name, properties) {
        events[name] = properties;
      };
      return events;
    }

    test('登录成功同时写日志与事件', () async {
      final events = recordEvents();

      await XlfClient.instance.login('A', 'pass-A');

      final entry = AppLog.instance.recent().lastWhere(
        (item) => item.message == '登录成功',
      );
      expect(entry.level, AppLogLevel.info);
      expect(entry.attributes['has_school'], isTrue);
      expect(entry.attributes['duration_ms'], isA<int>());

      final properties = events['Login Succeeded'];
      expect(properties?['source'], 'manual');
      expect(properties?['has_class'], isTrue);
      expect(properties?['duration_ms'], isA<int>());
    });

    test('登录失败一定写日志，并上报 Login Failed 事件', () async {
      final events = recordEvents();
      server.credentialsValid = false;

      await expectLater(
        XlfClient.instance.login('B', 'bad-password'),
        throwsA(isA<XlfAuthException>()),
      );

      final entry = AppLog.instance.recent().lastWhere(
        (item) => item.message == '登录失败',
      );
      expect(entry.level, AppLogLevel.warn);
      expect(entry.attributes['type'], 'XlfAuthException');
      expect(entry.attributes['duration_ms'], isA<int>());
      // 日志只带类型与耗时，不带账号或密码。
      expect(entry.attributes.keys, unorderedEquals(['type', 'duration_ms']));
      expect(entry.toLine(), isNot(contains('bad-password')));

      final properties = events['Login Failed'];
      expect(properties?['reason'], 'invalid_credentials');
      expect(properties?['source'], 'manual');
      expect(properties?['error_type'], 'XlfAuthException');
    });

    test('自动登录与会话恢复带来源标记', () async {
      final events = recordEvents();

      await XlfClient.instance.login('A', 'pass-A', source: LoginSource.auto);
      expect(events['Login Succeeded']?['source'], 'auto');

      events.clear();
      await XlfClient.instance.login(
        'A',
        'pass-A',
        source: LoginSource.sessionRecovery,
      );
      expect(events['Login Succeeded']?['source'], 'session_recovery');
    });
  });

  group('多学籍账号', () {
    // 同一个用户名和密码命中两个学籍：初中（第一个）与高一。
    const multiReply =
        'handleCallback("0","0",['
        '{attemptTimes:0,classId:1,className:"一班",errorMessage:null,'
        'schoolId:2,schoolName:"测试中学",type:1,userId:3},'
        '{attemptTimes:0,classId:9,className:"九班",errorMessage:null,'
        'schoolId:2,schoolName:"测试中学",type:null,userId:9}'
        ']);';

    test('未指定学籍时要求用户选择，而不是默认取第一个', () async {
      server.rawUnitReply = multiReply;

      await expectLater(
        XlfClient.instance.login('A', 'pass-A'),
        throwsA(
          isA<XlfAccountSelectionRequiredException>().having(
            (e) => e.candidates.length,
            'candidates.length',
            2,
          ),
        ),
      );
      expect(XlfClient.instance.currentUsername, isNull);
    });

    test('用户选择第二个学籍后登录到第二个用户', () async {
      server.rawUnitReply = multiReply;
      const chosen = XlfLoginCandidate(
        userId: '9',
        schoolId: '2',
        classId: '9',
        schoolName: '测试中学',
        className: '九班',
      );

      final result = await XlfClient.instance.login(
        'A',
        'pass-A',
        selection: chosen,
      );
      expect(result.userId, '9');
      expect(result.classId, '9');
      expect(result.className, '九班');
    });

    test('自动登录按档案用户 ID 恢复对应学籍，不被第一个带偏', () async {
      server.rawUnitReply = multiReply;

      final result = await XlfClient.instance.login(
        'A',
        'pass-A',
        source: LoginSource.auto,
        preferredUserId: '9',
        preferredSchoolId: '2',
      );
      expect(result.userId, '9');
      expect(result.classId, '9');
    });

    test('升级迁移：即使档案存有用户 ID 也强制用户确认一次', () async {
      server.rawUnitReply = multiReply;

      // 旧版本可能把档案写成错误的学籍（例如本次返回的第一个），
      // 因此迁移时必须忽略保存的 ID，让用户重新确认。
      await expectLater(
        XlfClient.instance.login(
          'A',
          'pass-A',
          source: LoginSource.auto,
          preferredUserId: '9',
          preferredSchoolId: '2',
          forceIdentitySelection: true,
        ),
        throwsA(
          isA<XlfAccountSelectionRequiredException>().having(
            (e) => e.preferredUserIdMissing,
            'preferredUserIdMissing',
            false,
          ),
        ),
      );
      expect(XlfClient.instance.currentUsername, isNull);
    });

    test('档案保存的学籍已不在返回结果时要求用户重新选择', () async {
      server.rawUnitReply = multiReply;

      await expectLater(
        XlfClient.instance.login(
          'A',
          'pass-A',
          source: LoginSource.auto,
          preferredUserId: '404',
          preferredSchoolId: '2',
        ),
        throwsA(
          isA<XlfAccountSelectionRequiredException>()
              .having(
                (e) => e.preferredUserIdMissing,
                'preferredUserIdMissing',
                true,
              )
              .having((e) => e.candidates.length, 'candidates.length', 2),
        ),
      );
      expect(XlfClient.instance.currentUsername, isNull);
    });

    test('选择的学籍已失效时拒绝登录', () async {
      server.rawUnitReply = multiReply;

      await expectLater(
        XlfClient.instance.login(
          'A',
          'pass-A',
          selection: const XlfLoginCandidate(
            userId: '9',
            schoolId: '2',
            classId: '404',
            schoolName: '测试中学',
            className: '九班',
          ),
        ),
        throwsA(isA<XlfAuthException>()),
      );
    });
  });

  group('登录失败原因分类', () {
    test('按异常类型给出粗粒度原因，且不含账号信息', () {
      expect(
        loginFailureReason(const XlfAccountLockedException()),
        'account_locked',
      );
      expect(
        loginFailureReason(const XlfSessionExpiredException()),
        'session_expired',
      );
      expect(
        loginFailureReason(const XlfAuthException('用户名或密码错误')),
        'invalid_credentials',
      );
      expect(loginFailureReason(const XlfNetworkException()), 'network');
      expect(
        loginFailureReason(
          XlfAccountSelectionRequiredException(const <XlfLoginCandidate>[]),
        ),
        'account_selection',
      );
      expect(
        loginFailureReason(const XlfException('平台返回格式异常')),
        'platform_error',
      );
      expect(loginFailureReason(StateError('boom')), 'unknown');
    });
  });
}

/// 假服务器：按请求路径返回登录流程各步骤的响应。
class _FakeServer implements HttpClientAdapter {
  String loginCookie = 'JSESSIONID=A-session; Path=/';
  bool credentialsValid = true;
  String? lockMessage;
  String? rawUnitReply;
  String? lastCookie;

  /// 非空时，findUnitOrClassMessage 返回这段原始响应（模拟解锁请求）。
  String? unlockReply;
  final List<String> unlockBodies = [];

  /// 非空时，DWR 校验请求会等待它完成（模拟慢网络）。
  Completer<void>? gate;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final cookie = options.headers.entries
        .where((e) => e.key.toLowerCase() == 'cookie' && e.value != null)
        .map((e) => e.value.toString())
        .join('; ');
    if (cookie.isNotEmpty) lastCookie = cookie;

    final url = options.uri.toString();
    if (url.contains('login.jsp')) {
      return _text('<html>login</html>', cookie: loginCookie);
    }
    if (url.contains('__System.generateId')) {
      return _text('handleCallback("0","0","session-1");');
    }
    if (url.contains('findUnitOrClassMessage')) {
      if (gate != null) await gate!.future;
      if (unlockReply != null) {
        unlockBodies.add(await _readBody(requestStream));
        return _text(unlockReply!);
      }
      if (rawUnitReply != null) return _text(rawUnitReply!);
      if (lockMessage != null) {
        return _text(
          'handleCallback("0","0",[{type:0,errorMessage:"${lockMessage!}"}]);',
        );
      }
      if (!credentialsValid) {
        return _text(
          'handleCallback("0","0",[{type:0,errorMessage:"用户名或密码错误。"}]);',
        );
      }
      return _text(
        'handleCallback("0","0",[{attemptTimes:0,classId:1,className:"一班",'
        'errorMessage:null,ifLocked:true,lockTime:new Date(1793191761000),'
        'schoolId:2,schoolName:"测试中学",type:1,userId:3}]);',
      );
    }
    if (url.contains('j_acegi_security_check')) {
      return ResponseBody.fromString(
        '',
        302,
        headers: {
          'location': ['/tqweb/demo/MainAction.a?loginDispatcher'],
        },
      );
    }
    return _text('<html>home</html>');
  }

  Future<String> _readBody(Stream<Uint8List>? stream) async {
    if (stream == null) return '';
    final bytes = <int>[];
    await for (final chunk in stream) {
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  ResponseBody _text(String body, {String? cookie}) {
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: ['text/plain; charset=utf-8'],
        if (cookie != null) 'set-cookie': [cookie],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
