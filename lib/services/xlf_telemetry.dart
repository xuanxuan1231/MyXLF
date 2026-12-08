import 'dart:async';

import 'telemetry.dart';
import 'xlf_exceptions.dart';

/// 星立方（XLF）相关功能的遥测事件。
///
/// 只上报来源、数量、耗时与稳定的错误分类；不上报账号、姓名、学校、
/// 班级、成绩、解锁码或 HTML 内容。
abstract final class XlfTelemetry {
  // ---------------------------------------------------------------------------
  // 登录
  // ---------------------------------------------------------------------------

  static void loginSucceeded({
    required String source,
    required int durationMs,
    required bool hasSchool,
    required bool hasClass,
  }) {
    _capture('Login Succeeded', {
      'source': source,
      'duration_ms': durationMs,
      'has_school': hasSchool,
      'has_class': hasClass,
    });
  }

  static void loginFailed({
    required String source,
    required int durationMs,
    required String reason,
    required String errorType,
  }) {
    _capture('Login Failed', {
      'source': source,
      'reason': reason,
      'error_type': errorType,
      'duration_ms': durationMs,
    });
  }

  // ---------------------------------------------------------------------------
  // 账号锁定与解锁码
  // ---------------------------------------------------------------------------

  /// 平台检测到账号被锁定。每次登录尝试最多上报一次。
  ///
  /// [source] 使用 `LoginSource.value` 的取值。
  static void accountLocked({
    required String source,
    required bool hasAutoUnlock,
    required bool canUnlock,
  }) {
    _capture('Xlf Account Locked', {
      'source': source,
      'has_auto_unlock': hasAutoUnlock,
      'can_unlock': canUnlock,
    });
  }

  /// 自动解锁时间已到，用户点击「重试登录」。
  static void lockRetry({required String source}) {
    _capture('Xlf Lock Retry', {'source': source});
  }

  static void unlockStarted({required String source}) {
    _capture('Xlf Unlock Started', {'source': source});
  }

  static void unlockSucceeded({
    required String source,
    required int durationMs,
  }) {
    _capture('Xlf Unlock Succeeded', {
      'source': source,
      'duration_ms': durationMs,
    });
  }

  /// 用户把解锁码填进密码框，平台解除锁定但未完成登录。
  static void unlockViaPassword({
    required String source,
    required int durationMs,
  }) {
    _capture('Xlf Unlock Via Password', {
      'source': source,
      'duration_ms': durationMs,
    });
  }

  static void unlockFailed({
    required String source,
    required int durationMs,
    required String reason,
    required String errorType,
  }) {
    _capture('Xlf Unlock Failed', {
      'source': source,
      'duration_ms': durationMs,
      'reason': reason,
      'error_type': errorType,
    });
  }

  // ---------------------------------------------------------------------------
  // 同一登录名对应多个学籍
  // ---------------------------------------------------------------------------

  /// 平台返回多个学籍，需要用户选择。
  static void identitySelectionRequired({
    required String source,
    required int candidateCount,
    required bool preferredMissing,
    required bool forced,
  }) {
    _capture('Xlf Identity Selection Required', {
      'source': source,
      'candidate_count': candidateCount,
      'preferred_missing': preferredMissing,
      'forced': forced,
    });
  }

  /// 用户在学籍选择框中选定了一个学籍。
  static void identitySelected({
    required String source,
    required int candidateCount,
    required bool preferredMissing,
    required bool forced,
  }) {
    _capture('Xlf Identity Selected', {
      'source': source,
      'candidate_count': candidateCount,
      'preferred_missing': preferredMissing,
      'forced': forced,
    });
  }

  /// 用户取消了学籍选择。
  static void identitySelectionCancelled({
    required String source,
    required int candidateCount,
    required bool preferredMissing,
    required bool forced,
  }) {
    _capture('Xlf Identity Selection Cancelled', {
      'source': source,
      'candidate_count': candidateCount,
      'preferred_missing': preferredMissing,
      'forced': forced,
    });
  }

  /// 凭据登录到了与档案不一致的星立方账号，登录结果已被拒绝。
  static void identityMismatch({required String source}) {
    _capture('Xlf Identity Mismatch', {'source': source});
  }

  // ---------------------------------------------------------------------------
  // 增强功能
  // ---------------------------------------------------------------------------

  static void enhancementToggled({
    required String feature,
    required bool enabled,
  }) {
    _capture('Xlf Enhancement Toggled', {
      'feature': feature,
      'enabled': enabled,
    });
  }

  /// 「以等级分作为主要显示」开启时，总分是否也按等级分口径重算。
  static void gradeScoreTotalToggled({required bool enabled}) {
    _capture('Xlf Grade Score Total Toggled', {'enabled': enabled});
  }

  /// 用户关闭了增强功能提示（点按关闭或永久关闭）。
  static void enhancementNoticeDismissed({
    required String feature,
    required bool permanent,
  }) {
    _capture('Xlf Enhancement Notice Dismissed', {
      'feature': feature,
      'permanent': permanent,
    });
  }

  // ---------------------------------------------------------------------------
  // 开发者选项
  // ---------------------------------------------------------------------------

  /// 隐藏手势首次开启开发者选项。
  static void developerOptionsUnlocked() {
    _capture('Xlf Developer Options Unlocked');
  }

  /// 开发者选项已开启时，再次通过隐藏手势打开。
  static void developerOptionsOpened() {
    _capture('Xlf Developer Options Opened');
  }

  static void developerOptionsDisabled() {
    _capture('Xlf Developer Options Disabled');
  }

  /// 开发者选项导入了 HTML 报告。
  ///
  /// [source] 为 `file` / `clipboard`，[kind] 为报告识别结果（不含文件名、
  /// 考试名或学生信息）。
  static void htmlReportImported({
    required String source,
    required String kind,
    required int bytes,
    required bool previewed,
  }) {
    _capture('Xlf Html Report Imported', {
      'source': source,
      'kind': kind,
      'bytes': bytes,
      'previewed': previewed,
    });
  }

  static void htmlReportImportFailed({
    required String source,
    required String errorType,
  }) {
    _capture('Xlf Html Report Import Failed', {
      'source': source,
      'error_type': errorType,
    });
  }

  // ---------------------------------------------------------------------------
  // 工具
  // ---------------------------------------------------------------------------

  /// 解锁失败原因：解锁码错误单独归类，其余复用登录的稳定分类。
  static String unlockFailureReason(Object error) {
    if (error is XlfAccountLockedException) return 'account_locked';
    if (error is XlfSessionExpiredException) return 'session_expired';
    if (error is XlfAuthException) return 'invalid_code';
    return loginFailureReason(error);
  }

  static String errorType(Object error) => error.runtimeType.toString();

  static void _capture(String event, [Map<String, Object>? properties]) {
    unawaited(TelemetryService.instance.capture(event, properties: properties));
  }
}
