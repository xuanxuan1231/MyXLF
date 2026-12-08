/// 平台访问异常（含面向用户的提示文案）。
class XlfException implements Exception {
  const XlfException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 账号或密码不被平台接受。
class XlfAuthException extends XlfException {
  const XlfAuthException(super.message);
}

/// 星立方平台上的一个学籍（学校 + 班级 + 用户 ID）。
///
/// 同一个登录名和密码可能对应多个学籍（例如同名学生在不同学部的账号）。
/// 平台会一次性返回全部候选项，此时必须由用户选择，不能默认取第一个，
/// 否则账号会在用户不知情的情况下被切到另一个学部。
class XlfLoginCandidate {
  const XlfLoginCandidate({
    required this.userId,
    required this.schoolId,
    required this.classId,
    required this.schoolName,
    required this.className,
  });

  final String userId;
  final String schoolId;
  final String classId;
  final String schoolName;
  final String className;

  /// 学校与班级的展示文本。
  String get label => [
    schoolName,
    className,
  ].where((value) => value.trim().isNotEmpty).join(' · ');

  /// 是否与指定的平台身份一致。
  bool matches({required String userId, String? schoolId}) {
    if (this.userId != userId) return false;
    final targetSchool = schoolId?.trim() ?? '';
    return targetSchool.isEmpty ||
        this.schoolId.isEmpty ||
        this.schoolId == targetSchool;
  }
}

/// 同一账号对应多个学籍，必须由用户选择后才能继续登录。
///
/// 这是正常的“需要用户确认”状态，不是密码错误，也不应触发锁定计数。
class XlfAccountSelectionRequiredException extends XlfException {
  XlfAccountSelectionRequiredException(
    this.candidates, {
    this.preferredUserIdMissing = false,
  }) : super(
         preferredUserIdMissing
             ? '档案原来的学籍已不在平台返回结果中，请重新选择要使用的账号'
             : '该账号对应多个学校/班级，请选择要登录的一个',
       );

  final List<XlfLoginCandidate> candidates;

  /// 是否是「档案保存了用户 ID，但平台返回的学籍里找不到它」。
  ///
  /// 旧版本可能把同名学生的档案写成了另一个学籍，或原学籍已毕业/转学。
  /// 此时仍需让用户确认，不能随便挑一个。
  final bool preferredUserIdMissing;
}

/// 账号已被平台锁定，需要等待解锁或联系管理员。
///
/// [autoUnlockAt] 是平台给出的自动解锁时间（如果能从锁定文案或 `lockTime`
/// 推算出来）。[lockDuration] 只在文案里直接给出剩余时长时才有值，用于
/// 界面展示自动解锁进度；两者都不包含解锁码等敏感信息。
class XlfAccountLockedException extends XlfAuthException {
  const XlfAccountLockedException([
    super.message = kAccountLockedMessage,
    this.autoUnlockAt,
    this.lockDuration,
  ]);

  /// 预计自动解锁时间；无法确定时为 null。
  final DateTime? autoUnlockAt;

  /// 平台给出的原始锁定时长（例如「30 分钟」），用于展示进度。
  final Duration? lockDuration;

  /// 距离自动解锁还剩多久；没有自动解锁时间时返回 null，已到点返回零。
  Duration? remainingAt(DateTime now) {
    final target = autoUnlockAt;
    if (target == null) return null;
    final remaining = target.difference(now);
    return remaining.isNegative ? Duration.zero : remaining;
  }
}

/// 用户在密码框输入了解锁码：平台已解除锁定，但还需要重新输入密码。
///
/// 这不是登录失败，也不应计入失败率；界面应清空密码框并提示重新输入密码。
class XlfUnlockSucceededException extends XlfException {
  const XlfUnlockSucceededException([super.message = kUnlockSucceededMessage]);
}

/// 凭据登录到了与档案保存身份不一致的星立方账号。
///
/// 这不是密码错误，也不应计入登录失败率：凭据本身有效，但平台返回的是
/// 另一个同名学生的学籍。调用方必须清掉本次会话，不能把对方的数据写进档案。
class XlfIdentityMismatchException extends XlfException {
  const XlfIdentityMismatchException([
    super.message = '登录到的星立方账号与档案不一致，请重新登录或重新绑定',
  ]);
}

/// 登录状态失效，且当前无法自动恢复。
class XlfSessionExpiredException extends XlfAuthException {
  const XlfSessionExpiredException([super.message = kSessionExpiredMessage]);
}

/// 网络或服务器连接异常（可重试）。
class XlfNetworkException extends XlfException {
  const XlfNetworkException([super.message = kNetworkErrorMessage]);
}

const String kAccountLockedMessage = '账号已被锁定，请联系班主任或管理员解锁，或稍后再试';
const String kUnlockSucceededMessage = '账号锁定已解除，请重新输入密码登录';
const String kSessionExpiredMessage = '登录状态已失效，请重新登录';
const String kNetworkErrorMessage = '无法连接服务器，请检查网络后重试';

/// 会话过期后重新登录时，一次密码校验的结果。
class XlfReauthResult {
  const XlfReauthResult.success()
    : success = true,
      terminal = false,
      message = null;

  /// 密码错误，保留对话框让用户重试。
  const XlfReauthResult.retry(this.message) : success = false, terminal = false;

  /// 无法继续（如账号锁定 / 网络异常），关闭对话框。
  const XlfReauthResult.terminal([this.message])
    : success = false,
      terminal = true;

  final bool success;
  final bool terminal;
  final String? message;
}

/// 登录失败原因（事件属性 `reason`）。
///
/// 只保留粗粒度分类，任何情况下都不带账号、密码或平台返回的提示原文。
String loginFailureReason(Object error) => switch (error) {
  // 注意顺序：锁定 / 会话失效都继承自 [XlfAuthException]，必须先匹配。
  XlfAccountLockedException() => 'account_locked',
  XlfSessionExpiredException() => 'session_expired',
  XlfAuthException() => 'invalid_credentials',
  XlfUnlockSucceededException() => 'unlock_succeeded',
  XlfNetworkException() => 'network',
  XlfAccountSelectionRequiredException() => 'account_selection',
  XlfIdentityMismatchException() => 'identity_mismatch',
  XlfException() => 'platform_error',
  _ => 'unknown',
};

const List<String> _lockKeywords = ['锁定', '锁住', '冻结', '限制登录', '禁止登录', 'locked'];

/// 「再输错将被锁定」这类警告描述的是未来状态，本质仍是密码错误。
final RegExp _lockWarningPattern = RegExp(r'(将|会|即将)(被)?(锁定|锁住|冻结|限制登录|禁止登录)');

bool _looksLocked(String text) {
  final lower = text.toLowerCase();
  if (_lockWarningPattern.hasMatch(lower)) return false;
  return _lockKeywords.any(lower.contains);
}

String _cleanHtmlText(String text) {
  return text
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// 平台锁定文案中的剩余时长，例如「请于 29 分钟 30 秒后登录」「30 分钟后重试」。
final RegExp _lockDurationPattern = RegExp(
  r'(?:(\d+)\s*个?\s*(?:小时|钟头)\s*(?:(\d+)\s*(?:分钟|分))?\s*(?:(\d+)\s*(?:秒钟|秒))?)'
  r'|(?:(\d+)\s*(?:分钟|分)\s*(?:(\d+)\s*(?:秒钟|秒))?)'
  r'|(?:(\d+)\s*(?:秒钟|秒))',
);

Duration? _parseLockDuration(String text) {
  final match = _lockDurationPattern.firstMatch(text);
  if (match == null) return null;
  int group(int index) => int.tryParse(match.group(index) ?? '') ?? 0;
  if (match.group(1) != null) {
    return Duration(hours: group(1), minutes: group(2), seconds: group(3));
  }
  if (match.group(4) != null) {
    return Duration(minutes: group(4), seconds: group(5));
  }
  if (match.group(6) != null) {
    return Duration(seconds: group(6));
  }
  return null;
}

/// 解析平台的 `lockTime`。它可能是毫秒 / 秒时间戳，也可能是日期字符串；
/// 只有晚于当前时间时才作为自动解锁时间，历史锁定记录直接忽略。
DateTime? _parseLockTime(Object? raw, DateTime now) {
  if (raw == null) return null;
  if (raw is num) {
    var milliseconds = raw.toInt();
    if (milliseconds <= 0) return null;
    // 13 位是毫秒，10 位是秒；兼容平台两种写法。
    if (milliseconds < 100000000000) milliseconds *= 1000;
    final time = DateTime.fromMillisecondsSinceEpoch(milliseconds);
    return time.isAfter(now) ? time : null;
  }
  final text = raw.toString().trim();
  if (text.isEmpty || text == 'null' || text == 'undefined') return null;
  if (RegExp(r'^\d+$').hasMatch(text)) {
    return _parseLockTime(int.parse(text), now);
  }
  final time = DateTime.tryParse(text.replaceFirst(' ', 'T'));
  return time != null && time.isAfter(now) ? time : null;
}

/// 根据锁定文案和 `lockTime` 构造带自动解锁时间的异常。
XlfAccountLockedException _lockedException(
  String message, {
  Object? lockTime,
  DateTime? now,
}) {
  final current = now ?? DateTime.now();
  // 文案里的剩余时长是用户能直接看到的信息，优先于 lockTime 的历史记录。
  final duration = _parseLockDuration(message);
  final autoUnlockAt = duration != null
      ? current.add(duration)
      : _parseLockTime(lockTime, current);
  return XlfAccountLockedException(message, autoUnlockAt, duration);
}

/// 平台把解锁码当作密码处理：密码框里提交解锁码时，
/// `findUnitOrClassMessage` 会返回 `type == 0`、`errorMessage` 为空、
/// `lockTime` 为空且没有用户信息，表示锁定已解除但尚未登录。
bool isUnlockSuccessUnit(Map<String, dynamic> unit) {
  final type = unit['type'];
  final errorText = (unit['errorMessage'] as String?)?.trim();
  final lockTime = unit['lockTime']?.toString().trim();
  final hasLockTime =
      lockTime != null && lockTime.isNotEmpty && lockTime != 'null';
  final hasUser = (unit['userId']?.toString().trim() ?? '').isNotEmpty;
  if (hasUser && type == 1) return true;
  return type == 0 &&
      !hasUser &&
      !hasLockTime &&
      (errorText == null || errorText.isEmpty);
}

/// 根据 DWR `findUnitOrClassMessage` 的返回对象判断登录失败原因。
///
/// 返回 null 表示用户名密码正确（`type == 1`）。注意：
/// - [lockTime] 只是平台的锁定记录，可能早已过期，密码正确时不能据此判定锁定；
/// - `ifLocked` 只是平台的锁定功能开关，测试账号即使返回 true 也能正常登录。
/// 真正的锁定拦截发生在登录表单阶段，由 [loginFailureFromRedirect] /
/// [loginFailureFromPage] 兜底。
///
/// [now] 只用于测试，默认取当前时间。
XlfException? loginFailureFromUnit(Map<String, dynamic> unit, {DateTime? now}) {
  final type = unit['type'];
  final errorText = (unit['errorMessage'] as String?)?.trim();
  final lockTime = unit['lockTime']?.toString().trim();
  final hasLockTime =
      lockTime != null && lockTime.isNotEmpty && lockTime != 'null';
  final messageSaysLocked =
      errorText != null && errorText.isNotEmpty && _looksLocked(errorText);

  if (type == 1) return null;
  if (messageSaysLocked) {
    return _lockedException(errorText, lockTime: unit['lockTime'], now: now);
  }
  if (hasLockTime && (errorText == null || errorText.isEmpty)) {
    // 没有任何提示但存在锁定记录：按锁定处理更稳妥。
    return _lockedException(
      kAccountLockedMessage,
      lockTime: unit['lockTime'],
      now: now,
    );
  }
  return XlfAuthException(
    errorText != null && errorText.isNotEmpty ? errorText : '用户名或密码错误',
  );
}

/// 根据登录表单重定向地址判断失败原因；返回 null 表示未发现错误。
XlfException? loginFailureFromRedirect(String location) {
  final lower = location.toLowerCase();
  if (lower.contains('locked') || location.contains('锁定')) {
    return const XlfAccountLockedException();
  }
  if (lower.contains('user_psw_error') ||
      lower.contains('password_error') ||
      lower.contains('login_error')) {
    return const XlfAuthException('用户名或密码错误');
  }
  if (lower.contains('error')) {
    return const XlfAuthException('登录失败，请稍后重试');
  }
  return null;
}

/// 读取登录页自身的红色错误提示，例如「用户名或密码错误！」。
String? loginPageErrorMessage(String html) {
  final match = RegExp(
    '<span[^>]*id="errorMesssage"[^>]*>([\\s\\S]*?)</span>',
    caseSensitive: false,
  ).firstMatch(html);
  if (match == null) return null;
  final message = _cleanHtmlText(match.group(1) ?? '');
  if (message.isEmpty || message == 'null') return null;
  return message;
}

/// 根据登录页内容判断失败原因；返回 null 表示未发现错误提示。
///
/// [now] 只用于测试，默认取当前时间。
XlfException? loginFailureFromPage(
  String html, {
  String? location,
  DateTime? now,
}) {
  final redirectFailure = location == null
      ? null
      : loginFailureFromRedirect(location);
  final message = loginPageErrorMessage(html);
  if (redirectFailure != null) {
    // 重定向只说明「被锁定」，页面上的红字通常还带有剩余时长。
    if (redirectFailure is XlfAccountLockedException &&
        message != null &&
        _looksLocked(message)) {
      return _lockedException(message, now: now);
    }
    return redirectFailure;
  }
  if (message == null) return null;
  if (message.contains('系统暂时无法访问')) {
    return XlfException(message);
  }
  return loginFailureFromUnit({'type': 0, 'errorMessage': message}, now: now);
}
