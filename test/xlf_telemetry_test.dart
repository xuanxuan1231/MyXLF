import 'package:flutter_test/flutter_test.dart';

import 'package:xlf/services/telemetry.dart';
import 'package:xlf/services/xlf_exceptions.dart';
import 'package:xlf/services/xlf_telemetry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<(String, Map<String, Object>?)> events;

  setUp(() {
    events = [];
    TelemetryService.instance.resetForTest();
    TelemetryService.enableForTest();
    TelemetryService.instance.debugCaptureSpy = (name, properties) {
      events.add((name, properties));
    };
  });

  tearDown(() {
    TelemetryService.instance.resetForTest();
  });

  test('登录、锁定与解锁流程都有埋点', () async {
    XlfTelemetry.loginSucceeded(
      source: 'manual',
      durationMs: 1200,
      hasSchool: true,
      hasClass: false,
    );
    XlfTelemetry.loginFailed(
      source: 'auto',
      durationMs: 800,
      reason: 'account_locked',
      errorType: 'XlfAccountLockedException',
    );
    XlfTelemetry.accountLocked(
      source: 'manual',
      hasAutoUnlock: true,
      canUnlock: true,
    );
    XlfTelemetry.lockRetry(source: 'manual');
    XlfTelemetry.unlockStarted();
    XlfTelemetry.unlockSucceeded(durationMs: 300);
    XlfTelemetry.unlockViaPassword(durationMs: 500);
    XlfTelemetry.unlockFailed(
      durationMs: 200,
      reason: 'invalid_credentials',
      errorType: 'XlfAuthException',
    );

    await Future<void>.delayed(Duration.zero);

    expect(events.map((event) => event.$1), [
      'Login Succeeded',
      'Login Failed',
      'Xlf Account Locked',
      'Xlf Lock Retry',
      'Xlf Unlock Started',
      'Xlf Unlock Succeeded',
      'Xlf Unlock Via Password',
      'Xlf Unlock Failed',
    ]);
    expect(events[0].$2, {
      'source': 'manual',
      'duration_ms': 1200,
      'has_school': true,
      'has_class': false,
    });
    expect(events[2].$2, {
      'source': 'manual',
      'has_auto_unlock': true,
      'can_unlock': true,
    });
    expect(events[5].$2, {'duration_ms': 300});
  });

  test('学籍选择、增强功能与开发者选项都有埋点', () async {
    XlfTelemetry.identitySelectionRequired(
      source: 'auto',
      candidateCount: 3,
      preferredMissing: true,
      forced: true,
    );
    XlfTelemetry.identitySelected(
      source: 'auto',
      candidateCount: 3,
      preferredMissing: true,
      forced: true,
    );
    XlfTelemetry.identitySelectionCancelled(
      source: 'manual',
      candidateCount: 2,
      preferredMissing: false,
      forced: false,
    );
    XlfTelemetry.identityMismatch(source: 'switch_account');
    XlfTelemetry.enhancementToggled(
      feature: 'grade_score_primary',
      enabled: false,
    );
    XlfTelemetry.gradeScoreTotalToggled(enabled: false);
    XlfTelemetry.gradeScoreHintDismissed();
    XlfTelemetry.developerOptionsUnlocked(alreadyEnabled: false);
    XlfTelemetry.developerOptionsDisabled();
    XlfTelemetry.htmlReportImported(
      source: 'file',
      kind: 'totalReport',
      bytes: 4096,
      previewed: true,
    );
    XlfTelemetry.htmlReportImportFailed(
      source: 'clipboard',
      errorType: 'FormatException',
    );

    await Future<void>.delayed(Duration.zero);

    expect(events, hasLength(11));
    expect(events.map((event) => event.$1), [
      'Xlf Identity Selection Required',
      'Xlf Identity Selected',
      'Xlf Identity Selection Cancelled',
      'Xlf Identity Mismatch',
      'Xlf Enhancement Toggled',
      'Xlf Grade Score Total Toggled',
      'Xlf Grade Score Hint Dismissed',
      'Xlf Developer Options Unlocked',
      'Xlf Developer Options Disabled',
      'Xlf Html Report Imported',
      'Xlf Html Report Import Failed',
    ]);
    expect(events[0].$2, {
      'source': 'auto',
      'candidate_count': 3,
      'preferred_missing': true,
      'forced': true,
    });
    expect(events[9].$2, {
      'source': 'file',
      'kind': 'totalReport',
      'bytes': 4096,
      'previewed': true,
    });
  });

  test('失败原因映射为稳定且不含个人信息的标签', () {
    expect(
      XlfTelemetry.failureReason(
        const XlfAccountLockedException(kAccountLockedMessage),
      ),
      'account_locked',
    );
    expect(
      XlfTelemetry.failureReason(const XlfAuthException('解锁码不正确')),
      'invalid_credentials',
    );
    expect(
      XlfTelemetry.failureReason(const XlfNetworkException('timeout')),
      'network',
    );
    expect(XlfTelemetry.failureReason(StateError('boom')), 'unknown');
    expect(
      XlfTelemetry.errorType(const XlfAuthException('x')),
      'XlfAuthException',
    );
  });

  test('遥测属性不包含账号、姓名、成绩或 HTML 内容', () async {
    XlfTelemetry.loginSucceeded(
      source: 'manual',
      durationMs: 100,
      hasSchool: true,
      hasClass: true,
    );
    XlfTelemetry.htmlReportImported(
      source: 'clipboard',
      kind: 'subjectReport',
      bytes: 1024,
      previewed: true,
    );

    await Future<void>.delayed(Duration.zero);

    final keys = events
        .expand((event) => event.$2?.keys ?? const <String>[])
        .toSet();
    expect(
      keys.every(
        (key) => const {
          'source',
          'duration_ms',
          'has_school',
          'has_class',
          'kind',
          'bytes',
          'previewed',
        }.contains(key),
      ),
      isTrue,
    );
  });
}
